import XCTest

final class PikPakUITests: XCTestCase {
    /// Never depend on the keychain or the currently active account.
    @MainActor private func launch(start: String? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-sample-workspace", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        if let start { app.launchArguments.append("-sample-start=" + start) }
        app.launch()
        if start == nil {
            XCTAssertTrue(app.buttons["file-incoming"].firstMatch.waitForExistence(timeout: 15))
        }
        return app
    }

    // Attach only isolated, deterministic sample UI. These are the SDK's
    // actual pixels, including the materials of the selected Simulator OS.
    @MainActor private func capture(_ title: String, in app: XCUIApplication) {
        guard app.launchArguments.contains("-sample-workspace") else { return }
        let photo = XCTAttachment(screenshot: app.screenshot())
        photo.name = title
        photo.lifetime = .keepAlways
        add(photo)
    }

    @MainActor private func select(_ title: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[title].firstMatch
        if tab.exists { tab.tap(); return }
        // On iPad the tab bar may be exposed outside XCUIElementTypeTabBar.
        let fallback = app.buttons[title].firstMatch
        if fallback.exists { fallback.tap(); return }
        app.staticTexts[title].firstMatch.tap()
    }

    @MainActor private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 6))
        for _ in 0..<3 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable)
        element.tap()
    }

    @MainActor func testDirectoryNavigationAndIndependentTabs() {
        let app = launch()
        let folder = app.buttons["file-movies"].firstMatch
        tap(folder, in: app)
        let movie = app.buttons["file-sea"].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 6))
        select("传输", in: app)
        XCTAssertTrue(app.segmentedControls.buttons["离线库"].firstMatch.waitForExistence(timeout: 4))
        select("云盘", in: app)
        XCTAssertTrue(movie.waitForExistence(timeout: 4))
        app.navigationBars["电影"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(folder.waitForExistence(timeout: 4))
    }

    @MainActor func testIndependentFolderPages() {
        let app = launch()
        let shows = app.buttons["file-shows"].firstMatch
        XCTAssertTrue(shows.waitForExistence(timeout: 5))
        shows.press(forDuration: 1.1)
        tap(app.buttons["在新标签页中打开"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["file-north"].firstMatch.waitForExistence(timeout: 6))
        tap(app.navigationBars["剧集"].buttons["更多"].firstMatch, in: app)
        tap(app.buttons["文件夹标签页"].firstMatch, in: app)
        let root = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                   "drive-tab-", "云盘")).firstMatch
        tap(root, in: app)
        XCTAssertTrue(shows.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["file-north"].firstMatch.exists)
    }

    @MainActor func testRecentPlaybackAndViewModes() {
        let app = launch()
        tap(app.buttons["recent-e2"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["正在播放"].waitForExistence(timeout: 4))
        tap(app.buttons["完成"].firstMatch, in: app)
        tap(app.buttons["drive-layout"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["file-incoming"].firstMatch.waitForExistence(timeout: 4))
    }

    /// Verify native traits independently of the Cloud renderer. On iPad,
    /// SwiftUI can instead expose the selected item through the top toolbar.
    @MainActor func testTabSelectionAndSeasonSurviveRoundTrip() {
        let app = launch()
        capture("01-Drive", in: app)
        let titles = ["云盘", "影视库", "传输", "设置"]
        for title in Array(titles.dropFirst()) + ["云盘", "影视库"] {
            select(title, in: app)
            let selected = app.tabBars.buttons[title].firstMatch
            if selected.exists {
                XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 4))
                for other in titles where other != title {
                    let previous = app.tabBars.buttons[other].firstMatch
                    if previous.exists { XCTAssertFalse(previous.isSelected) }
                }
            }
        }
        let north = app.buttons["poster-north"].firstMatch
        XCTAssertTrue(north.waitForExistence(timeout: 5))
        capture("02-Library", in: app)
        tap(north, in: app)
        let season = app.segmentedControls.buttons["第 2 季"].firstMatch
        XCTAssertTrue(season.waitForExistence(timeout: 5))
        capture("03-Season-1", in: app)
        tap(season, in: app)
        XCTAssertTrue(season.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertFalse(app.segmentedControls.buttons["第 1 季"].firstMatch.isSelected)
        capture("04-Season-2", in: app)
        select("传输", in: app)
        let offline = app.segmentedControls.buttons["离线库"].firstMatch
        tap(offline, in: app)
        XCTAssertTrue(offline.wait(for: \.isSelected, toEqual: true, timeout: 4))
        capture("05-Offline", in: app)
        select("影视库", in: app)
        XCTAssertTrue(season.waitForExistence(timeout: 4))
        XCTAssertTrue(season.isSelected)
        XCTAssertTrue(app.buttons["episode-e4"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["episode-e2"].firstMatch.exists)
        select("传输", in: app)
        XCTAssertTrue(offline.waitForExistence(timeout: 4))
        XCTAssertTrue(offline.isSelected)
    }

    @MainActor func testPrimaryPlayFollowsTheSelectedSeason() {
        let app = launch()
        select("影视库", in: app)
        tap(app.buttons["poster-north"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["继续播放 · S1 E2"].firstMatch.waitForExistence(timeout: 5))
        tap(app.segmentedControls.buttons["第 2 季"].firstMatch, in: app)
        tap(app.buttons["播放 · S2 E1"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["北纬六十度 S02E01 初雪.mp4"].firstMatch.waitForExistence(timeout: 4))
        tap(app.buttons["完成"].firstMatch, in: app)
        tap(app.segmentedControls.buttons["第 1 季"].firstMatch, in: app)
        tap(app.buttons["继续播放 · S1 E2"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["北纬六十度 S01E02 极昼.mp4"].firstMatch.waitForExistence(timeout: 4))
    }

    @MainActor func testOpenSeriesAndPlayAnotherSeason() {
        let app = launch()
        select("影视库", in: app)
        tap(app.buttons["poster-north"].firstMatch, in: app)
        tap(app.segmentedControls.buttons["第 2 季"].firstMatch, in: app)
        let episode = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "初雪")).firstMatch
        tap(episode, in: app)
        XCTAssertTrue(app.navigationBars["正在播放"].waitForExistence(timeout: 4))
        tap(app.buttons["完成"].firstMatch, in: app)
        XCTAssertTrue(episode.waitForExistence(timeout: 4))
    }

    @MainActor func testDownloadDraftAndResourcePreview() {
        let app = launch()
        select("传输", in: app)
        tap(app.segmentedControls.buttons["云下载"].firstMatch, in: app)
        tap(app.buttons["新建云下载"].firstMatch, in: app)
        tap(app.buttons["填入示例链接"].firstMatch, in: app)
        tap(app.buttons["预览资源"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Sunrise.mov"].firstMatch.waitForExistence(timeout: 5))
        tap(app.buttons["创建云下载"].firstMatch, in: app)
        let task = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Sunrise.mov")).firstMatch
        tap(task, in: app)
        let location = app.buttons["查看所在目录"].firstMatch
        XCTAssertTrue(location.waitForExistence(timeout: 15))
        location.tap()
        let file = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Sunrise.mov")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 5))
    }

    @MainActor func testSpaceAndDuplicateReview() {
        let app = launch()
        select("设置", in: app)
        tap(app.buttons["分析云盘空间"].firstMatch, in: app)
        tap(app.segmentedControls.buttons["按大小"].firstMatch, in: app)
        let date = app.descendants(matching: .any)["activity-date"].firstMatch
        for _ in 0..<3 where !date.isHittable { app.swipeUp() }
        XCTAssertTrue(date.wait(for: \.isHittable, toEqual: true, timeout: 6))
        let today = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "当日新增"))
        XCTAssertTrue(today.firstMatch.waitForExistence(timeout: 5))
        let duplicates = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "查找重复文件")).firstMatch
        tap(duplicates, in: app)
        tap(app.buttons["开始检查"].firstMatch, in: app)
        let copy = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "旅行计划（副本）")).firstMatch
        tap(copy, in: app)
        let keeper = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "旅行计划.pdf")).firstMatch
        XCTAssertTrue(keeper.exists)
        XCTAssertFalse(keeper.isEnabled, "Each duplicate group must keep at least one file")
        tap(copy, in: app)
        XCTAssertTrue(keeper.isEnabled)
    }

    @MainActor func testSeasonMatchesAreReviewedAndIsolated() {
        let app = launch()
        select("影视库", in: app)
        tap(app.buttons["poster-north"].firstMatch, in: app)
        tap(app.buttons["按季绑定弹幕"].firstMatch, in: app)
        tap(app.buttons["查找整季弹幕"].firstMatch, in: app)
        let save = app.buttons["绑定到本季"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["解除本季绑定"].firstMatch.exists)
        tap(save, in: app)
        let remove = app.buttons["解除本季绑定"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 4))
        app.navigationBars["按季绑定弹幕"].buttons.element(boundBy: 0).tap()
        tap(app.segmentedControls.buttons["第 2 季"].firstMatch, in: app)
        tap(app.buttons["按季绑定弹幕"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["查找整季弹幕"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(remove.exists)
    }

    @MainActor func testPlayerTimerCanBeCancelledAndQueueOpened() {
        let app = launch()
        tap(app.buttons["recent-e2"].firstMatch, in: app)
        tap(app.buttons["定时暂停"].firstMatch, in: app)
        tap(app.buttons["本项结束时暂停"].firstMatch, in: app)
        tap(app.buttons["本项结束时暂停"].firstMatch, in: app)
        tap(app.buttons["取消定时暂停"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["定时暂停"].firstMatch.waitForExistence(timeout: 4))
        tap(app.buttons["播放队列"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["播放队列"].waitForExistence(timeout: 4))
        let next = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "漫长的夜")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 4))
    }

    @MainActor func testReviewShareWithoutCopyingIt() {
        let app = launch()
        tap(app.navigationBars["云盘"].buttons["添加"].firstMatch, in: app)
        tap(app.buttons["打开分享"].firstMatch, in: app)
        tap(app.buttons["打开示例分享"].firstMatch, in: app)
        let movie = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "泻湖日落.mov")).firstMatch
        tap(movie, in: app)
        XCTAssertTrue(app.navigationBars["文件简介"].waitForExistence(timeout: 4))
        tap(app.buttons["720p"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["正在播放"].waitForExistence(timeout: 4))
        tap(app.navigationBars["正在播放"].buttons["完成"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["转存到云盘"].firstMatch.waitForExistence(timeout: 4))
    }

    @MainActor func testCastCreditsLinkToOtherWorks() {
        let app = launch()
        select("影视库", in: app)
        tap(app.buttons["poster-north"].firstMatch, in: app)
        let narrator = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "沈遥")).firstMatch
        tap(narrator, in: app)
        XCTAssertTrue(app.navigationBars["演职员"].waitForExistence(timeout: 5))
        tap(app.buttons["去往森林"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["去往森林"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testAddingALibraryFolderDoesNotMoveFiles() {
        let app = launch()
        select("影视库", in: app)
        tap(app.buttons["管理目录"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["影视库目录"].waitForExistence(timeout: 5))
        let folder = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "旅行相册")).firstMatch
        tap(folder, in: app)
        tap(app.navigationBars["影视库目录"].buttons["完成"].firstMatch, in: app)
        select("云盘", in: app)
        tap(app.buttons["file-photos"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["file-l1"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["file-l3"].firstMatch.exists)
    }

    @MainActor func testCategoryVisibilityKeepsDriveFilesAndRestoresRecents() {
        let app = launch()
        select("设置", in: app)
        tap(app.buttons["影视库目录"].firstMatch, in: app)
        tap(app.buttons["显示的分类"].firstMatch, in: app)
        let toggle = app.switches["电视剧"].firstMatch
        tap(toggle, in: app)
        XCTAssertTrue(app.buttons["恢复全部分类"].firstMatch.waitForExistence(timeout: 5))
        select("影视库", in: app)
        XCTAssertTrue(app.buttons["shelf"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["poster-north"].firstMatch.exists)
        select("云盘", in: app)
        XCTAssertTrue(app.buttons["file-shows"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["recent-e2"].firstMatch.exists)
        select("设置", in: app)
        tap(app.buttons["恢复全部分类"].firstMatch, in: app)
        select("云盘", in: app)
        XCTAssertTrue(app.buttons["recent-e2"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testTransferAllowances() {
        let app = launch()
        select("设置", in: app)
        tap(app.buttons["首页与浏览"].firstMatch, in: app)
        tap(app.buttons["容量与流量"].firstMatch, in: app)
        tap(app.switches["每日下载流量"].firstMatch, in: app)
        let unmetered = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "不限量")).firstMatch
        XCTAssertTrue(unmetered.waitForExistence(timeout: 4))
        tap(app.switches["显示剩余额度"].firstMatch, in: app)
        let remaining = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "剩余额度 ")).firstMatch
        XCTAssertTrue(remaining.waitForExistence(timeout: 4))
    }

    @MainActor func testLibraryLayoutAndVersionMenuAreIndependentOfPlayback() {
        let app = launch()
        select("影视库", in: app)
        tap(app.buttons["library-layout"].firstMatch, in: app)
        tap(app.buttons["title-north"].firstMatch, in: app)
        XCTAssertTrue(app.segmentedControls.buttons["第 1 季"].firstMatch.waitForExistence(timeout: 5))
        tap(app.buttons["选择片源"].firstMatch, in: app)
        let fourK = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "2160p")).firstMatch
        tap(fourK, in: app)
        XCTAssertFalse(app.navigationBars["正在播放"].exists)
        let episode = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "极昼")).firstMatch
        tap(episode, in: app)
        XCTAssertTrue(app.navigationBars["正在播放"].waitForExistence(timeout: 5))
        let selected = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "4K.mp4")).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
    }

    @MainActor func testRealAVKitSessionAndExtendedControlsWithoutLogin() {
        let app = launch()
        select("设置", in: app)
        tap(app.buttons["播放器"].firstMatch, in: app)
        tap(app.buttons["trial-lake"].firstMatch, in: app)
        let menu = app.buttons["avkit-options"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        tap(app.buttons["播放信息"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Lake.mp4"].firstMatch.waitForExistence(timeout: 5))
        let size = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "1280", "1280")
        XCTAssertTrue(app.descendants(matching: .any).matching(size).firstMatch.waitForExistence(timeout: 8))
        tap(app.navigationBars["播放信息"].buttons["关闭"].firstMatch, in: app)
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        capture("06 · 系统视频控制", in: app)
        menu.tap()
        let change = app.buttons["switch-playback-interface"].firstMatch
        tap(change, in: app)
        let advanced = app.buttons["extended-options"].firstMatch
        XCTAssertTrue(advanced.waitForExistence(timeout: 3))
        XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 2))
        capture("07 · 扩展控制", in: app)
        advanced.tap()
        tap(change, in: app)
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        tap(app.buttons["完成"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["trial-lake"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testDeviceToolsComputeAndCompareFileIdentity() {
        let app = launch()
        select("设置", in: app)
        tap(app.buttons["本机工具"].firstMatch, in: app)
        tap(app.buttons["计算本地文件 GCID"].firstMatch, in: app)
        tap(app.buttons["使用内置片段 Lake.mp4"].firstMatch, in: app)
        let identity = "D673F89CCBD4EAE033BD585A698087067D3F9EDA"
        XCTAssertTrue(app.staticTexts[identity].firstMatch.waitForExistence(timeout: 10))
        let input = app.textFields.firstMatch
        tap(input, in: app)
        input.typeText(identity)
        XCTAssertTrue(app.staticTexts["内容标识一致"].firstMatch.waitForExistence(timeout: 4))
    }

    @MainActor func testClipKeepsTheSelectedSeasonWithoutUpdatingHistory() {
        let app = launch()
        select("影视库", in: app)
        tap(app.buttons["poster-north"].firstMatch, in: app)
        tap(app.segmentedControls.buttons["第 2 季"].firstMatch, in: app)
        let clip = app.buttons["预览 12 秒"].firstMatch
        tap(clip, in: app)
        XCTAssertTrue(app.navigationBars["片段预览"].waitForExistence(timeout: 5))
        let filename = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "S02E01")).firstMatch
        XCTAssertTrue(filename.waitForExistence(timeout: 5))
        tap(app.navigationBars["片段预览"].buttons["关闭"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["播放 · S2 E1"].firstMatch.waitForExistence(timeout: 5))
        tap(clip, in: app)
        tap(app.buttons["播放正片"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["正在播放"].waitForExistence(timeout: 5))
        XCTAssertTrue(filename.waitForExistence(timeout: 5))
    }

    @MainActor func testGenreFiltersCanBeCombinedWithCastAndReset() {
        let app = launch()
        select("影视库", in: app)
        tap(app.buttons["shelf"].firstMatch, in: app)
        tap(app.buttons["演员与类型"].firstMatch, in: app)
        tap(app.buttons["library-tag-旅行"].firstMatch, in: app)
        tap(app.buttons["library-tag-自然"].firstMatch, in: app)
        let every = app.switches["同时包含所有类型"].firstMatch
        XCTAssertTrue(every.waitForExistence(timeout: 4))
        every.tap()
        every.tap()
        tap(app.buttons["演员"].firstMatch, in: app)
        tap(app.buttons["library-actor-沈遥"].firstMatch, in: app)
        tap(app.buttons["应用"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["poster-north"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["poster-pine"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["poster-sea"].exists)
        tap(app.buttons["清除筛选"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["poster-sea"].firstMatch.waitForExistence(timeout: 4))
    }

    @MainActor func testManualGroupingAndRandomPreviewAreIndependent() {
        let app = launch()
        select("影视库", in: app)
        let options = app.buttons["library-sort"].firstMatch
        tap(options, in: app)
        tap(app.buttons["分组"].firstMatch, in: app)
        tap(app.buttons["上映年份"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["按分组跳转"].firstMatch.waitForExistence(timeout: 5))
        tap(options, in: app)
        tap(app.buttons["随机预览"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["片段预览"].waitForExistence(timeout: 5))
        tap(app.navigationBars["片段预览"].buttons["关闭"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["按分组跳转"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testSeasonGuideShowsWhichEpisodesHaveFiles() {
        let app = launch()
        select("影视库", in: app)
        tap(app.buttons["poster-north"].firstMatch, in: app)
        tap(app.segmentedControls.buttons["第 2 季"].firstMatch, in: app)
        tap(app.buttons["season-guide"].firstMatch, in: app)
        let noFile = app.buttons["guide-episode-2"].firstMatch
        tap(noFile, in: app)
        XCTAssertTrue(app.staticTexts["暂无片源"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["play-guide-episode"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        tap(app.switches["仅显示可播放分集"].firstMatch, in: app)
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: noFile)
        wait(for: [removed], timeout: 4)
        tap(app.buttons["guide-episode-1"].firstMatch, in: app)
        tap(app.buttons["play-guide-episode"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["正在播放"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "S02E01")).firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testVideoOutputAndSettingsTab() {
        let app = launch()
        select("设置", in: app)
        let player = app.buttons["播放器"].firstMatch
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        capture("08-Settings", in: app)
        tap(player, in: app)
        let custom = app.buttons["custom-video-height"].firstMatch
        // Form may not instantiate an offscreen settings row beforehand.
        for _ in 0..<4 where !custom.isHittable { app.swipeUp() }
        tap(custom, in: app)
        let sheet = app.alerts["自定义输出分辨率"].firstMatch
        let field = sheet.textFields.firstMatch
        tap(field, in: app)
        field.typeText("1536")
        tap(sheet.buttons["应用"].firstMatch, in: app)
        let displayed = app.descendants(matching: .any).matching(
            NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "1536p", "1536p")).firstMatch
        XCTAssertTrue(displayed.waitForExistence(timeout: 5))
        capture("09-Video-Settings", in: app)
    }

    @MainActor func testEditDescriptionThenReturnToTheSameSeason() {
        let app = launch()
        select("影视库", in: app)
        tap(app.buttons["poster-north"].firstMatch, in: app)
        tap(app.segmentedControls.buttons["第 2 季"].firstMatch, in: app)
        let edit = app.buttons["edit-personal-description"].firstMatch
        tap(edit, in: app)
        let title = app.textFields["personal-title"].firstMatch
        tap(title, in: app)
        title.typeText("2026")
        capture("10-Personal-Editor", in: app)
        tap(app.buttons["保存"].firstMatch, in: app)
        let updated = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "北纬", "2026")).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls.buttons["第 2 季"].firstMatch.isSelected)
        tap(edit, in: app)
        let restore = app.buttons["恢复原有资料"].firstMatch
        for _ in 0..<3 where !restore.isHittable { app.swipeUp() }
        tap(restore, in: app)
        tap(app.alerts.buttons["恢复"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["北纬六十度"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls.buttons["第 2 季"].firstMatch.isSelected)
    }

    @MainActor func testTransferDetailsOpenTheCompletedDownload() {
        let app = launch()
        select("传输", in: app)
        tap(app.buttons["transfer-details-pine"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["传输详情"].firstMatch.waitForExistence(timeout: 4))
        let play = app.buttons["transfer-primary-action"].firstMatch
        for _ in 0..<3 where !play.isHittable { app.swipeUp() }
        XCTAssertTrue(play.isHittable)
        capture("11-Transfer-Details", in: app)
        tap(play, in: app)
        XCTAssertTrue(app.navigationBars["正在播放"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["去往森林 (2023).mp4"].firstMatch.waitForExistence(timeout: 5))
        tap(app.buttons["完成"].firstMatch, in: app)
        XCTAssertTrue(app.segmentedControls.buttons["本机"].firstMatch.isSelected)
    }

    @MainActor func testSettingsSearchGoesDirectlyToVideoControls() {
        let app = launch()
        select("设置", in: app)
        let field = app.searchFields.firstMatch
        if !field.isHittable { app.swipeDown() }
        if !field.isHittable {
            let action = app.buttons["搜索"].firstMatch
            if action.exists { action.tap() }
        }
        tap(field, in: app)
        field.typeText("MuLUT")
        let result = app.descendants(matching: .any)["setting-video"].firstMatch
        tap(result, in: app)
        let interpolation = app.descendants(matching: .any)["settings-interpolation"].firstMatch
        XCTAssertTrue(interpolation.waitForExistence(timeout: 6))
        XCTAssertFalse(app.switches["自动连播"].firstMatch.exists)
        for _ in 0..<2 where !interpolation.isHittable { app.swipeUp() }
        XCTAssertTrue(interpolation.isHittable)
        capture("12-Video-Search", in: app)
    }

    @MainActor func testDebugSampleStartsInSeasonTwoWithTheRegularTabBar() {
        let app = launch(start: "secondSeason")
        let picker = app.segmentedControls
        let second = picker.buttons["第 2 季"].firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 15))
        XCTAssertTrue(second.isSelected)
        let selected = app.tabBars.buttons["影视库"].firstMatch
        if selected.exists { XCTAssertTrue(selected.isSelected) }
        tap(picker.buttons["第 1 季"].firstMatch, in: app)
        XCTAssertTrue(picker.buttons["第 1 季"].firstMatch.isSelected)
        select("传输", in: app)
        tap(picker.buttons["离线库"].firstMatch, in: app)
        select("影视库", in: app)
        XCTAssertTrue(picker.buttons["第 1 季"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(picker.buttons["第 1 季"].firstMatch.isSelected)
    }

    @MainActor func testContinueWatchingKeepsLibraryAndDriveHistorySeparate() {
        let app = launch()
        select("影视库", in: app)
        tap(app.buttons["all-continuing"].firstMatch, in: app)
        let resume = app.buttons["resume-e2"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertTrue(resume.label.contains("S1 E2"))
        XCTAssertFalse(app.buttons["resume-e2hd"].firstMatch.exists)
        capture("13-Continue-Watching", in: app)
        tap(resume, in: app)
        XCTAssertTrue(app.staticTexts["北纬六十度 S01E02 极昼.mp4"].firstMatch.waitForExistence(timeout: 6))
        tap(app.buttons["完成"].firstMatch, in: app)
        tap(app.buttons["continue-more-e2"].firstMatch, in: app)
        tap(app.buttons["标记为已看完"].firstMatch, in: app)
        XCTAssertTrue(resume.waitForNonExistence(timeout: 5))
        select("云盘", in: app)
        let recent = app.buttons["recent-e2"].firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        XCTAssertTrue(recent.label.contains("已看完"))
    }

    @MainActor func testSeasonTwoCanStartInLandscapeWithoutScrolling() {
        let device = XCUIDevice.shared
        let initial = device.orientation
        defer {
            switch initial {
            case .landscapeLeft, .landscapeRight, .portrait: device.orientation = initial
            default: device.orientation = .portrait
            }
        }
        device.orientation = .portrait
        let app = launch(start: "secondSeason")
        let play = app.buttons["播放 · S2 E1"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 15))
        device.orientation = .landscapeLeft
        // XCUIAutomation waits for the application to settle when resolving
        // an element after rotating the simulator.
        XCTAssertTrue(play.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        let bottom = app.tabBars.firstMatch
        if bottom.exists && bottom.frame.minY > app.frame.midY {
            XCTAssertFalse(bottom.frame.intersects(play.frame))
        }
        capture("14-Landscape-Season-2", in: app)
        play.tap()
        XCTAssertTrue(app.staticTexts["北纬六十度 S02E01 初雪.mp4"].firstMatch.waitForExistence(timeout: 5))
        tap(app.buttons["完成"].firstMatch, in: app)
        device.orientation = .portrait
        let second = app.segmentedControls.buttons["第 2 季"].firstMatch
        XCTAssertTrue(second.wait(for: \.isSelected, toEqual: true, timeout: 6))
    }
}
