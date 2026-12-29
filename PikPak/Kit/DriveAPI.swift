#if !arch(wasm32)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum Mutation: Sendable, Equatable {
    case star(Bool), move(String), copy(String), trash, restore, destroy, revokeShare

    var endpoint: String {
        switch self {
        case .star(let enabled): enabled ? "files:star" : "files:unstar"
        case .move: "files:batchMove"
        case .copy: "files:batchCopy"
        case .trash: "files:batchTrash"
        case .restore: "files:batchUntrash"
        case .destroy: "files:batchDelete"
        case .revokeShare: "share:batchDelete"
        }
    }
    var destination: String? {
        switch self {
        case .move(let parent), .copy(let parent): parent
        default: nil
        }
    }
}

extension PikPakClient {
    func account() async throws -> AccountInfo {
        async let profile = try? api("v1/user/me", authHost: true)
        async let vip = try? api("drive/v1/privilege/vip")
        async let quota = try? api("vip/v1/quantity/list", query: [("type", "transfer")])
        let storage = try await api("drive/v1/about")["quota"]
        let (user, plan, amounts) = await (profile, vip, quota)
        try checkActive()
        return AccountInfo.parse(user: user, membership: plan, storage: storage, amounts: amounts)
    }

    static func listQuery(parent: String, filters: JSON) -> [(String, String)] {
        [("parent_id", parent), ("limit", "500"), ("filters", filters.serialized),
         ("thumbnail_size", "SIZE_MEDIUM"), ("with_audit", "true")]
    }

    func files(_ listing: Listing) async throws -> [CloudItem] {
        if case .folder(let id) = listing, !id.isEmpty { _ = try id.validID() }
        let query = Self.listQuery(parent: listing.parent, filters: listing.filters)
        let rows = try await pages("drive/v1/files", key: "files", query: query)
        return try rows.map {
            var file = try CloudItem($0, parent: listing.parent == "*" ? "" : listing.parent)
            if listing == .starred { file.starred = true }
            return file
        }.unique(by: \.id)
    }

    func details(_ id: String, archive: Bool = false) async throws -> FileDetails {
        let payload = try await api("drive/v1/files/" + id.validID(), query: archive ? [("usage", "ALL")] : [])
        var file = payload["file"] == .null ? payload : payload["file"]
        if file["id"] == .null { file["id"] = JSON(id) }
        guard file["id"].text == id else { throw PikError.malformed }
        return try FileDetails(file)
    }

    func path(to item: CloudItem) async throws -> [CloudItem] {
        var result = [CloudItem]()
        var parent = try await details(item.id).item.parent
        var seen = Set([item.id])
        while !parent.isEmpty {
            guard seen.insert(parent).inserted, seen.count < 256 else { throw PikError.malformed }
            let folder = try await details(parent).item
            guard folder.folder else { throw PikError.malformed }
            result.append(folder)
            parent = folder.parent
        }
        return result.reversed()
    }

    @discardableResult
    func makeFolder(_ name: String, in parent: String) async throws -> CloudItem {
        guard parent.isEmpty || parent.isIdentifier else { throw PikError.invalidInput }
        let body: JSON = ["kind": "drive#folder", "name": JSON(try name.trimmed.fileName()), "parent_id": JSON(parent)]
        let result = try await api("drive/v1/files", "POST", body: body)
        var folder = try CloudItem(result["file"], parent: parent)
        folder.folder = true
        return folder
    }

    func rename(_ id: String, to name: String) async throws {
        let body: JSON = ["name": JSON(try name.trimmed.fileName())]
        _ = try await api("drive/v1/files/" + id.validID(), "PATCH", body: body)
    }

    func mutate(_ operation: Mutation, ids: [String]) async throws {
        guard !ids.isEmpty, ids.allSatisfy(\.isIdentifier), Set(ids).count == ids.count else { throw PikError.invalidInput }
        var common: JSON = [:]
        if let target = operation.destination {
            guard target.isEmpty || target.isIdentifier, !ids.contains(target) else { throw PikError.invalidInput }
            common["to"] = ["parent_id": JSON(target)]
        }
        var done = 0
        for batch in ids.chunks(500) {
            var body = common
            body["ids"] = JSON(Array(batch))
            do {
                let reply = try await api("drive/v1/" + operation.endpoint, "POST", body: body)
                try await confirmMutation(reply)
                done += batch.count
            } catch {
                if done > 0 { throw PikError.interrupted(done) }
                throw error
            }
        }
    }

    func confirmMutation(_ result: JSON) async throws {
        let info = result["task"]
        switch info["phase"].text {
        case "PHASE_TYPE_COMPLETE": return
        case "PHASE_TYPE_ERROR": throw PikError.taskFailed
        default: break
        }
        guard let id = result["task_id"].text.nonempty ?? info["id"].text.nonempty else {
            if info != .null { throw PikError.pending }
            return
        }
        guard id.isIdentifier else { throw PikError.pending }
        let filters: JSON = ["id": ["in": JSON(id)]]
        for attempt in 0..<10 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(500)) }
            let query = [("type", ""), ("filters", filters.serialized), ("limit", "500")]
            let reply: JSON
            do { reply = try await api("drive/v1/tasks", query: query) }
            catch { try checkActive(); throw PikError.pending }
            let task = reply["tasks"].list.first { $0["id"].text == id }
            switch task?["phase"].text {
            case "PHASE_TYPE_COMPLETE": return
            case "PHASE_TYPE_ERROR": throw PikError.taskFailed
            default: continue
            }
        }
        throw PikError.pending
    }

    func emptyTrash() async throws {
        _ = try await api("drive/v1/files/trash:empty", "PATCH")
    }

    func history(page token: String = "") async throws -> (items: [HistoryEntry], next: String) {
        guard hasSubject else { throw PikError.signedOut }
        var query = [("thumbnail_size", "SIZE_MEDIUM"), ("limit", "100"), ("filters", #"{"type":{"in":"TYPE_PLAY"}}"#)]
        if !token.isEmpty { query.append(("page_token", token)) }
        let page = try await api("drive/v1/events", query: query)
        return (page["events"].list.compactMap(HistoryEntry.init(event:)), page["next_page_token"].text)
    }

    func progress(for id: String, pages: Int = .max) async throws -> HistoryEntry? {
        guard pages > 0 else { return nil }
        guard id.isIdentifier else { throw PikError.invalidInput }
        var token = ""
        var seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            let page = try await history(page: token)
            if let item = page.items.first(where: { $0.id == id }) { return item }
            token = page.next
            guard seen.insert(token).inserted else { throw PikError.repeatedPage }
        } while !token.isEmpty && seen.count < pages
        return nil
    }

    // History is optional. A slow events endpoint should not delay playback of a valid source.
    nonisolated func resumeEntry(for id: String, pages: Int, timeout: Duration = .seconds(2)) async -> HistoryEntry? {
        guard pages > 0, !Task.isCancelled else { return nil }
        return await withTaskGroup(of: HistoryEntry?.self) { group in
            group.addTask { try? await self.progress(for: id, pages: pages) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let value = await group.next()
            group.cancelAll()
            return value ?? nil
        }
    }

    func report(_ entry: HistoryEntry) async throws {
        guard hasSubject else { throw PikError.signedOut }
        guard entry.duration >= 1, entry.duration < Double(Int64.max), entry.seconds.isFinite,
              entry.seconds >= 1, entry.id.isIdentifier else { throw PikError.invalidInput }
        let values: JSON = ["play_seconds": JSON(String(Int64(min(entry.seconds, entry.duration)))),
                            "play_duration": JSON(String(Int64(entry.duration)))]
        let body: JSON = ["event": ["type": "TYPE_PLAY", "file_id": JSON(entry.id), "params": values]]
        _ = try await api("drive/v1/events", "POST", body: body)
    }

    func read(_ file: CloudItem, limit: Int = 8 << 20) async throws -> Data {
        guard !file.folder, (file.bytes ?? 0) <= Int64(limit) else { throw PikError.oversized }
        let info = try await details(file.id)
        guard let url = info.download else { throw PikError.unavailable }
        guard (info.item.bytes ?? 0) <= Int64(limit) else { throw PikError.oversized }
        let payload = try await http.send(URLRequest(url: url), limit: limit)
        try checkActive()
        guard payload.succeeded else { throw PikError.service(payload.status, "") }
        return payload.data
    }
}

/// Reports are serialized per file. A seek backwards wins over a stale higher
/// position, and a final report waits out the server cooldown.
actor ProgressReporter {
    private let client: PikPakClient
    private let interval: Duration
    private var pending: [String: HistoryEntry] = [:]
    private var workers: [String: Task<Void, Never>] = [:]
    private var stopped = false

    init(client: PikPakClient, interval: Duration = .milliseconds(6500)) {
        self.client = client
        self.interval = interval
    }

    func enqueue(_ entry: HistoryEntry) {
        guard !stopped, client.hasSubject, entry.seconds >= 1, entry.duration >= 1 else { return }
        pending[entry.id] = entry
        guard workers[entry.id] == nil else { return }
        let id = entry.id
        workers[id] = Task {
            defer { workers[id] = nil }
            while !Task.isCancelled, let value = pending.removeValue(forKey: id) {
                do { try await client.report(value) }
                catch PikError.ownerChanged { return }
                catch { /* Local history remains available during a network outage. */ }
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
    }

    func stop() {
        stopped = true
        pending.removeAll()
        for task in workers.values { task.cancel() }
        workers.removeAll()
    }
}
#endif
