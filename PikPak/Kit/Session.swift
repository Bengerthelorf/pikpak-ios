#if !arch(wasm32)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct Session: Codable, Equatable, Sendable {
    let username: String
    let deviceID: String
    let subject: String
    var access: String
    var refresh: String
    var expires: Date
    var verification: String
    var verificationExpires: Date

    var owner: String { subject.nonempty ?? "device-\(deviceID)" }
    var namespace: String { Digest.sha256(Data(owner.utf8)).hex }
}

/// Interoperability profile from Bengerthelorf/pikpaktui, src/pikpak/mod.rs.
/// The service binds these published client parameters together. They are
/// not user credentials. The server can still demand interactive verification.
private enum ServiceProfile {
    static let auth = URL(string: "https://user.mypikpak.com")!
    static let drive = DriveEndpoint.url
    static let client = "YNxT9w7GMdWvEOKa"
    static let clientParameter = "dbw2OtmVEeuUvIptb1Coyg"
    static let version = DriveEndpoint.version
    static let package = DriveEndpoint.package
    static let agent = DriveEndpoint.agent

    static func meta(device: String, subject: String, date: Date) -> JSON {
        let timestamp = String(Int64(date.timeIntervalSince1970 * 1000))
        let steps = [
            "SOP04dGzk0TNO7t7t9ekDbAmx+eq0OI1ovEx", "nVBjhYiND4hZ2NCGyV5beamIr7k6ifAsAbl",
            "Ddjpt5B/Cit6EDq2a6cXgxY9lkEIOw4yC1GDF28KrA", "VVCogcmSNIVvgV6U+AochorydiSymi68YVNGiz",
            "u5ujk5sM62gpJOsB/1Gu/zsfgfZO", "dXYIiBOAHZgzSruaQ2Nhrqc2im",
            "z5jUTBSIpBN9g4qSJGlidNAutX6", "KJE2oveZ34du/g1tiimm",
        ]
        let value = steps.reduce(client + version + package + device + timestamp) { Digest.md5($0 + $1) }
        var meta: JSON = ["client_version": JSON(version), "package_name": JSON(package),
                          "timestamp": JSON(timestamp), "captcha_sign": JSON("1." + value)]
        if !subject.isEmpty { meta["user_id"] = JSON(subject) }
        return meta
    }
}

enum SignIn {
    static func login(username: String, password: String, answer: String? = nil,
                      http: any HTTPTransport = HTTPClient.shared) async throws -> Session {
        let name = username.trimmed
        guard !name.isEmpty, !password.isEmpty else { throw PikError.invalidInput }
        let id = Digest.md5(name)
        let token: String
        let expiry: Date
        if let answer {
            guard ServiceChallenge.valid(answer) else { throw PikError.denied }
            token = answer
            expiry = .distantPast
        } else {
            let challenge = ServiceChallenge()
            let request: JSON = [
                "redirect_uri": JSON(challenge.redirect),
                "action": "POST:https://user.mypikpak.com/v1/auth/signin",
                "client_id": JSON(ServiceProfile.client), "device_id": JSON(id), "meta": ["username": JSON(name)],
            ]
            let value = try await post("v1/shield/captcha/init", request, device: id, http: http, expected: challenge.state)
            token = try verification(value, expected: challenge.state)
            expiry = Date().addingTimeInterval(value["expires_in"].number ?? 0)
        }
        let request: JSON = [
            "username": JSON(name), "password": JSON(password), "grant_type": "password",
            "captcha_token": JSON(token), "client_id": JSON(ServiceProfile.client),
            "client_secret": JSON(ServiceProfile.clientParameter),
        ]
        let result = try await post("v1/auth/signin", request, device: id, http: http)
        guard let validity = result["expires_in"].number, validity > 0 else { throw PikError.malformed }
        return try Session(username: name, deviceID: id, subject: result["sub"].text,
                           access: result["access_token"].required(), refresh: result["refresh_token"].required(),
                           expires: Date().addingTimeInterval(validity),
                           verification: token, verificationExpires: expiry)
    }

    static func verification(_ payload: JSON, expected: String?) throws -> String {
        if let token = payload["captcha_token"].text.nonempty, ServiceChallenge.valid(token) { return token }
        if let url = payload["url"].url { throw PikError.verify(url, expected) }
        throw PikError.denied
    }

    fileprivate static func post(_ path: String, _ body: JSON, device: String, http: any HTTPTransport,
                                 access: String? = nil, expected: String? = nil) async throws -> JSON {
        let query = access == nil ? [] : [("client_id", ServiceProfile.client)]
        var request = try URLRequest(https: ServiceProfile.auth.appendingPathComponent(path),
                                     method: "POST", query: query, json: body)
        request.setValue(device, forHTTPHeaderField: "X-Device-Id")
        request.setValue(ServiceProfile.agent, forHTTPHeaderField: "User-Agent")
        if let access { request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization") }
        let reply = try await http.send(request, limit: 512 * 1024)
        if !reply.succeeded, let url = reply.json["url"].url { throw PikError.verify(url, expected) }
        if path == "v1/auth/signin", [400, 401, 403].contains(reply.status) { throw PikError.credentials }
        if path == "v1/auth/token", [400, 401, 403].contains(reply.status) { throw PikError.signedOut }
        return try reply.checkedJSON()
    }

    fileprivate static func renew(_ session: Session, http: any HTTPTransport) async throws -> Session {
        let payload: JSON = [
            "grant_type": "refresh_token", "refresh_token": JSON(session.refresh),
            "client_id": JSON(ServiceProfile.client), "client_secret": JSON(ServiceProfile.clientParameter),
        ]
        let reply = try await post("v1/auth/token", payload, device: session.deviceID, http: http)
        if let subject = reply["sub"].text.nonempty, !session.subject.isEmpty, subject != session.subject {
            throw PikError.ownerChanged
        }
        guard let duration = reply["expires_in"].number, duration > 0 else { throw PikError.malformed }
        var updated = session
        updated.access = try reply["access_token"].required()
        updated.refresh = reply["refresh_token"].text.nonempty ?? session.refresh
        updated.expires = Date().addingTimeInterval(duration)
        return updated
    }

    fileprivate static func verifyAction(_ action: String, session: Session, http: any HTTPTransport) async throws -> Session {
        let challenge = ServiceChallenge()
        let payload: JSON = [
            "action": JSON(action), "captcha_token": JSON(session.verification),
            "client_id": JSON(ServiceProfile.client), "device_id": JSON(session.deviceID),
            "meta": ServiceProfile.meta(device: session.deviceID, subject: session.subject, date: Date()),
            "redirect_uri": JSON(challenge.redirect),
        ]
        let reply = try await post("v1/shield/captcha/init", payload, device: session.deviceID,
                                   http: http, access: session.access, expected: challenge.state)
        var updated = session
        updated.verification = try verification(reply, expected: challenge.state)
        updated.verificationExpires = Date().addingTimeInterval(reply["expires_in"].number ?? 0)
        return updated
    }
}

/// Each client is permanently bound to one account. A refresh is shared by
/// concurrent callers, and invalidation cancels it before any further save.
actor PikPakClient {
    typealias Persistence = @Sendable (Session) throws -> Void
    typealias Recovery = @Sendable (Session) async throws -> Session
    nonisolated let owner: String
    nonisolated let hasSubject: Bool
    nonisolated let http: any HTTPTransport
    private var session: Session
    private var active = true
    private let persist: Persistence
    private let recover: Recovery?
    private var lastRecovery = Date.distantPast
    private var renewal: Task<Void, Error>?
    private var verification: Task<Void, Error>?
    private var verifiedAction: String?

    init(session: Session, http: any HTTPTransport = HTTPClient.shared,
         recover: Recovery? = nil, persist: @escaping Persistence = { _ in }) {
        self.owner = session.owner
        self.hasSubject = !session.subject.isEmpty
        self.session = session
        self.http = http
        self.persist = persist
        self.recover = recover
    }

    func filesGrant(domain: UUID) async throws -> FilesGrant {
        try await refresh()
        try await validate("GET:/drive/v1/files")
        try checkActive()
        let expiry = min(session.expires, session.verificationExpires, Date.now.addingTimeInterval(3600))
        let grant = FilesGrant(domain: domain, device: session.deviceID, access: session.access,
                               verification: session.verification, expires: expiry)
        try grant.validate(domain)
        return grant
    }

    func applyVerification(_ answer: String) throws {
        try checkActive()
        guard ServiceChallenge.valid(answer) else { throw PikError.invalidInput }
        session.verification = answer
        session.verificationExpires = Date().addingTimeInterval(120)
        try persist(session)
    }

    func invalidate() {
        active = false
        renewal?.cancel()
        verification?.cancel()
    }

    func checkActive() throws {
        guard active else { throw PikError.ownerChanged }
        try Task.checkCancellation()
    }

    /// User-initiated recovery shares the same in-flight request as automatic
    /// recovery. No caller receives the password or a client for another user.
    func retryLogin() async throws {
        try await refresh(rejected: session.access, passwordOnly: true, manual: true)
    }

    private func refresh(rejected: String? = nil, passwordOnly: Bool = false, manual: Bool = false) async throws {
        try checkActive()
        if let renewal { return try await renewal.value }
        if let rejected {
            guard session.access == rejected else { return }
        } else if session.expires.timeIntervalSinceNow > 60 { return }
        let task = Task {
            defer { self.renewal = nil }
            let original = self.session
            let updated: Session
            do {
                guard !passwordOnly, !original.refresh.isEmpty else { throw PikError.signedOut }
                updated = try await SignIn.renew(original, http: self.http)
            } catch PikError.signedOut {
                try self.checkActive()
                guard let recover = self.recover, manual || self.lastRecovery.timeIntervalSinceNow < -60
                else { throw PikError.signedOut }
                self.lastRecovery = .now
                let fresh = try await recover(original)
                try self.checkActive()
                guard fresh.owner == self.owner, fresh.username == original.username,
                      fresh.deviceID == original.deviceID else { throw PikError.ownerChanged }
                try self.persist(fresh)
                self.session = fresh
                self.verifiedAction = nil
                return
            }
            try self.checkActive()
            var next = self.session
            next.access = updated.access
            next.refresh = updated.refresh
            next.expires = updated.expires
            try self.persist(next)
            self.session = next
        }
        renewal = task
        try await task.value
    }

    private func validate(_ action: String, rejected: String? = nil) async throws {
        try checkActive()
        if let verification {
            try await verification.value
            try checkActive()
        }
        let valid = !session.verification.isEmpty && session.verificationExpires.timeIntervalSinceNow > 30
        if valid && (rejected == nil || (verifiedAction == action && rejected != session.verification)) { return }
        if let verification { return try await verification.value }
        let task = Task {
            defer { self.verification = nil }
            let updated = try await SignIn.verifyAction(action, session: self.session, http: self.http)
            try self.checkActive()
            guard self.session.access == updated.access else { return }
            self.session.verification = updated.verification
            self.session.verificationExpires = updated.verificationExpires
            self.verifiedAction = action
            try self.persist(self.session)
        }
        verification = task
        try await task.value
    }

    func api(_ path: String, _ method: String = "GET", query: [(String, String)] = [],
             body: JSON? = nil, authHost: Bool = false) async throws -> JSON {
        let base = authHost ? ServiceProfile.auth : ServiceProfile.drive
        var request = try URLRequest(https: base.appendingPathComponent(path), method: method, query: query, json: body)
        let action = method + ":/" + path
        try await refresh()
        let validating = session.access
        do { try await validate(action) }
        catch PikError.signedOut {
            try await refresh(rejected: validating)
            try await validate(action)
        }
        var retriedAccess = false
        var retriedLogin = false
        var retriedVerification = false
        while true {
            try checkActive()
            let credentials = session
            request.authorizeDrive(device: credentials.deviceID, verification: credentials.verification,
                                   access: credentials.access)
            let response: HTTPReply
            do {
                response = try await http.send(request, limit: 16 << 20)
            } catch {
                try checkActive()
                // Never replay a mutation whose reply may have been lost.
                if method != "GET" { throw PikError.pending }
                throw error
            }
            try checkActive()
            let failure = response.succeeded ? JSON.null : response.json
            let denied = ["error", "error_code"].contains { failure[$0].text.uppercased() == "UNAUTHENTICATED" }
            if response.status == 401 || denied {
                if !retriedAccess {
                    retriedAccess = true
                    try await refresh(rejected: credentials.access)
                } else if !retriedLogin && recover != nil {
                    retriedLogin = true
                    try await refresh(rejected: credentials.access, passwordOnly: true)
                } else { throw PikError.signedOut }
                try await validate(action)
                continue
            }
            let needsVerification = ["error", "reason", "error_description"].contains {
                ["captcha_invalid", "risklimited", "risk_limited"].contains(failure[$0].text.lowercased())
            }
            if !retriedVerification && failure["error_code"].integer == 9 && needsVerification {
                retriedVerification = true
                try await validate(action, rejected: credentials.verification)
                continue
            }
            return try response.checkedJSON()
        }
    }

    func pages(_ path: String, key: String, query: [(String, String)], maxPages: Int? = nil,
               completeLimit: Int? = nil) async throws -> [JSON] {
        var rows: [JSON] = []
        var cursor = PageCursor()
        repeat {
            let payload = try await api(path, query: query + cursor.query)
            if let completeLimit {
                guard payload.members[key] != nil, payload["partial"].flag != true, payload["truncated"].flag != true,
                      cursor.count < 4096 else { throw PikError.malformed }
                let page = try payload[key].requireList()
                guard rows.count + page.count <= completeLimit else { throw PikError.oversized }
                rows += page
            } else if payload.members[key] != nil { rows += try payload[key].requireList() }
            try cursor.advance(payload)
            if let maxPages, cursor.count >= maxPages { break }
        } while cursor.more
        return rows
    }
}

struct PageCursor: Sendable {
    private var seen = Set<String>()
    private var token = ""
    private(set) var count = 0
    var more: Bool { !token.isEmpty }
    var query: [(String, String)] { more ? [("page_token", token)] : [] }

    mutating func advance(_ page: JSON) throws {
        count += 1
        token = page["next_page_token"].text
        if more && !seen.insert(token).inserted { throw PikError.repeatedPage }
    }
}
#endif
