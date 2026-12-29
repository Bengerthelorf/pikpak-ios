#if !arch(wasm32)
import Foundation
import CZlib

/// Single-volume ZIP, stored or raw DEFLATE. Reject unsupported ZIP64,
/// symbolic links, duplicate paths, traversal, encryption and excessive sizes.
struct ZIPArchive: Sendable {
    struct Entry: Identifiable, Sendable {
        let path: String
        let size: Int
        fileprivate let compressed: Int
        fileprivate let method: Int
        fileprivate let checksum: UInt32
        fileprivate let offset: Int
        var id: String { path }
    }

    private let bytes: Data
    let entries: [Entry]

    init(url: URL) throws {
        let length = try ContentID.length(url)
        guard length <= UInt32.max else { throw PikError.oversized }
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    init(data: Data) throws {
        guard data.count >= 22 else { throw PikError.badArchive }
        let bytes = data.startIndex == 0 ? data : Data(data)
        self.bytes = bytes
        let lower = max(0, bytes.count - 65557)
        guard let end = stride(from: bytes.count - 22, through: lower, by: -1).first(where: {
            bytes.le32($0) == 0x06054b50 && $0 + 22 + bytes.le16($0 + 20) == bytes.count
        }), bytes.le32(end + 4) == 0, bytes.le16(end + 8) == bytes.le16(end + 10) else { throw PikError.badArchive }
        let count = bytes.le16(end + 10)
        var start = bytes.le32(end + 16)
        guard start + bytes.le32(end + 12) == end, count <= 50_000 else { throw PikError.badArchive }
        var rows: [Entry] = []
        var paths = Set<String>()
        for _ in 0..<count {
            guard start + 46 <= end, bytes.le32(start) == 0x02014b50 else { throw PikError.badArchive }
            let flags = bytes.le16(start + 8)
            let method = bytes.le16(start + 10)
            let crc = bytes.le32(start + 16)
            let compressed = bytes.le32(start + 20)
            let size = bytes.le32(start + 24)
            let nameCount = bytes.le16(start + 28)
            let metaCount = bytes.le16(start + 30) + bytes.le16(start + 32)
            let mode = bytes.le16(start + 40)
            let offset = bytes.le32(start + 42)
            guard flags & 1 == 0, [0, 8].contains(method), mode & 0xf000 != 0xa000,
                  start + 46 + nameCount + metaCount <= end, nameCount > 0, nameCount <= 4096,
                  offset + 30 <= start, bytes.le32(offset) == 0x04034b50,
                  bytes.le16(offset + 6) & 1 == 0, bytes.le16(offset + 8) == method,
                  bytes.le16(offset + 26) == nameCount else { throw PikError.badArchive }
            let raw = bytes[start + 46 ..< start + 46 + nameCount]
            let content = offset + 30 + nameCount + bytes.le16(offset + 28)
            guard content + compressed <= start, bytes[offset + 30 ..< offset + 30 + nameCount].elementsEqual(raw),
                  let path = String(data: raw, encoding: .utf8) else { throw PikError.badArchive }
            start += 46 + nameCount + metaCount
            let clean = path.hasSuffix("/") ? String(path.dropLast()) : path
            let components = clean.components(separatedBy: "/")
            guard !clean.isEmpty, components.count <= 128, !clean.contains(":"),
                  components.allSatisfy(\.isSafeName), paths.insert(clean.lowercased()).inserted else { throw PikError.unsafeFile }
            if path.hasSuffix("/") { continue }
            rows.append(Entry(path: path, size: size, compressed: compressed, method: method,
                              checksum: UInt32(crc), offset: content))
        }
        guard start == end else { throw PikError.badArchive }
        entries = rows
    }

    /// Always extract into a fresh private directory. Callers export this
    /// directory through the system picker after verification, never in-place.
    func extract(_ selected: Set<String>, inside parent: URL) throws -> URL {
        let fm = FileManager.default
        let items = entries.filter { selected.contains($0.path) }
        guard !items.isEmpty, items.count == selected.count else { throw PikError.invalidInput }
        let total = items.reduce(0) { $0 + $1.size }
        guard total <= 2 << 30 else { throw PikError.oversized }
        let base = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        do {
            for item in items {
                try Task.checkCancellation()
                let target = base.appendingPathComponent(item.path)
                guard target.standardizedFileURL.path.hasPrefix(base.standardizedFileURL.path + "/"),
                      !fm.fileExists(atPath: target.path) else { throw PikError.unsafeFile }
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: target, options: .withoutOverwriting)
                let handle = try FileHandle(forWritingTo: target)
                defer { try? handle.close() }
                try write(item, to: handle)
            }
            return base
        } catch {
            try? fm.removeItem(at: base)
            throw error
        }
    }

    private func write(_ item: Entry, to handle: FileHandle) throws {
        var checksum = crc32(0, nil, 0)
        var count = 0
        func emit(_ block: Data) throws {
            try Task.checkCancellation()
            count += block.count
            guard count <= item.size else { throw PikError.damaged }
            checksum = block.withUnsafeBytes { crc32(checksum, $0.bindMemory(to: Bytef.self).baseAddress, uInt(block.count)) }
            try handle.write(contentsOf: block)
        }
        let end = item.offset + item.compressed
        let chunk = 64 << 10
        if item.method == 0 {
            guard item.size == item.compressed else { throw PikError.damaged }
            for i in stride(from: item.offset, to: end, by: chunk) {
                try emit(bytes.subdata(in: i..<min(i + chunk, end)))
            }
        } else {
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK
            else { throw PikError.badArchive }
            defer { inflateEnd(&stream) }
            try bytes.withUnsafeBytes { buffer in
                guard let base = buffer.bindMemory(to: Bytef.self).baseAddress else { throw PikError.damaged }
                stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: item.offset))
                stream.avail_in = uInt(item.compressed)
                var output = [UInt8](repeating: 0, count: chunk)
                while true {
                    let code = output.withUnsafeMutableBufferPointer { block -> Int32 in
                        stream.next_out = block.baseAddress
                        stream.avail_out = uInt(block.count)
                        return CZlib.inflate(&stream, Z_NO_FLUSH)
                    }
                    let written = chunk - Int(stream.avail_out)
                    if written > 0 { try emit(Data(output.prefix(written))) }
                    if code == Z_STREAM_END { break }
                    guard code == Z_OK && written > 0 else { throw PikError.damaged }
                }
                guard stream.avail_in == 0 else { throw PikError.damaged }
            }
        }
        guard count == item.size && checksum == item.checksum else { throw PikError.damaged }
    }
}

private extension Data {
    func le16(_ offset: Int) -> Int { Int(self[offset]) | (Int(self[offset + 1]) << 8) }
    func le32(_ offset: Int) -> Int { le16(offset) | (le16(offset + 2) << 16) }
}
#endif
