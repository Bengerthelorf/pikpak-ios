import Foundation

/// Only index controls that the current workspace can reach. Never pass
/// account credentials, file names or URLs with query strings to this type.
struct SettingsLookup {
    var account: Bool
    var systemAPIs: Bool
    var restricted = false
    var sourceNames: [String] = []

    enum Page: String, CaseIterable, Sendable {
        case account, browsing, quotas, space, appearance, privacy, library, display, providers
        case player, video, gestures, captions, comments
        case tools, transfers, folderBackup, updates, cache, sync, files, about
    }

    struct Match: Identifiable, Equatable, Sendable {
        var id: Page
        var title: String
        var context: String?
    }

    func matches(_ query: String) -> [Match] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        var results: [Match] = []
        for page in Page.allCases {
            let labels = labels(for: page)
            guard let heading = labels.first else { continue }
            if page == .video && words.contains(where: { $0.lowercased() == "4k" }) { continue }
            let terms = labels + [aliases(for: page)] + (page == .providers ? sourceNames : [])
            guard words.allSatisfy({ word in terms.contains { $0.localizedStandardContains(word) } }) else { continue }
            // A parent name may be part of the query, e.g. "播放器 补帧".
            let specific = words.filter { !heading.localizedStandardContains($0) }
            if specific.isEmpty && (page == .gestures || page == .video) { continue }
            let title = labels.dropFirst().first { label in
                !specific.isEmpty && specific.allSatisfy { label.localizedStandardContains($0) }
            }
            let fallback: String?
            switch page {
            case .video, .gestures: fallback = labels[1]
            case .player where words.contains(where: { Self.qualityAliases.localizedStandardContains($0) }):
                fallback = L("默认画质")
            default: fallback = nil
            }
            let text = title ?? fallback ?? heading
            results.append(Match(id: page, title: text, context: text == heading ? nil : heading))
        }
        return results
    }

    /// The first label is the navigation title. Child labels are visible
    /// control names, so a translated search result can be recognized in situ.
    private func labels(for page: Page) -> [String] {
        switch page {
        case .account: return account ? [L("管理账号"), L("切换账号"), L("添加账号"), L("登录"), L("重试登录"), L("记住密码"), L("忘记已保存的密码"), L("容量"), L("会员"), L("退出登录")] : []
        case .browsing: return [L("首页与浏览"), L("启动页"), L("显示缩略图"), L("图标视图"), L("文件夹排在最前"), L("显示文件夹统计"), L("排序方式"), L("降序排列"), L("分组方式")]
        case .quotas: return [L("容量与流量"), L("显示剩余额度")] + QuotaKind.allCases.map(\.title)
        case .space: return [L("分析云盘空间"), L("重复文件"), L("云盘活动")]
        case .appearance: return systemAPIs ? [L("外观与语言"), L("浅色"), L("深色"), L("跟随系统"), L("应用语言")] : [L("外观"), L("浅色"), L("深色"), L("跟随系统")]
        case .privacy: return account ? [L("隐私与小组件"), L("返回应用时验证身份"), L("隐藏应用切换器预览"), L("在小组件中显示继续观看"), L("常用文件夹")] : []
        case .library: return [L("影视库目录"), L("添加目录")] + (account ? [L("目录配对"), L("自动更新目录"), L("排除目录")] : [])
        case .display: return [L("显示的分类"), L("以列表浏览影视库"), L("恢复全部分类")] +
            Shelf.allCases.filter { $0 != .restricted || restricted }.map(\.title) +
            (restricted ? [L("在继续观看中显示"), L("在全部作品中显示")] : [])
        case .providers: return account ? [L("资料来源"), "TMDB", "MetaTube", "ThePornDB", L("自定义规则"), L("海报"), L("测试已启用的来源"), L("并行查询来源"), L("资料库并发数")] : []
        case .player:
            var list = [L("播放器"), L("默认画质"), L("优先播放离线文件"), L("自动连播"), L("播放速度"), L("播放网速"), L("自动加载同名字幕"), L("视频控制"), L("系统控制"), L("扩展控制")]
            if account {
                list += [L("允许后台播放"), L("同步 PikPak 播放进度"), L("续播查询上限")]
            } else if systemAPIs {
                list += [L("播放测试片段"), L("用本机视频试播")]
            }
            return list
        case .video: return [L("播放器"), L("本机画面处理"), L("运动补帧"), L("输出分辨率"), L("自定义输出分辨率"), L("按片源分辨率设置"), L("画面增强"), L("锐化"), L("自动调节"), L("轻量增强")]
        case .gestures: return [L("播放器"), L("扩展控制手势"), L("长按加速"), L("双击跳转")]
        case .captions:
            var list = [L("字幕与弹幕样式"), L("字号"), L("位置"), L("字幕样式"), L("首选语言"), L("外挂字幕编码"), L("显示弹幕"), L("不透明度"), L("显示区域"), L("横穿屏幕时间"), L("滚动弹幕"), L("顶部弹幕"), L("底部弹幕")]
            if systemAPIs { list += [L("第一字幕延迟"), L("第二字幕延迟"), L("屏蔽词")] }
            return list
        case .comments: return account ? [L("弹幕服务"), L("弹弹play"), L("自动加载弹幕")] : []
        case .tools: return [L("本机工具"), L("计算本地文件 GCID"), L("核对 GCID")] +
            (systemAPIs ? [L("播放本机视频")] : []) + (account ? [L("打开 ZIP 或种子文件")] : [])
        case .transfers: return [L("下载与储存空间"), L("下载限速"), L("下载速度上限"), L("离线库")] +
            (account ? [L("实时活动"), L("传输通知"), L("在灵动岛和锁定屏幕显示索引进度")] : [])
        case .folderBackup: return account ? [L("文件夹备份"), L("选取相簿"), L("自动备份相簿"), L("自动备份文件夹"), L("本机文件夹"), L("仅在接通电源时")] : []
        case .updates: return [L("追更提醒"), L("分享目录")] + (account ? [L("通知我有新文件"), L("后台任务")] : [L("关注示例分享")])
        case .cache: return account ? [L("管理缓存"), L("预载目录索引"), L("预载云盘缩略图"), L("在本机缓存图片"), L("预载海报与剧照"), L("清除访问记录"), L("重试未配对的作品")] : []
        case .sync:
            var list = [L("同步"), L("备份所选内容"), L("恢复所选内容")]
            if account { list += [L("换机"), L("加密备份"), L("同步密码"), L("清理云端备份"), L("自动同步"), L("冲突与历史版本"), L("冲突副本"), "Android", "PikPak-Droid"] }
            return list
        case .files: return account ? [L("系统文件访问"), L("在“文件”中浏览"), L("允许只读访问")] : []
        case .about: return [L("关于 PikPak"), L("版本"), L("开源许可"), L("致谢")]
        }
    }

    private static let qualityAliases = "原画 原畫 清晰度 解析度 4K 2160p 1440p 1080p 720p 480p 360p source quality"

    /// Accept commonly used terms from Android and the other supported languages.
    /// These aliases are for matching only. The UI shows the localized control.
    private func aliases(for page: Page) -> String {
        switch page {
        case .account: return "account login retry password 重新登录 重新登入 重試登入 記住密碼"
        case .browsing: return "首页 首頁 startup thumbnail folder stats sort order"
        case .quotas: return "剩余额度 流量 配额 配額 quota storage remaining allowance"
        case .space: return "热力图 熱力圖 重複檔案 duplicates heatmap disk usage"
        case .appearance: return "主题 主題 外觀 theme dark light"
        case .privacy: return "Face ID Touch ID 應用鎖 应用锁 widget 小工具 隐藏预览 privacy"
        case .library: return "影音库 影音庫 媒体库 媒體庫 library"
        case .display: return "分类 分類 categories"
        case .providers: return "元数据 刮削 配對 metadata JSON"
        case .player: return Self.qualityAliases + " 畫質 画质 片源 分辨率 AVKit 网速 網速 network speed autoplay"
        case .video: return "运动插帧 運動插幀 插帧 插幀 补帧 補幀 解析度 超分 MuLUT Anime4K CNN interpolation resolution upscale"
        case .gestures: return "長按 雙擊 double tap long press gesture fast forward"
        case .captions: return "字幕 彈幕 subtitles captions encoding danmaku opacity"
        case .comments: return "dandanplay 彈幕服務"
        case .tools: return account ? "torrent GCID MP4 MOV M4V" : (systemAPIs ? "GCID MP4 MOV M4V" : "GCID")
        case .transfers: return "下载 下載 傳輸 speed limit download offline" +
            (account ? " 灵动岛 動態島 靈動島 索引 Dynamic Island Live Activity" : "")
        case .folderBackup: return "相册 相冊 相簿 照片 备份 album photos backup"
        case .updates: return "追更 follow"
        case .cache: return "索引 清理 缓存 快取 index cache preload"
        case .sync: return account ? "同步 备份 備份 加密 token restore backup encryption" : "同步 备份 備份 restore backup"
        case .files: return "文件提供器 檔案 File Provider"
        case .about: return "版本 开源 開源 version license"
        }
    }
}
