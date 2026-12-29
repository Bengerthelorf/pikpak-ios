#if !arch(wasm32)
import Foundation

struct Torrent: Sendable {
    let title: String
    let hash: String
    let files: [ResourceEntry]

    var magnet: String {
        var parts = URLComponents()
        parts.scheme = "magnet"
        parts.queryItems = [URLQueryItem(name: "xt", value: "urn:btih:" + hash), URLQueryItem(name: "dn", value: title)]
        return parts.string ?? "magnet:?xt=urn:btih:" + hash
    }

    init(_ data: Data) throws {
        guard data.count <= 16 << 20 else { throw PikError.oversized }
        var reader = Bencode(data: Array(data))
        guard case .dictionary(let metadata) = try reader.read(depth: 0), reader.cursor == data.count,
              let bounds = reader.infoRange, case .dictionary(let info) = metadata["info"],
              case .bytes(let pieces) = info["pieces"], pieces.count % 20 == 0,
              case .integer(let blockSize) = info["piece length"], blockSize > 0,
              let name = (info["name.utf-8"] ?? info["name"])?.text,
              name.isSafeName else { throw PikError.badArchive }
        title = name
        hash = Digest.sha1(Data(reader.data[bounds])).hex
        var rows: [ResourceEntry] = []
        if case .list(let files) = info["files"] {
            for file in files {
                guard case .dictionary(let entry) = file, case .integer(let length) = entry["length"], length >= 0,
                      case .list(let parts) = entry["path.utf-8"] ?? entry["path"],
                      !parts.isEmpty, parts.count <= 128 else { throw PikError.badArchive }
                let path = try parts.map { value -> String in
                    guard let string = value.text, string.isSafeName else { throw PikError.unsafeFile }
                    return string
                }.joined(separator: "/")
                rows.append(ResourceEntry(path: path, bytes: length, folder: false))
            }
        } else if case .integer(let length) = info["length"], length >= 0 {
            rows = [ResourceEntry(path: name, bytes: length, folder: false)]
        }
        guard !rows.isEmpty, rows.count == Set(rows.map(\.path)).count else { throw PikError.badArchive }
        var total: Int64 = 0
        for row in rows {
            let result = total.addingReportingOverflow(row.bytes ?? 0)
            guard !result.overflow else { throw PikError.oversized }
            total = result.partialValue
        }
        let expected = total / blockSize + (total % blockSize == 0 ? 0 : 1)
        guard expected == Int64(pieces.count / 20) else { throw PikError.badArchive }
        self.files = rows
    }

    private enum Value {
        case bytes(ArraySlice<UInt8>), integer(Int64), dictionary([String: Value]), list([Value])
        var text: String? {
            guard case .bytes(let slice) = self else { return nil }
            return String(bytes: slice, encoding: .utf8)
        }
    }

    private struct Bencode {
        let data: [UInt8]
        var cursor = 0
        var infoRange: Range<Int>?
        var nodes = 0

        mutating func read(depth: Int) throws -> Value {
            guard depth <= 48, cursor < data.count, nodes < 300_000 else { throw PikError.badArchive }
            nodes += 1
            let byte = data[cursor]
            if (48...57).contains(byte) {
                let n = try number(until: 58)
                guard n >= 0, n <= data.count - cursor else { throw PikError.badArchive }
                let start = cursor
                cursor += Int(n)
                return .bytes(data[start..<cursor])
            }
            cursor += 1
            switch byte {
            case 105: return .integer(try number(until: 101))
            case 108, 100:
                var values: [Value] = []
                var dict: [String: Value] = [:]
                while cursor < data.count, data[cursor] != 101 {
                    if byte == 108 { values.append(try read(depth: depth + 1)) }
                    else {
                        guard let key = try read(depth: depth + 1).text, dict[key] == nil else { throw PikError.badArchive }
                        let start = cursor
                        dict[key] = try read(depth: depth + 1)
                        if depth == 0 && key == "info" { infoRange = start..<cursor }
                    }
                }
                guard cursor < data.count else { throw PikError.badArchive }
                cursor += 1
                return byte == 108 ? .list(values) : .dictionary(dict)
            default: throw PikError.badArchive
            }
        }

        mutating func number(until marker: UInt8) throws -> Int64 {
            let start = cursor
            while cursor < data.count && data[cursor] != marker {
                guard cursor - start < 20 else { throw PikError.badArchive }
                cursor += 1
            }
            guard cursor < data.count, let value = String(bytes: data[start..<cursor], encoding: .ascii),
                  let number = Int64(value), String(number) == value else { throw PikError.badArchive }
            cursor += 1
            return number
        }
    }
}
#endif
