#if !arch(wasm32)
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// This is a local task, distinct from synchronizing the user's settings.
/// Folder authorization is stored in the per-account Keychain, never in a vault.
struct BackupSchedule: Codable, Equatable, Sendable {
    var enabled = false
    var wifi = true
    var charging = true
    var start = 0
    var end = 0
    var target: String?
    var targetName = ""

    var valid: Bool {
        guard let target, target.isEmpty || target.isIdentifier else { return false }
        return (0..<1440).contains(start) && (0..<1440).contains(end)
    }

    func includes(_ minute: Int) -> Bool {
        guard valid, (0..<1440).contains(minute) else { return false }
        if start == end { return true }
        return start < end ? (start..<end).contains(minute) : minute >= start || minute < end
    }

    static func minute(_ date: Date, calendar: Calendar = .current) -> Int {
        calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }

    func next(after earliest: Date, calendar: Calendar = .current) -> Date? {
        guard valid else { return nil }
        if includes(Self.minute(earliest, calendar: calendar)) { return earliest }
        return calendar.nextDate(after: earliest, matching: DateComponents(hour: start / 60, minute: start % 60),
                                 matchingPolicy: .nextTime)
    }

    func check(_ conditions: BackupConditions, manual: Bool = false) throws {
        guard enabled, valid else { throw BackupReason.disabled }
        guard conditions.active else { throw BackupReason.locked }
        if !manual && !includes(conditions.minute) { throw BackupReason.outsideWindow }
        if charging && !conditions.powered { throw BackupReason.needsPower }
        if wifi && !conditions.wifi { throw BackupReason.needsWiFi }
        guard conditions.connected else { throw BackupReason.offline }
    }
}

struct BackupConditions: Sendable {
    var active: Bool
    var minute: Int
    var powered: Bool
    var wifi: Bool
    var connected: Bool
}

struct BackupSource: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let bookmark: Data
    var album: String?
}

enum BackupReason: String, Codable, Error, Sendable {
    case disabled, locked, outsideWindow, needsPower, needsWiFi, offline, noAccess, cancelled, failed, scanned
}

struct BackupReport: Codable, Equatable, Sendable {
    var date = Date.now
    var reason = BackupReason.scanned
    var sent = 0
    var unchanged = 0
    var review = 0
    var conflicts = 0
    var skipped = 0
    var deferred = 0
}

/// A prepared write whose outcome is unknown is never automatically retried.
/// Even a name/size match in a later directory listing cannot prove ownership.
struct FolderReceipts: Codable, Equatable, Sendable {
    struct Receipt: Codable, Equatable, Sendable {
        let content: String
        let remoteID: String?
    }
    var receipts: [String: Receipt] = [:]
    var checked: [String: Date] = [:]
    var pending: Int { receipts.values.filter { $0.remoteID == nil }.count }
    mutating func allowReview() { receipts = receipts.filter { $0.value.remoteID != nil } }

    static func key(source: UUID, target: String, name: String) -> String {
        Digest.sha256(Data([source.uuidString, target, name].joined(separator: "\n").utf8)).hex
    }
}

struct FolderBackup: Sendable {
    static let maximumFile: Int64 = 256 << 20
    static let maximumScan: Int64 = 1 << 30
    static let maximumCount = 1000
    static let maximumSends = 10
    static let maximumTime: Duration = .seconds(40)

    struct Item: Sendable {
        let name: String
        let key: String
        let size: Int64
        let modified: Date?
        var folded: String { name.precomposedStringWithCanonicalMapping.lowercased() }
    }

    struct Batch: Sendable {
        var items = [Item]()
        var report = BackupReport()
    }

    let source: UUID
    let target: String
    let disk: LocalFiles
    var name: String { "backup-receipts.json" }
    var staging: URL { disk.root.appendingPathComponent("BackupStaging", isDirectory: true) }

    func candidates(in root: URL, ledger: FolderReceipts) throws -> Batch {
        guard root.isFileURL, target.isEmpty || target.isIdentifier else { throw PikError.invalidInput }
        let directory = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard directory.isDirectory == true, directory.isSymbolicLink != true else { throw BackupReason.noAccess }
        var keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .isHiddenKey]
        #if os(iOS)
        keys += [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        #endif
        let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)
        var batch = Batch()
        for path in entries {
            try Task.checkCancellation()
            let name = path.lastPathComponent
            guard name.isSafeName, !name.hasPrefix("."), let attributes = try? path.resourceValues(forKeys: Set(keys)),
                  attributes.isRegularFile == true, attributes.isSymbolicLink != true, attributes.isHidden != true,
                  let size = attributes.fileSize.map(Int64.init), (0...Self.maximumFile).contains(size) else {
                batch.report.skipped += 1
                continue
            }
            #if os(iOS)
            // Do not start an iCloud download during a local folder backup.
            if attributes.isUbiquitousItem == true, attributes.ubiquitousItemDownloadingStatus != .current {
                batch.report.deferred += 1
                continue
            }
            #endif
            let key = FolderReceipts.key(source: source, target: target, name: name)
            batch.items.append(Item(name: name, key: key, size: size, modified: attributes.contentModificationDate))
        }
        return ordered(batch, ledger: ledger)
    }

    func ordered(_ input: Batch, ledger: FolderReceipts) -> Batch {
        var batch = input
        // Determine collisions across the whole selection before applying a scan limit.
        let groups = Dictionary(grouping: batch.items, by: \.folded)
        batch.items = groups.values.compactMap { rows in
            if rows.count == 1 { return rows[0] }
            batch.report.conflicts += rows.count
            return nil
        }
        batch.items.sort {
            let lhs = ledger.checked[$0.key] ?? Date.distantPast
            let rhs = ledger.checked[$1.key] ?? Date.distantPast
            return lhs == rhs ? $0.name < $1.name : lhs < rhs
        }
        if batch.items.count > Self.maximumCount {
            batch.report.deferred += batch.items.count - Self.maximumCount
            batch.items.removeLast(batch.items.count - Self.maximumCount)
        }
        return batch
    }

    /// Read a single descriptor under the chosen directory. The directory and
    /// child are both opened without following links. A snapshot remains private
    /// and immutable throughout hashing and multipart upload.
    private func stage(_ item: Item, from root: URL, to copy: URL) throws {
        let parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw BackupReason.noAccess }
        defer { _ = close(parent) }
        let descriptor = openat(parent, try item.name.fileName(), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw PikError.unsafeFile }
        let source = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? source.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, (attributes.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              attributes.st_size == item.size, item.size <= Self.maximumFile else { throw PikError.stale }
        let path = root.appendingPathComponent(item.name)
        let before = try path.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey])
        guard before.isSymbolicLink != true, before.contentModificationDate == item.modified else { throw PikError.stale }
        #if os(iOS)
        try Data().write(to: copy, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try Data().write(to: copy, options: .withoutOverwriting)
        #endif
        let output = try FileHandle(forWritingTo: copy)
        defer { try? output.close() }
        var copied: Int64 = 0
        while copied < item.size {
            try Task.checkCancellation()
            let cap = Int(min(1 << 20, item.size - copied))
            guard let block = try source.read(upToCount: cap), !block.isEmpty else { throw PikError.damaged }
            try output.write(contentsOf: block)
            copied += Int64(block.count)
        }
        let after = try path.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey])
        var current = stat()
        guard (try source.read(upToCount: 1) ?? Data()).isEmpty, after.isSymbolicLink != true,
              after.contentModificationDate == item.modified, fstatat(parent, item.name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == attributes.st_dev, current.st_ino == attributes.st_ino, current.st_size == attributes.st_size
        else { throw PikError.stale }
    }

    typealias Check = @Sendable () async throws -> Void
    typealias Conflict = @Sendable (String, String) async throws -> Bool
    typealias Send = @Sendable (URL, String, String) async throws -> String
    typealias Progress = @Sendable (BackupReport) async -> Void

    typealias Listing = @Sendable (FolderReceipts) async throws -> Batch
    typealias Staging = @Sendable (Item, URL, Int64) async throws -> Int64

    func run(in root: URL, check: @escaping Check, conflict: @escaping Conflict,
             send: @escaping Send, progress: @escaping Progress = { _ in }) async -> BackupReport {
        await run(listing: { try candidates(in: root, ledger: $0) }, stage: { item, output, _ in
            try self.stage(item, from: root, to: output)
            return item.size
        }, check: check, conflict: conflict, send: send, progress: progress)
    }

    /// File bookmarks and PhotoKit use the same time, byte and send limits.
    /// PhotoKit has no public file-size property, so enforce the remaining
    /// read budget while receiving chunks, before any upload is prepared.
    func run(listing: @escaping Listing, stage: @escaping Staging,
             check: @escaping Check, conflict: @escaping Conflict,
             send: @escaping Send, progress: @escaping Progress = { _ in }) async -> BackupReport {
        var report = BackupReport()
        do {
            try Task.checkCancellation()
            try await check()
            let fm = FileManager.default
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            for old in try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
            where UUID(uuidString: old.lastPathComponent) != nil {
                try? fm.removeItem(at: old)
            }
            var ledger = try disk.read(FolderReceipts.self, name: name) ?? FolderReceipts()
            let clock = ContinuousClock()
            let start = clock.now
            let batch = try await listing(ledger)
            report = batch.report
            var scanned: Int64 = 0
            var reading: Duration = .zero
            // Exclude remote upload time from the 40-second local scan budget.
            reading += start.duration(to: clock.now)
            for (index, item) in batch.items.enumerated() {
                try Task.checkCancellation()
                try await check()
                guard report.sent < Self.maximumSends, reading < Self.maximumTime else {
                    report.deferred += batch.items.count - index
                    break
                }
                guard item.name.isSafeName, !item.name.hasPrefix("."), (0...Self.maximumFile).contains(item.size) else {
                    report.skipped += 1
                    continue
                }
                let allowance = min(Self.maximumFile, Self.maximumScan - scanned)
                guard allowance > 0, item.size <= allowance else { report.deferred += 1; continue }
                if index.isMultiple(of: 10) { await progress(report) }
                let copy = staging.appendingPathComponent(UUID().uuidString)
                defer { try? fm.removeItem(at: copy) }
                let began = clock.now
                let hash: String
                ledger.checked[item.key] = .now
                do {
                    let bytes = try await stage(item, copy, allowance)
                    guard (0...allowance).contains(bytes),
                          (item.size == 0 || bytes == item.size),
                          try copy.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) == bytes else {
                        throw PikError.damaged
                    }
                    scanned += bytes
                    hash = try ContentID.hash(copy)
                } catch let issue as StagingIssue {
                    scanned += max(0, min(allowance, issue.readBytes))
                    reading += began.duration(to: clock.now)
                    if issue.deferred { report.deferred += 1 } else { report.skipped += 1 }
                    continue
                } catch is CancellationError { throw CancellationError() }
                catch let reason as BackupReason { throw reason }
                catch {
                    // An unknown read failure can have consumed the full allowance.
                    scanned += min(allowance, Self.maximumScan - scanned)
                    reading += began.duration(to: clock.now)
                    report.skipped += 1
                    continue
                }
                reading += began.duration(to: clock.now)
                if let receipt = ledger.receipts[item.key] {
                    if receipt.remoteID == nil { report.review += 1; continue }
                    if receipt.content == hash { report.unchanged += 1; continue }
                }
                try await check()
                if try await conflict(target, item.name) { report.conflicts += 1; continue }
                try Task.checkCancellation()
                try await check()
                ledger.receipts[item.key] = .init(content: hash, remoteID: nil)
                try disk.save(ledger, name: name)
                do {
                    let remote = try await send(copy, item.name, target).validID()
                    ledger.receipts[item.key] = .init(content: hash, remoteID: remote)
                    try disk.save(ledger, name: name)
                } catch {
                    report.review += 1
                    throw error
                }
                report.sent += 1
                await progress(report)
            }
            try Task.checkCancellation()
            try disk.save(ledger, name: name)
        } catch let reason as BackupReason { report.reason = reason }
        catch is CancellationError { report.reason = .cancelled }
        catch let error as URLError where error.code == .cancelled { report.reason = .cancelled }
        catch { report.reason = .failed }
        return report
    }
}

extension PikPakClient {
    func backupConflict(parent: String, name: String) async throws -> Bool {
        if !parent.isEmpty {
            let item = try await details(parent).item
            guard item.folder, item.id == parent else { throw PikError.stale }
        }
        // Include incomplete creations as well as ready files.
        let query = Self.listQuery(parent: parent, filters: ["trashed": ["eq": false]])
        let files = try await pages("drive/v1/files", key: "files", query: query, completeLimit: 100_000)
        guard files.allSatisfy({ $0["name"].text.nonempty != nil && ($0["parent_id"] == .null || $0["parent_id"].text == parent) }) else { throw PikError.malformed }
        let folded = name.precomposedStringWithCanonicalMapping.lowercased()
        return files.contains { $0["name"].text.precomposedStringWithCanonicalMapping.lowercased() == folded }
    }
}
#endif
