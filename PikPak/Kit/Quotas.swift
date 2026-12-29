import Foundation

enum QuotaKind: String, CaseIterable, Identifiable, Sendable {
    case storage = "Storage", upload = "Upload", download = "Download"
    case offline = "Offline", daily = "DownloadDaily"
    var id: Self { self }

    var title: String {
        switch self {
        case .storage: L("云盘容量")
        case .upload: L("上传流量")
        case .download: L("下载流量")
        case .offline: L("云下载流量")
        case .daily: L("每日下载流量")
        }
    }
}

struct BrowsePreferences: Equatable, Sendable {
    var folderStats = true
    var quotas: [QuotaKind] = [.storage]
    var detailed = false
    var hiddenCategories: [Shelf]?
    var listInLibrary: Bool?
    var libraryDescending: Bool?
    var groupBy: String?
    var libraryList: Bool {
        get { listInLibrary ?? false }
        set { listInLibrary = newValue }
    }

    mutating func show(_ kind: QuotaKind, visible: Bool) {
        if visible { quotas.append(kind) }
        else { quotas.removeAll { $0 == kind } }
        normalize()
    }

    mutating func normalize() {
        if let hidden = hiddenCategories {
            let unique = Set(hidden)
            hiddenCategories = unique.isEmpty ? nil : Shelf.allCases.filter(unique.contains)
        }
        let selected = Set(quotas)
        quotas = QuotaKind.allCases.filter(selected.contains)
    }
}

struct AccountQuota: Sendable, Equatable {
    let used: Int64?
    let total: Int64?
    var unlimited = false

    var remaining: Int64? {
        guard !unlimited, let used, let total else { return nil }
        return used > total ? 0 : total - used
    }

    var fraction: Double? {
        guard !unlimited, let used, let total, total > 0 else { return nil }
        return max(0, min(1, Double(used) / Double(total)))
    }

    var summary: String {
        if unlimited {
            if let used { return Display.bytes(used) + " / " + L("不限量") }
            return L("不限量")
        }
        if let used, let total { return Display.bytes(used) + " / " + Display.bytes(total) }
        if let used { return L("已用") + " " + Display.bytes(used) }
        if let total { return L("总计") + " " + Display.bytes(total) }
        return L("未知")
    }
}

struct AccountInfo: Sendable {
    var name: String
    var limit: Int64
    var used: Int64
    var trash: Int64
    var plan: String?
    var expiry: String?
    var unlimited = false
    var hasLimit = true
    var hasUsage = true
    var bands: [QuotaKind: AccountQuota] = [:]
    var transferExpiry: String?
}

extension AccountInfo {
    #if !arch(wasm32)
    /// The service reports consumed bytes in assets. Only the daily band
    /// uses zero as the unlimited sentinel, independently of the plan.
    static func parse(user: JSON?, membership: JSON?, storage: JSON, amounts: JSON?) -> Self {
        var transfer: [QuotaKind: AccountQuota] = [:]
        let keys: [(QuotaKind, String)] = [(.upload, "upload"), (.download, "download"),
                                           (.offline, "offline"), (.daily, "download_daily")]
        let base = amounts?["base"]
        for (kind, key) in keys {
            guard let band = base?[key] else { continue }
            let used = band["assets"].size
            let total = band["total_assets"].size
            guard used != nil || total != nil else { continue }
            let unlimited = kind == .daily && total == 0
            transfer[kind] = AccountQuota(used: used, total: unlimited ? nil : total, unlimited: unlimited)
        }
        return Self(name: user?["name"].text.nonempty ?? user?["email"].text ?? "",
                    limit: storage["limit"].size ?? 0, used: storage["usage"].size ?? 0,
                    trash: storage["usage_in_trash"].size ?? 0, plan: membership?["data"]["type"].text.nonempty,
                    expiry: membership?["data"]["expire"].text.nonempty,
                    unlimited: storage["is_unlimited"].flag == true, hasLimit: storage["limit"].size != nil,
                    hasUsage: storage["usage"].size != nil, bands: transfer, transferExpiry: base?["expire_time"].text.nonempty)
    }
    #endif

    func quota(_ kind: QuotaKind) -> AccountQuota? {
        guard kind == .storage else { return bands[kind] }
        guard hasLimit || hasUsage || unlimited else { return nil }
        return AccountQuota(used: hasUsage ? used : nil, total: hasLimit && !unlimited ? limit : nil, unlimited: unlimited)
    }
}

#if !arch(wasm32)
extension BrowsePreferences: Codable {}
extension QuotaKind: Codable {}
#endif
