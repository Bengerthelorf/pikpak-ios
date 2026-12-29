#if !arch(wasm32)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(iOS)
import Security
#endif

/// Shared only by the main application and its Files provider. This structure
/// cannot refresh a session and contains neither an account name nor a password.
struct FilesGrant: Codable, Sendable, Equatable {
    let domain: UUID
    let device: String
    let access: String
    let verification: String
    let expires: Date

    func validate(_ expected: UUID, now: Date = Date()) throws {
        guard expected == domain, !access.isEmpty, !device.isEmpty, !verification.isEmpty,
              expires.timeIntervalSince(now) > 0 else { throw PikError.signedOut }
    }

    /// Only resolve the file shown by the last app-published revision.
    /// The content request uses a new, anonymous URLRequest.
    func contentRequest(for document: ProviderDocument, http: any HTTPTransport = HTTPClient.shared) async throws -> URLRequest {
        try validate(domain)
        guard !document.folder, let length = document.bytes, (0...ProviderDocument.maximumBytes).contains(length) else {
            throw PikError.oversized
        }
        let path = "drive/v1/files/" + (try document.id.validID())
        var request = try URLRequest(https: DriveEndpoint.url.appendingPathComponent(path))
        request.authorizeDrive(device: device, verification: verification, access: access)
        let payload = try await http.send(request, limit: 2 << 20).checkedJSON()
        var file = payload["file"] == .null ? payload : payload["file"]
        if file["id"] == .null { file["id"] = JSON(document.id) }
        let details = try FileDetails(file)
        guard document.matches(details.item) else { throw PikError.stale }
        guard let url = details.download else { throw PikError.unavailable }
        try validate(domain)
        return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    }
}

#if os(iOS)
/// Two products share a dedicated access group. Widgets and Share extensions
/// belong to neither this keychain group nor this filesystem container.
enum ProviderAccess {
    static var root: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "PikPakFilesGroup") as? String,
              group.hasPrefix("group."), !group.contains("$(") else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.resolvingSymlinksInPath()
    }

    private static func query() throws -> [String: Any] {
        guard let access = Bundle.main.object(forInfoDictionaryKey: "PikPakFilesKeychain") as? String,
              !access.contains("$("), access.hasSuffix(".files-access") else { throw PikError.denied }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: access,
            kSecAttrService as String: access,
            kSecAttrAccount as String: "read-only-session",
        ]
    }

    static func read(_ domain: UUID) throws -> FilesGrant {
        var item = try query()
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            throw PikError.signedOut
        }
        let lease = try JSONDecoder().decode(FilesGrant.self, from: data)
        try lease.validate(domain)
        return lease
    }

    #if !PIKPAK_FILE_PROVIDER
    static func save(_ grant: FilesGrant) throws {
        try grant.validate(grant.domain)
        let lookup = try query()
        let fields: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(grant),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var status = SecItemUpdate(lookup as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(lookup.merging(fields) { _, b in b } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PikError.denied }
    }

    static func revoke() throws {
        let status = SecItemDelete(try query() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PikError.denied }
    }
    #endif
}
#endif
#endif
