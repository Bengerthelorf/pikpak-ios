import Foundation

struct CloudTask: Identifiable, Sendable, Hashable {
    let id: String
    let name: String
    let phase: String
    let progress: Double
    let message: String
    let fileID: String?
    let size: Int64?
    let created: Date?
    var failed: Bool { phase == "PHASE_TYPE_ERROR" }
    var complete: Bool { phase == "PHASE_TYPE_COMPLETE" }
    var running: Bool { phase == "PHASE_TYPE_RUNNING" || phase == "PHASE_TYPE_PENDING" }
    var state: String {
        switch phase {
        case "PHASE_TYPE_COMPLETE": L("已完成")
        case "PHASE_TYPE_ERROR": L("失败")
        case "PHASE_TYPE_PENDING": L("等待中")
        case "PHASE_TYPE_RUNNING": L("下载中")
        case "PHASE_TYPE_PAUSED": L("已暂停")
        default: L("未知状态")
        }
    }
}

struct ResourceEntry: Identifiable, Sendable {
    let path: String
    let bytes: Int64?
    let folder: Bool
    var id: String { path }
}

struct ResourceListing: Sendable {
    var rows: [ResourceEntry] = []
    var incomplete = false
}

#if !arch(wasm32)
extension CloudTask {
    init(_ data: JSON, fallback: String = "") throws {
        id = try (data["id"].text.nonempty ?? fallback).validID()
        name = data["name"].text.nonempty ?? data["file_name"].text.nonempty ?? data["reference_resource"]["name"].text.nonempty ?? id
        phase = data["phase"].text
        progress = phase == "PHASE_TYPE_COMPLETE" ? 1 : min(1, max(0, (data["progress"].number ?? 0) / 100))
        message = data["message"].text
        fileID = data["file_id"].text.nonempty
        size = data["file_size"].size
        created = data["created_time"].date
    }
}

extension ResourceListing {
    init(_ data: JSON) throws {
        let root = data["list"] == .null ? data : data["list"]
        guard case .array = root["resources"] else { throw PikError.malformed }
        try append(root, prefix: "", depth: 0)
        incomplete = incomplete || data["next_page_token"].text.nonempty != nil || rows.count == 500
        rows = rows.unique(by: \.id)
    }

    private mutating func append(_ dir: JSON, prefix: String, depth: Int) throws {
        if dir["has_more"].flag == true || dir["truncated"].flag == true || !dir["next_page_token"].text.isEmpty {
            incomplete = true
        }
        for node in dir["resources"].list {
            guard depth < 24, rows.count < 500 else { incomplete = true; break }
            let name = try node["name"].required()
            let path = prefix + String(name.prefix(300))
            let folder = node["dir"] != .null || (node["file_count"].integer ?? 0) > 1
            rows.append(ResourceEntry(path: path, bytes: node["file_size"].size, folder: folder))
            if folder {
                if node["dir"]["resources"] == .null { incomplete = true }
                try append(node["dir"], prefix: path + "/", depth: depth + 1)
            }
        }
    }
}

struct ArchiveMember: Identifiable, Sendable {
    let id: String
    let name: String
    let folder: Bool
    let size: Int64?
    let fields: JSON

    init(_ data: JSON, parent: String) throws {
        let full = data["path"].text
        let path = full.hasSuffix("/") ? String(full.dropLast()) : full
        let parts = path.components(separatedBy: "/")
        guard !path.isEmpty, path.utf8.count <= 4096, parts.count < 25,
              parts.allSatisfy({ $0.isSafeName && !$0.contains(":") }),
              let last = parts.last, last == data["filename"].text, parts.dropLast().joined(separator: "/") == parent
        else { throw PikError.unsafeFile }
        id = path
        name = last
        folder = data["kind"].text == "drive#folder"
        size = data["size"].size
        fields = data
    }
}

extension PikPakClient {
    func offline(_ input: String, parent: String? = nil, name: String = "") async throws {
        var body: JSON = [
            "kind": "drive#file", "upload_type": "UPLOAD_TYPE_URL", "url": ["url": JSON(try Incoming.offline(input))],
            "folder_type": parent == nil ? "DOWNLOAD" : "",
        ]
        if let parent {
            guard parent.isEmpty || parent.isIdentifier else { throw PikError.invalidInput }
            body["parent_id"] = JSON(parent)
        }
        if !name.trimmed.isEmpty { body["name"] = JSON(try name.trimmed.fileName()) }
        _ = try await api("drive/v1/files", "POST", body: body)
    }

    func resourcePreview(_ input: String) async throws -> ResourceListing {
        let reply = try await api("drive/v1/resource/list", "POST", body: [
            "urls": JSON(try Incoming.offline(input)), "page_size": 500, "thumbnail_type": "FROM_HASH",
        ])
        return try ResourceListing(reply)
    }

    func tasks() async throws -> [CloudTask] {
        let phases = ["RUNNING", "PENDING", "COMPLETE", "ERROR", "PAUSED", "UNKNOW"].map { "PHASE_TYPE_" + $0 }
        let filter: JSON = ["phase": ["in": JSON(phases.joined(separator: ","))]]
        let rows = try await pages("drive/v1/tasks", key: "tasks", query: [
            ("type", "offline"), ("thumbnail_size", "SIZE_SMALL"), ("limit", "500"),
            ("filters", filter.serialized), ("with", "reference_resource"),
        ])
        return try rows.map { try CloudTask($0) }.unique(by: \.id)
    }

    func task(_ id: String) async throws -> CloudTask {
        let reply = try await api("drive/v1/tasks/" + id.validID(), query: [("type", "offline"), ("checkPhase", "true")])
        return try CloudTask(reply["task"] == .null ? reply : reply["task"])
    }

    func taskContents(_ id: String) async throws -> [CloudTask] {
        var cursor = PageCursor()
        var result: [CloudTask] = []
        repeat {
            let reply = try await api("drive/v1/task/" + id.validID() + "/statuses", query: [
                ("limit", "100"), ("with", "reference_resource"), ("thumbnail_size", "SIZE_LARGE"), ("filters", "{}"),
            ] + cursor.query)
            let rows = reply["statuses"] == .null ? reply["tasks"] : reply["statuses"]
            for row in rows.list { result.append(try CloudTask(row, fallback: "item-\(result.count)")) }
            try cursor.advance(reply)
        } while cursor.more
        return result.unique(by: \.id)
    }

    func retryTask(_ id: String) async throws {
        _ = try await api("drive/v1/task", "POST", body: ["type": "offline", "id": JSON(try id.validID()), "create_type": "RETRY"])
    }

    func deleteTasks(_ ids: [String], deleteFiles: Bool) async throws {
        guard !ids.isEmpty else { throw PikError.invalidInput }
        let query = try ids.map { ("task_ids", try $0.validID()) } + [("delete_files", String(deleteFiles))]
        _ = try await api("drive/v1/tasks", "DELETE", query: query)
    }

    func archiveFiles(_ id: String, gcid: String, path: String, password: String) async throws -> [ArchiveMember] {
        let response = try await api("decompress/v1/list", "POST", body: [
            "file_id": JSON(try id.validID()), "gcid": JSON(gcid), "path": JSON(path), "password": JSON(password),
        ])
        if ["PASS_WORD_EMPTY", "PASS_WORD_ERROR"].contains(response["status"].text) { throw PikError.wrongPassword }
        guard response["status"].text == "OK" else { throw PikError.unavailable }
        if !response["task_id"].text.isEmpty { throw PikError.pending }
        return try response["files"].requireList().map { try ArchiveMember($0, parent: path) }.unique(by: \.id)
    }

    func extract(_ members: [ArchiveMember], id: String, gcid: String, password: String) async throws -> String {
        guard !members.isEmpty else { throw PikError.invalidInput }
        let files = members.map { member -> JSON in
            var data = member.fields
            data["checked"] = true
            return data
        }
        let reply = try await api("decompress/v1/decompress", "POST", body: [
            "file_id": JSON(try id.validID()), "gcid": JSON(gcid), "password": JSON(password),
            "files": .array(files), "default_parent": true,
        ])
        guard reply["status"].text == "OK" else { throw PikError.taskFailed }
        return try reply["task_id"].required()
    }
}
#endif
