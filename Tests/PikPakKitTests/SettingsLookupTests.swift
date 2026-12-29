import Foundation
import Testing
@testable import PikPakKit

struct SettingsLookupTests {
    private let preview = SettingsLookup(account: false, systemAPIs: false)
    private let device = SettingsLookup(account: false, systemAPIs: true)
    private let signedIn = SettingsLookup(account: true, systemAPIs: true)

    @Test func doesNotAdvertiseUnavailableAccountControls() {
        let accountQueries = ["文件夹备份", "相簿", "实时活动", "同步密码", "应用锁", "缓存", "File Provider", "ZIP", "TMDB", "通知我有新文件"]
        for term in accountQueries {
            #expect(preview.matches(term).isEmpty, "\(term)")
            #expect(device.matches(term).isEmpty, "\(term)")
            #expect(!signedIn.matches(term).isEmpty, "\(term)")
        }
        for term in ["播放测试片段", "本机视频", "第一字幕延迟", "应用语言", "屏蔽词"] {
            #expect(preview.matches(term).isEmpty)
            #expect(!device.matches(term).isEmpty)
        }
        #expect(signedIn.matches("播放测试片段").isEmpty)
    }

    @Test func sourceQualityIsNotTheAnime4KFilter() {
        for term in ["4K", "4k", "原畫", "720p", "source quality"] {
            let result = preview.matches(term)
            #expect(result.map(\.id) == [.player])
            #expect(result.first?.title == "默认画质")
            #expect(result.first?.context == "播放器")
        }
        #expect(preview.matches("Anime4K").map(\.id) == [.video])
        #expect(preview.matches("  播放器  补帧\n") == [.init(id: .video, title: "运动补帧", context: "播放器")])
        #expect(preview.matches("播放器").map(\.id) == [.player])
    }

    @Test func reachesTheSpecificFormFromAlternateNames() {
        for term in ["補幀", "插幀", "运动插帧", "MuLUT", "upscale", "CNN"] {
            #expect(preview.matches(term).map(\.id) == [.video])
        }
        #expect(preview.matches("长按").map(\.id) == [.gestures])
        #expect(preview.matches("double tap").map(\.id) == [.gestures])
        #expect(preview.matches("每日下载流量").map(\.id) == [.quotas])
        #expect(preview.matches("热力图").map(\.id) == [.space])
        #expect(preview.matches("GCID").map(\.id) == [.tools])
        #expect(preview.matches("首选语言").map(\.id) == [.captions])
        #expect(preview.matches("下载限速").map(\.id) == [.transfers])
        #expect(signedIn.matches("重试登录").map(\.id) == [.account])
        #expect(signedIn.matches("记住密码").map(\.id) == [.account])
        #expect(signedIn.matches("Dynamic Island").map(\.id) == [.transfers])
        #expect(signedIn.matches("灵动岛").map(\.id) == [.transfers])
        #expect(preview.matches("灵动岛").isEmpty)
        #expect(signedIn.matches("预载 海报").map(\.id) == [.cache])
        #expect(preview.matches("\n\t ").isEmpty)
        #expect(preview.matches("网速 主题").isEmpty)
    }

    @Test func excludesRestrictedCategoriesAndUnrelatedServiceNames() {
        var lookup = signedIn
        #expect(lookup.matches(Shelf.restricted.title).isEmpty)
        lookup.restricted = true
        #expect(lookup.matches(Shelf.restricted.title).map(\.id) == [.display])
        #expect(lookup.matches("电影").map(\.id).contains(.display))
        lookup.sourceNames = ["my-source", "media.example.org"]
        #expect(lookup.matches("MY-SOURCE").map(\.id) == [.providers])
        #expect(lookup.matches("media.example").map(\.id) == [.providers])
        lookup.account = false
        #expect(lookup.matches("media.example").isEmpty)
    }
}
