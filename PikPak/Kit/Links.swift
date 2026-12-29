import Foundation

struct ShareAddress: Identifiable, Equatable, Sendable {
    let id: String
    let folders: [String]
    let code: String
    static let hosts = ["mypikpak.com", "www.mypikpak.com", "share.mypikpak.com"]

    init(_ input: String) throws {
        let trimmed = input.trimmed
        if trimmed.isIdentifier {
            id = trimmed
            folders = []
            code = ""
            return
        }
        guard let link = Incoming.links(trimmed).first(where: Incoming.isShare),
              !link.contains("\\"), let parts = URLComponents(string: link),
              parts.user == nil, parts.password == nil, parts.port == nil else { throw PikError.invalidInput }
        var segments = parts.percentEncodedPath.components(separatedBy: "/")
        if segments.last == "" { segments.removeLast() }
        guard segments.count >= 3, segments.count <= 66, segments[0].isEmpty, segments[1] == "s",
              segments.dropFirst(2).allSatisfy(\.isIdentifier) else { throw PikError.invalidInput }
        let share = segments[2]
        id = share
        folders = try segments.dropFirst(3).map { try Self.folder($0, relativeTo: share) }
        let inline = trimmed.captures(#"(?:提取码|访问码|提取碼|存取碼|pass\s*code|access\s+code)\s*[:：=]\s*([a-z0-9_-]+)"#)?[1]
        code = parts.queryItems?.first { $0.name == "pass_code" }?.value?.nonempty ?? inline ?? ""
    }

    // Web links may use the share-relative base64url representation. Every
    // decoded segment is subsequently checked against the actual parent.
    private static func folder(_ segment: String, relativeTo share: String) throws -> String {
        if segment.count == share.count { return segment }
        guard share.count >= 5, segment.count == share.count + 4,
              segment.suffix(4).first == "_",
              let lhs = Data(urlBase64: String(segment.dropLast(6))),
              let rhs = Data(urlBase64: String(share.dropLast(2))), lhs.count == rhs.count
        else { throw PikError.invalidInput }
        let value = Data(zip(lhs, rhs).map { $0 ^ $1 }).urlBase64 + segment.dropLast(4).suffix(2)
        guard value.hasPrefix(segment.suffix(3)) else { throw PikError.invalidInput }
        return String(value)
    }
}

enum Incoming {
    static func links(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"(?i)(?:https?://|magnet:\?)[^\s<>"“”]+"#) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            var link = String(text[range])
            while let last = link.last, "。，；）".contains(last) { link.removeLast() }
            for (a,b) in [("(", ")"), ("[", "]")] where link.hasSuffix(b) {
                if link.components(separatedBy: b).count > link.components(separatedBy: a).count { link.removeLast() }
            }
            return link
        }
    }

    static func isShare(_ value: String) -> Bool {
        guard let url = URLComponents(string: value) else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased()) &&
            ShareAddress.hosts.contains(url.host?.lowercased() ?? "") && url.percentEncodedPath.hasPrefix("/s/")
    }

    static func offline(_ text: String) throws -> String {
        guard let link = links(text).first, !isShare(link), let url = URLComponents(string: link),
              url.user == nil, url.password == nil, !link.contains("\\") else { throw PikError.invalidInput }
        if url.scheme?.lowercased() == "magnet" {
            guard url.queryItems?.contains(where: { item in
                let value = item.value?.lowercased() ?? ""
                return item.name.lowercased() == "xt" && value.hasPrefix("urn:btih:") && value.count > 9
            }) == true else { throw PikError.invalidInput }
        } else if url.host?.nonempty == nil { throw PikError.invalidInput }
        return link
    }
}

struct ShareLink: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let url: String
    let code: String
    let created: Date?
    let views: Int
    let saves: Int

    #if !arch(wasm32)
    init(_ data: JSON) throws {
        id = try data["share_id"].required().validID()
        title = data["title"].text.nonempty ?? data["share_title"].text.nonempty ?? id
        let raw = data["share_url"].text
        url = Incoming.isShare(raw) && raw.asHTTPS != nil ? raw : "https://mypikpak.com/s/" + id
        code = data["pass_code"].text
        created = data["create_time"].date
        views = data["view_count"].integer ?? 0
        saves = data["restore_count"].integer ?? 0
    }
    #endif
    /// Sample-space IDs stay local and cannot be confused with a public URL.
    init(sampleID: String, title: String, code: String, created: Date) {
        self.id = sampleID
        self.title = title
        self.code = code
        self.created = created
        url = sampleID
        views = 0
        saves = 0
    }

    var text: String { code.isEmpty ? url : "\(url)\n" + L("提取码") + "：" + code }
}

struct OpenShare: Identifiable, Sendable {
    let id: String
    let token: String
    let code: String
    var parents: [CloudItem]
    var files: [CloudItem]
}

#if !arch(wasm32)
extension PikPakClient {
    func shares() async throws -> [ShareLink] {
        let list = try await pages("drive/v1/share/list", key: "data", query: [("limit", "100"), ("thumbnail_size", "SIZE_SMALL")])
        return try list.map(ShareLink.init).unique(by: \.id)
    }

    func createShare(_ ids: [String], days: Int, protected: Bool) async throws -> ShareLink {
        guard !ids.isEmpty, ids.allSatisfy(\.isIdentifier), [1, 7, 30, -1].contains(days) else { throw PikError.invalidInput }
        let body: JSON = ["file_ids": JSON(ids), "share_to": protected ? "encryptedlink" : "publiclink",
                          "expiration_days": .int(Int64(days)), "pass_code_option": protected ? "REQUIRED" : "NOT_REQUIRED"]
        let share = try ShareLink(await api("drive/v1/share", "POST", body: body))
        guard !protected || !share.code.isEmpty else { throw PikError.pending }
        return share
    }

    func openShare(_ input: String, code: String = "", completeLimit: Int? = nil) async throws -> OpenShare {
        let address = try ShareAddress(input)
        let pass = code.trimmed.nonempty ?? address.code
        let info = try await api("drive/v1/share", query: [
            ("share_id", address.id), ("pass_code", pass), ("thumbnail_size", "SIZE_MEDIUM"),
        ])
        guard info["share_status"].text == "OK" else { throw PikError.denied }
        if completeLimit != nil {
            guard info["partial"].flag != true, info["truncated"].flag != true,
                  info["share_id"] == .null || info["share_id"].text == address.id else { throw PikError.malformed }
        }
        var opened = OpenShare(id: address.id, token: info["pass_code_token"].text, code: pass, parents: [], files: [])
        opened = try await shareFolder(opened, path: [], completeLimit: completeLimit)
        for id in address.folders {
            let matches = opened.files.filter { $0.id == id && $0.folder }
            guard matches.count == 1 else { throw PikError.unavailable }
            opened = try await shareFolder(opened, path: opened.parents + matches, completeLimit: completeLimit)
        }
        return opened
    }

    func shareFolder(_ share: OpenShare, path: [CloudItem], completeLimit: Int? = nil) async throws -> OpenShare {
        let parent = path.last?.id ?? ""
        let rows = try await pages("drive/v1/share/detail", key: "files", query: [
            ("share_id", share.id), ("parent_id", parent), ("pass_code_token", share.token),
            ("limit", "100"), ("thumbnail_size", "SIZE_SMALL"),
        ], completeLimit: completeLimit)
        if completeLimit != nil, !rows.allSatisfy({ ["file", "folder", "drive#file", "drive#folder"].contains($0["kind"].text.lowercased()) }) {
            throw PikError.malformed
        }
        var result = share
        result.parents = path
        result.files = try rows.map { try CloudItem($0, parent: parent) }
        guard Set(result.files.map(\.id)).count == result.files.count else { throw PikError.malformed }
        return result
    }

    func sharedFile(_ file: CloudItem, share: OpenShare) async throws -> FileDetails {
        guard share.id.isIdentifier, !file.folder, file.id.isIdentifier,
              share.files.contains(where: { $0.id == file.id && !$0.folder }) else { throw PikError.invalidInput }
        let data = try await api("drive/v1/share/file_info", query: [
            ("share_id", share.id), ("file_id", file.id), ("pass_code_token", share.token),
        ])
        guard data["share_status"].text == "OK" else { throw PikError.denied }
        let info = data["file_info"]
        guard info["id"].text == file.id,
              data["share_id"] == .null || data["share_id"].text == share.id else { throw PikError.malformed }
        let details = try FileDetails(info)
        guard !details.item.folder else { throw PikError.malformed }
        return details
    }

    func saveShare(_ share: OpenShare, ids: [String], to parent: String) async throws {
        guard !ids.isEmpty, Set(ids).count == ids.count, Set(ids).isSubset(of: Set(share.files.map(\.id))),
              parent.isEmpty || parent.isIdentifier else { throw PikError.invalidInput }
        var completed = 0
        for batch in ids.chunks(500) {
            var body: JSON = [
                "share_id": JSON(share.id), "pass_code_token": JSON(share.token), "file_ids": JSON(Array(batch)),
                "parent_id": JSON(parent), "specify_parent_id": true, "params": ["trace_file_ids": JSON(batch.joined(separator: ","))],
            ]
            if !share.parents.isEmpty { body["ancestor_ids"] = JSON(share.parents.map(\.id)) }
            do {
                let result = try await api("drive/v1/share/restore", "POST", body: body)
                guard result["share_status"].text == "OK" else { throw PikError.pending }
                switch result["restore_status"].text {
                case "RESTORE_COMPLETE": break
                case "RESTORE_START":
                    let id = try result["restore_task_id"].required().validID()
                    var confirmed = false
                    for _ in 0..<15 {
                        try await Task.sleep(for: .milliseconds(500))
                        let reply = try await api("drive/v1/tasks/" + id)
                        let task = reply["task"] == .null ? reply : reply["task"]
                        if task["phase"].text == "PHASE_TYPE_ERROR" { throw PikError.taskFailed }
                        if task["phase"].text == "PHASE_TYPE_COMPLETE" { confirmed = true; break }
                    }
                    guard confirmed else { throw PikError.pending }
                default: throw PikError.pending
                }
                completed += batch.count
            } catch {
                if completed > 0 { throw PikError.interrupted(completed) }
                throw error
            }
        }
    }

    func follow(_ share: OpenShare) async throws {
        _ = try await api("drive/v1/share/follow", "PUT", body: [
            "share_id": JSON(share.id), "space": "", "pass_code": JSON(share.code), "pass_code_token": JSON(share.token),
        ])
    }

    func unfollow(_ id: String) async throws {
        _ = try await api("drive/v1/share/unfollow", "PUT", body: ["share_ids": [JSON(try id.validID())], "space": ""])
    }

    func followed(updates: Bool = false) async throws -> [ShareLink] {
        var token = "0"
        var seen = Set<String>()
        var result: [ShareLink] = []
        let path = updates ? "share_updates/v1/review" : "share_updates/v1/list_follow"
        repeat {
            guard seen.insert(token).inserted else { throw PikError.repeatedPage }
            let page = try await api(path, query: [("page_token", token)])
            let records = page[updates ? "update_records" : "follow_record"].list
            for row in records {
                let record = row["share_id"] == .null ? row["share"] : row
                if let entry = try? ShareLink(record) { result.append(entry) }
            }
            let next = page["page_token"].text
            if next == token { break }
            token = next
        } while !token.isEmpty && token != "0"
        return result.unique(by: \.id)
    }
}
#endif
