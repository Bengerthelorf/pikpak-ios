import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if !arch(wasm32)
private struct ObjectUpload: Sendable {
    let url: URL
    let resource: String
    let access: String
    let secret: String
    let token: String
    let http: any HTTPTransport

    init(params: JSON, http: any HTTPTransport) throws {
        let host = try params["endpoint"].required().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let key = try params["key"].required()
        let bucket = try params["bucket"].required()
        guard let origin = ("https://" + host).asHTTPS, origin.host == host,
              !key.split(separator: "/", omittingEmptySubsequences: false).contains(where: { ["", ".", ".."].contains($0) })
        else { throw PikError.malformed }
        self.url = origin.appendingPathComponent(key)
        self.resource = "/" + bucket + "/" + key
        self.access = try params["access_key_id"].required()
        self.secret = try params["access_key_secret"].required()
        self.token = try params["security_token"].required()
        self.http = http
    }

    func send(_ method: String, query: String, body: Data? = nil) async throws -> HTTPReply {
        try Task.checkCancellation()
        guard let endpoint = (url.absoluteString + "?" + query).asHTTPS else { throw PikError.invalidInput }
        var request = URLRequest(url: endpoint)
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let stamp = date.string(from: Date())
        let type = "application/octet-stream"
        let canonical = "\(method)\n\n\(type)\n\(stamp)\nx-oss-security-token:\(token)\n\(resource)?\(query)"
        let signature = Digest.mac(Data(canonical.utf8), key: Data(secret.utf8), legacy: true).base64EncodedString()
        request.httpMethod = method
        request.httpBody = body
        request.setValue("OSS \(access):\(signature)", forHTTPHeaderField: "Authorization")
        request.setValue(stamp, forHTTPHeaderField: "Date")
        request.setValue(token, forHTTPHeaderField: "x-oss-security-token")
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        let reply = try await http.send(request, limit: 1 << 20)
        guard reply.succeeded else { throw PikError.service(reply.status, "OSS") }
        return reply
    }

    func sendFile(_ file: URL, size: Int64, progress: @escaping TransferProgress,
                  check: @escaping @Sendable () async throws -> Void) async throws {
        try await check()
        let reply = try await send("POST", query: "uploads")
        let text = String(decoding: reply.data, as: UTF8.self)
        guard let upload = text.captures(#"<UploadId>([A-Za-z0-9_-]+)</UploadId>"#)?[1] else { throw PikError.malformed }
        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        let partSize = max(10 << 20, Int((size + 9999) / 10000))
        guard partSize <= 64 << 20 else { throw PikError.oversized }
        var offset: Int64 = 0
        var number = 1
        var xml = "<CompleteMultipartUpload>"
        progress(.uploading, 0, size)
        repeat {
            try Task.checkCancellation()
            try await check()
            let count = min(size - offset, Int64(partSize))
            let data = try source.read(upToCount: Int(count)) ?? Data()
            guard data.count == count else { throw PikError.damaged }
            let query = "partNumber=\(number)&uploadId=\(upload)"
            let part: HTTPReply
            do { part = try await send("PUT", query: query, body: data) }
            catch let error as URLError where [.timedOut, .networkConnectionLost].contains(error.code) {
                // Replacing the same numbered part is idempotent.
                try await check()
                part = try await send("PUT", query: query, body: data)
            }
            guard let tag = part.header("etag")?.nonempty, !tag.contains("<"), !tag.contains("&") else { throw PikError.malformed }
            xml += "<Part><PartNumber>\(number)</PartNumber><ETag>\(tag)</ETag></Part>"
            offset += count
            number += 1
            progress(.uploading, offset, size)
        } while offset < size
        xml += "</CompleteMultipartUpload>"
        progress(.finishing, size, size)
        try await check()
        let final = try await send("POST", query: "uploadId=" + upload, body: Data(xml.utf8))
        if String(decoding: final.data, as: UTF8.self).contains("<Error>") { throw PikError.taskFailed }
    }
}

extension PikPakClient {
    @discardableResult
    nonisolated func upload(_ source: URL, name: String, parent: String,
                            check: @escaping @Sendable () async throws -> Void = { try Task.checkCancellation() },
                            progress: @escaping TransferProgress = { _,_,_ in }) async throws -> String {
        try await checkActive()
        guard parent.isEmpty || parent.isIdentifier else { throw PikError.invalidInput }
        let size = try ContentID.length(source)
        let hash = try ContentID.hash(source, progress: progress)
        progress(.preparing, 0, size)
        let body: JSON = [
            "kind": "drive#file", "name": JSON(try name.fileName()), "size": JSON(String(size)), "parent_id": JSON(parent),
            "hash": JSON(hash), "upload_type": "UPLOAD_TYPE_RESUMABLE", "objProvider": ["provider": "UPLOAD_TYPE_UNKNOWN"],
        ]
        try await check()
        let reply = try await api("drive/v1/files", "POST", body: body)
        let file = reply["file"]
        let id = try file["id"].required().validID()
        if file["phase"].text == "PHASE_TYPE_COMPLETE" {
            progress(.finishing, size, size)
            return id
        }
        let target = try ObjectUpload(params: reply["resumable"]["params"], http: http)
        try await target.sendFile(source, size: size, progress: progress, check: check)
        for attempt in 0..<20 {
            if attempt > 0 { try await Task.sleep(for: .seconds(1)) }
            try await check()
            let result = try await api("drive/v1/files/" + id)
            if result["phase"].text == "PHASE_TYPE_COMPLETE" { return id }
            if result["phase"].text == "PHASE_TYPE_ERROR" { throw PikError.taskFailed }
        }
        throw PikError.pending
    }
}
#endif
