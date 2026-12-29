#if !arch(wasm32)
import Foundation

protocol BackupDrive: Sendable {
    func files(_ listing: Listing) async throws -> [CloudItem]
    func makeFolder(_ name: String, in parent: String) async throws -> CloudItem
    func read(_ file: CloudItem, limit: Int) async throws -> Data
    func putBackup(_ data: Data, name: String, parent: String) async throws -> String
    func trashBackupFolder(_ id: String) async throws
}

extension PikPakClient: BackupDrive {
    func trashBackupFolder(_ id: String) async throws {
        try await mutate(.trash, ids: [id])
    }

    nonisolated func putBackup(_ data: Data, name: String, parent: String) async throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
        try Task.checkCancellation()
        return try await upload(file, name: name, parent: parent)
    }
}

enum VaultMode: Equatable, Sendable { case absent, plain, encrypted }

/// v1 of the password-protected envelope used by pikpak-droid. The user's
/// password unwraps a random key once. Only that key is saved in Keychain.
struct VaultHeader: Codable, Sendable {
    let version: Int
    let encrypted: Bool?
    let salt: Data?
    let key: Data?

    static func new(password: String?) throws -> Self {
        if let password {
            guard password.count >= 10 else { throw PikError.invalidInput }
            let salt = BackupCrypto.random(16)
            let secret = try BackupCrypto.derive(password: password, salt: salt)
            let wrapped = try BackupCrypto.seal(BackupCrypto.random(32), key: secret, purpose: "sync-key-v1")
            return Self(version: 1, encrypted: nil, salt: salt, key: wrapped)
        }
        return Self(version: 1, encrypted: false, salt: nil, key: nil)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 4096 else { throw PikError.oversized }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.version == 1 else { throw PikError.malformed }
        if value.encrypted == false {
            guard value.salt == nil && value.key == nil else { throw PikError.malformed }
        } else {
            guard value.salt?.count == 16 && value.key?.count == 60 else { throw PikError.malformed }
        }
        return value
    }

    var mode: VaultMode { encrypted == false ? .plain : .encrypted }
    func open(password: String?) throws -> Data? {
        if mode == .plain {
            guard password == nil else { throw PikError.stale }
            return nil
        }
        guard let password, let salt, let key else { throw PikError.wrongPassword }
        let secret = try BackupCrypto.derive(password: password, salt: salt)
        let bytes = try BackupCrypto.open(key, key: secret, purpose: "sync-key-v1")
        guard bytes.count == 32 else { throw PikError.wrongPassword }
        return bytes
    }
}

struct VaultTicket: Sendable, Codable, Equatable {
    let root: String
    let signature: String
    let master: Data?
    var encrypted: Bool { master != nil }

    func signingKey(_ area: SyncArea) -> Data? {
        master.map { Digest.mac(Data(("ios-ledger-v1/" + area.rawValue).utf8), key: $0) }
    }
    private func key(_ area: SyncArea) -> Data? {
        master.map { Digest.mac(Data(("ios-encryption-v1/" + area.rawValue).utf8), key: $0) }
    }
    private func purpose(_ area: SyncArea, _ id: UUID) -> String {
        "pikpak-ios-v1/" + area.rawValue + "/" + id.uuidString
    }
    func seal(_ bytes: Data, area: SyncArea, id: UUID) throws -> Data {
        guard let key = key(area) else {
            guard area != .services else { throw PikError.denied }
            return bytes
        }
        let body = try BackupCrypto.seal(bytes, key: key, purpose: purpose(area, id))
        return try JSON.object(["version": 1, "ciphertext": JSON(body.base64EncodedString())]).encoded()
    }
    func open(_ bytes: Data, area: SyncArea, id: UUID) throws -> Data {
        guard let key = key(area) else {
            guard area != .services else { throw PikError.denied }
            return bytes
        }
        let box = try JSON(data: bytes)
        guard box["version"] == 1, let body = Data(base64Encoded: box["ciphertext"].text) else { throw PikError.malformed }
        return try BackupCrypto.open(body, key: key, purpose: purpose(area, id))
    }
}

struct BackupFolder: Sendable {
    let drive: any BackupDrive

    func unique(_ name: String, parent: String, folder: Bool) async throws -> CloudItem? {
        let files = try await drive.files(.folder(parent)).filter { $0.name == name }
        try Task.checkCancellation()
        guard files.count <= 1 else { throw PikError.duplicate }
        if let file = files.first {
            guard file.folder == folder && file.parent == parent && file.id.isIdentifier else { throw PikError.malformed }
        }
        return files.first
    }
    func folder(_ name: String, parent: String, create: Bool = false) async throws -> String? {
        if let item = try await unique(name, parent: parent, folder: true) { return item.id }
        guard create else { return nil }
        let created = try await drive.makeFolder(name, in: parent)
        guard try await unique(name, parent: parent, folder: true)?.id == created.id else { throw PikError.stale }
        return created.id
    }
    func publish(_ data: Data, parent: String, name: String) async throws {
        try Task.checkCancellation()
        let id = try await drive.putBackup(data, name: name, parent: parent)
        guard let stored = try await unique(name, parent: parent, folder: false), stored.id == id else { throw PikError.pending }
        // A failed or interrupted upload must not advance the local ledger.
        guard try await drive.read(stored, limit: data.count) == data else { throw PikError.damaged }
    }
}

/// A version is immutable. If two devices publish from the same baseline,
/// neither overwrites the other. The next pass reconciles both heads.
/// Superseded files remain available for selective restore.
struct BackupVersion: Codable, Sendable {
    let version: Int
    let id: UUID
    let area: SyncArea
    let covers: Set<UUID>
    let base: SyncDocument.Ledger
    let content: SyncDocument
    let conflicts: SyncDocument

    var filename: String { (conflicts.empty ? "r-" : "c-") + id.uuidString + ".json" }
    static func identifier(_ name: String) -> UUID? {
        guard (name.hasPrefix("c-") || name.hasPrefix("r-")), name.hasSuffix(".json"),
              let id = UUID(uuidString: String(name.dropFirst(2).dropLast(5))),
              name.dropFirst(2).dropLast(5) == id.uuidString else { return nil }
        return id
    }
}

struct BackupHistory: Identifiable, Sendable {
    let file: CloudItem
    let area: SyncArea
    let isConflict: Bool
    var id: String { file.id + (isConflict ? "/conflict" : "/version") }
}

struct BackupLedger: Codable, Sendable {
    let signature: String
    let records: SyncDocument.Ledger
}

struct Vault: Sendable {
    private let root = ".pikpak-ios"
    private let storage: BackupFolder
    private var drive: any BackupDrive { storage.drive }
    private let ceiling = 32 << 20
    init(drive: any BackupDrive) { storage = BackupFolder(drive: drive) }

    private func header(_ folder: String) async throws -> Data? {
        if let file = try await storage.unique("sync.json", parent: folder, folder: false) {
            return try await drive.read(file, limit: 4096)
        }
        guard try await drive.files(.folder(folder)).isEmpty else { throw PikError.damaged }
        return nil
    }

    func mode() async throws -> VaultMode {
        guard let folder = try await storage.folder(root, parent: ""),
              let data = try await header(folder) else { return .absent }
        return try VaultHeader.decode(data).mode
    }

    func connect(expected: VaultMode, password: String?) async throws -> VaultTicket {
        guard let folder = try await storage.folder(root, parent: "", create: expected == .absent) else { throw PikError.stale }
        let data: Data
        if let existing = try await header(folder) {
            guard try VaultHeader.decode(existing).mode == expected else { throw PikError.stale }
            data = existing
        } else {
            guard expected == .absent else { throw PikError.stale }
            data = try JSONEncoder().encode(VaultHeader.new(password: password))
            try await storage.publish(data, parent: folder, name: "sync.json")
        }
        let access = try VaultHeader.decode(data).open(password: password)
        return VaultTicket(root: folder, signature: Digest.sha256(data).hex, master: access)
    }

    func verify(_ access: VaultTicket) async throws {
        guard try await storage.folder(root, parent: "") == access.root,
              let data = try await header(access.root), access.signature == Digest.sha256(data).hex,
              try VaultHeader.decode(data).mode == (access.encrypted ? .encrypted : .plain) else { throw PikError.stale }
    }

    private func versions(_ parent: String) async throws -> [CloudItem] {
        let files = try await drive.files(.folder(parent)).filter { BackupVersion.identifier($0.name) != nil }
        guard files.count <= 40_000, Set(files.compactMap { BackupVersion.identifier($0.name) }).count == files.count,
              files.allSatisfy({ $0.id.isIdentifier && $0.parent == parent && !$0.folder }) else { throw PikError.malformed }
        return files.sorted { ($0.created ?? $0.modified ?? .distantPast, $0.id) > ($1.created ?? $1.modified ?? .distantPast, $1.id) }
    }

    private func read(_ file: CloudItem, area: SyncArea, access: VaultTicket) async throws -> BackupVersion {
        guard let id = BackupVersion.identifier(file.name) else { throw PikError.malformed }
        let data = try await drive.read(file, limit: ceiling)
        try Task.checkCancellation()
        let body = try access.open(data, area: area, id: id)
        let copy = try JSONDecoder().decode(BackupVersion.self, from: body)
        guard copy.version == 1, copy.id == id, copy.filename == file.name, copy.area == area,
              !copy.covers.contains(id), copy.covers.count <= 40_000, copy.base.count <= 150_000 else { throw PikError.malformed }
        try copy.content.validate()
        try copy.conflicts.validate()
        return copy
    }

    func history(access: VaultTicket, selected: Set<SyncArea>) async throws -> [BackupHistory] {
        try await verify(access)
        var result = [BackupHistory]()
        for area in SyncArea.allCases where selected.contains(area) && (access.encrypted || area != .services) {
            guard let parent = try await storage.folder(area.rawValue, parent: access.root) else { continue }
            for file in try await versions(parent) {
                if file.name.hasPrefix("c-") { result.append(BackupHistory(file: file, area: area, isConflict: true)) }
                result.append(BackupHistory(file: file, area: area, isConflict: false))
            }
        }
        return result.sorted { ($0.file.created ?? $0.file.modified ?? .distantPast) > ($1.file.created ?? $1.file.modified ?? .distantPast) }
    }

    struct Result: Sendable {
        let change: Reconciliation
        let uploaded: Bool
    }

    func sync(area: SyncArea, access: VaultTicket, local: SyncDocument, baseline: BackupLedger?,
              restoring: BackupHistory? = nil) async throws -> Result {
        guard area != .services || access.encrypted else { throw PikError.denied }
        let key = access.signingKey(area)
        let ledger = baseline?.signature == access.signature ? baseline?.records ?? [:] : [:]
        let parent = try await storage.folder(area.rawValue, parent: access.root)
        let files: [CloudItem]
        if let parent { files = try await versions(parent) } else { files = [] }
        guard !files.isEmpty || ledger.isEmpty else { throw PikError.stale }
        var seen = Set<UUID>()
        var heads = [BackupVersion]()
        for file in files {
            guard let id = BackupVersion.identifier(file.name), !seen.contains(id) else { continue }
            let revision = try await read(file, area: area, access: access)
            seen.formUnion(revision.covers)
            heads.removeAll { seen.contains($0.id) }
            heads.append(revision)
        }
        var cloud = SyncDocument()
        var conflicts = SyncDocument()
        for head in heads.reversed() {
            if cloud.empty { cloud = head.content; continue }
            let branch = try Reconciliation.merge(local: head.content, cloud: cloud, base: head.base, key: key)
            cloud = branch.document
            for id in branch.conflicts.keys { conflicts.set(branch.conflicts.records[id], for: id) }
        }
        guard Set(ledger.keys).isSubset(of: cloud.keys) else { throw PikError.stale }
        var update = try Reconciliation.merge(local: local, cloud: cloud, base: ledger, key: key)
        for id in conflicts.keys where update.conflicts.records[id] == nil && !update.conflicts.deleted.contains(id) {
            update.conflicts.set(conflicts.records[id], for: id)
        }
        if let restoring {
            guard restoring.area == area, let file = files.first(where: {
                $0.id == restoring.file.id && $0.name == restoring.file.name
            }) else { throw PikError.stale }
            let recovery = try await read(file, area: area, access: access)
            let body = restoring.isConflict ? recovery.conflicts : recovery.content
            guard !body.records.isEmpty else { throw PikError.unavailable }
            update.document = update.document.overlay(body)
            update.ledger = try update.document.ledger(key: key)
        }
        // Validate typed values before either uploading or applying the merge.
        var check = SyncContent(state: AccountState(), keys: ServiceKeys())
        try check.replace(area, with: update.document)
        if heads.count < 2 && update.document == cloud && update.conflicts.empty {
            return Result(change: update, uploaded: false)
        }
        let folder: String
        if let parent { folder = parent }
        else {
            guard let id = try await storage.folder(area.rawValue, parent: access.root, create: true) else { throw PikError.stale }
            folder = id
        }
        let version = BackupVersion(version: 1, id: UUID(), area: area,
                                    covers: Set(files.compactMap { BackupVersion.identifier($0.name) }),
                                    base: try cloud.ledger(key: key), content: update.document, conflicts: update.conflicts)
        let data = try access.seal(JSONEncoder().encode(version), area: area, id: version.id)
        guard data.count <= ceiling else { throw PikError.oversized }
        try await verify(access)
        try await storage.publish(data, parent: folder, name: version.filename)
        return Result(change: update, uploaded: true)
    }
}

struct BackupRemoval: Sendable, Equatable {
    fileprivate struct Stamp: Sendable, Equatable {
        let fileName: String
        let parent: String
        let folder: Bool
        let bytes: Int64?
        let modified: Date?
        let hash: String?

        init(_ file: CloudItem) {
            fileName = file.name
            parent = file.parent
            folder = file.folder
            bytes = file.bytes
            modified = file.modified
            hash = file.hash
        }
    }

    fileprivate let rootID: String
    fileprivate let signature: String
    fileprivate let inventory: [String: Stamp]
    let versions: Int
    let encrypted: Bool
    let bytes: Int64?
}

extension Vault {
    /// A matching name alone is not enough to authorize trashing a folder.
    /// Accept only the iOS header, known section folders and version files.
    /// Ignore signed thumbnail URLs because they expire between listings.
    func removalReview() async throws -> BackupRemoval? {
        guard let folder = try await storage.folder(root, parent: "") else { return nil }
        let listing = try await drive.files(.folder(folder))
        try Task.checkCancellation()
        guard listing.count <= SyncArea.allCases.count + 1,
              Set(listing.map(\.name)).count == listing.count,
              listing.allSatisfy({ $0.parent == folder && $0.id.isIdentifier && $0.id != folder }),
              let marker = listing.first(where: { $0.name == "sync.json" && !$0.folder }) else { throw PikError.unsafeFile }
        let data = try await drive.read(marker, limit: 4096)
        let header = try VaultHeader.decode(data)
        var inventory: [String: BackupRemoval.Stamp] = [:]
        var count = 0
        var bytes: Int64? = Int64(data.count)
        for item in listing {
            guard inventory.updateValue(.init(item), forKey: item.id) == nil else { throw PikError.duplicate }
            if item.id == marker.id { continue }
            guard item.folder, SyncArea(rawValue: item.name) != nil else { throw PikError.unsafeFile }
            let files = try await drive.files(.folder(item.id))
            try Task.checkCancellation()
            guard files.count <= 40_000,
                  Set(files.compactMap { BackupVersion.identifier($0.name) }).count == files.count else {
                throw PikError.unsafeFile
            }
            for version in files {
                guard !version.folder, version.id.isIdentifier, version.id != folder, version.parent == item.id,
                      inventory.updateValue(.init(version), forKey: version.id) == nil else { throw PikError.unsafeFile }
                count += 1
                if let total = bytes, let size = version.bytes, size >= 0, size <= Int64(ceiling) {
                    bytes = total + size
                } else { bytes = nil }
            }
        }
        return BackupRemoval(rootID: folder, signature: Digest.sha256(data).hex, inventory: inventory, versions: count,
                             encrypted: header.mode == .encrypted, bytes: bytes)
    }

    /// Revalidate the exact inventory before pausing local sync and sending
    /// one reversible folder operation. Never permanently delete a backup.
    func trash(_ confirmed: BackupRemoval, beforeMove: @Sendable () async throws -> Void = {}) async throws {
        guard try await removalReview() == confirmed else { throw PikError.stale }
        try Task.checkCancellation()
        try await beforeMove()
        try Task.checkCancellation()
        try await drive.trashBackupFolder(confirmed.rootID)
        guard try await storage.folder(root, parent: "") == nil else { throw PikError.pending }
    }
}
#endif
