import Foundation

enum PikError: LocalizedError, Equatable, Sendable {
    case invalidInput, malformed, repeatedPage, signedOut, ownerChanged, credentials
    case verify(URL, String? = nil)
    case service(Int, String)
    case unavailable, denied, taskFailed, pending, interrupted(Int)
    case badArchive, unsafeFile, oversized, damaged, wrongPassword, stale, demo, duplicate

    var errorDescription: String? {
        let key: String
        switch self {
        case .invalidInput: key = "请检查输入的内容。"
        case .malformed: key = "服务返回的数据不完整。请稍后刷新。"
        case .repeatedPage: key = "服务器重复返回同一页，已停止加载。"
        case .signedOut: key = "登录已过期，请重新登录。"
        case .ownerChanged: key = "账号已切换，操作已停止。"
        case .credentials: key = "登录失败，请检查账号和密码。"
        case .verify: key = "PikPak 需要你完成安全验证。"
        case .service(let code, let reason):
            return [L("请求失败"), "(\(code))", reason].filter { !$0.isEmpty }.joined(separator: " ")
        case .unavailable: key = "当前没有可用的资源。"
        case .denied: key = "没有访问权限或可用额度。"
        case .taskFailed: key = "云端任务未完成，请查看任务详情。"
        case .pending: key = "云端可能已接收操作，请刷新确认后再试。"
        case .interrupted(let count): return L("已处理 %@ 项。请刷新后再试。").replacingOccurrences(of: "%@", with: String(count))
        case .badArchive: key = "暂不支持此文件的格式或加密方式。"
        case .unsafeFile: key = "文件名或路径无效。"
        case .oversized: key = "文件过大，无法安全预览。"
        case .damaged: key = "文件校验失败，请重新下载。"
        case .wrongPassword: key = "密码不正确或备份已损坏。"
        case .stale: key = "数据已变化，请刷新后重试。"
        case .demo: key = "示例空间仅使用本机数据。登录后可使用此云端功能。"
        case .duplicate: key = "已存在同名项目。"
        }
        return L(key)
    }
}

/// Runtime strings (including errors and model-derived labels) use the same
/// localized resource as SwiftUI's string literals.
func L(_ key: String) -> String {
    #if arch(wasm32)
    key
    #else
    NSLocalizedString(key, comment: "")
    #endif
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonempty: String? { trimmed.isEmpty ? nil : self }
    var asHTTPS: URL? {
        guard let parts = URLComponents(string: self),
              parts.scheme?.lowercased() == "https", parts.host?.nonempty != nil,
              parts.user == nil, parts.password == nil,
              !contains("\\"), !unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        return parts.url
    }
    var isIdentifier: Bool {
        !isEmpty && utf8.count <= 256 && utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
    var isSafeName: Bool {
        !trimmed.isEmpty && self != "." && self != ".." && !contains("/") && !contains("\\")
            && !unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) && utf8.count <= 255
    }
    func validID() throws -> String {
        guard isIdentifier else { throw PikError.invalidInput }
        return self
    }
    func fileName() throws -> String {
        guard isSafeName else { throw PikError.unsafeFile }
        return self
    }

    func captures(_ pattern: String, options: NSRegularExpression.Options = [.caseInsensitive]) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options),
              let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (0..<match.numberOfRanges).map {
            Range(match.range(at: $0), in: self).map { String(self[$0]) } ?? ""
        }
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    var urlBase64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init?(urlBase64 text: String) {
        let normal = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: normal + String(repeating: "=", count: (4 - normal.utf8.count % 4) % 4))
    }
}

extension Date {
    static func cloud(_ string: String) -> Date? {
        guard !string.isEmpty else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string))
            ?? (try? Date.ISO8601FormatStyle().parse(string))
    }
}

enum Display {
    static func bytes(_ count: Int64) -> String {
        #if arch(wasm32)
        var units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(count)
        while value >= 1000 && units.count > 1 { value /= 1000; units.removeFirst() }
        return String(Double(Int(value * 10)) / 10) + " " + units[0]
        #else
        ByteCountFormatter.string(fromByteCount: max(count, 0), countStyle: .file)
        #endif
    }
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "–:–" }
        let n = Int(seconds)
        func padded(_ value: Int) -> String { (value < 10 ? "0" : "") + String(value) }
        let seconds = padded(n % 60)
        if n >= 3600 { return "\(n / 3600):" + padded(n / 60 % 60) + ":" + seconds }
        return "\(n / 60):" + seconds
    }
}

extension Sequence {
    func unique<ID: Hashable>(by id: (Element) -> ID) -> [Element] {
        var seen = Set<ID>()
        return filter { seen.insert(id($0)).inserted }
    }
}

extension Array {
    func chunks(_ size: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: count, by: size).map { self[$0..<Swift.min(count, $0 + size)] }
    }
}
