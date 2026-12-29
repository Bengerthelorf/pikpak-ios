import Foundation
import Testing
@testable import PikPakKit

struct QuotaTests {
    @Test func bandwidthDistinguishesUsageFromRemainingAndUnlimitedDailyAllowance() throws {
        let profile = AccountInfo.parse(user: ["name":"Test"], membership: nil, storage: ["usage":"57", "limit":"100"],
                                        amounts: ["base": [
                                            "upload": ["assets":22, "total_assets":0],
                                            "download": ["assets":"13","total_assets":50],
                                            "offline": ["assets":"300","total_assets":5000],
                                            "download_daily": ["assets":47,"total_assets":0],
                                            "expire_time":"2031-02-03"
                                        ]])
        #expect(profile.name == "Test")
        #expect(profile.quota(.download)?.used == 13)
        #expect(profile.quota(.download)?.remaining == 37)
        #expect(profile.quota(.storage)?.remaining == 43)
        #expect(profile.quota(.upload)?.unlimited == false)
        #expect(profile.quota(.upload)?.remaining == 0)
        #expect(profile.quota(.offline)?.fraction == 0.06)
        #expect(profile.quota(.daily)?.unlimited == true)
        #expect(profile.quota(.daily)?.remaining == nil)
        #expect(profile.quota(.daily)?.fraction == nil)
        #expect(profile.transferExpiry == "2031-02-03")
    }

    @Test func missingAndInvalidAmountsAreNeverAssumedToBeUnused() {
        let profile = AccountInfo.parse(user: nil, membership: nil, storage: ["is_unlimited": true, "usage":100],
                                        amounts: ["base":[
                                            "upload":["total_assets":"900", "assets":"-5"],
                                            "download":["total_assets":"50","assets":"51"],
                                            "offline":["assets":13]
                                        ]])
        #expect(profile.quota(.storage)?.unlimited == true)
        #expect(profile.quota(.storage)?.remaining == nil)
        #expect(profile.quota(.upload)?.used == nil)
        #expect(profile.quota(.upload)?.remaining == nil)
        #expect(profile.quota(.download)?.remaining == 0)
        #expect(profile.quota(.download)?.fraction == 1)
        #expect(profile.quota(.offline)?.remaining == nil)
        #expect(profile.quota(.daily) == nil)
    }

    @Test func displaySettingsSurviveMigrationAndDoNotStoreBalances() throws {
        var settings = BrowsePreferences()
        settings.show(.storage, visible: false)
        settings.show(.download, visible: true)
        settings.show(.upload, visible: true)
        settings.show(.download, visible: true)
        #expect(settings.quotas == [.upload, .download])
        let original = SyncContent(state: AccountState(), keys: ServiceKeys())
        #expect(original.state.settings.browsing.quotas == [.storage])
        let android = DroidData(groups: [
            "settings/appearance":[
                "drawer_quotas":["value":["Offline","DownloadDaily","Upload","Upload"]],
                "drawer_quota_density":["value":"Detailed"]
            ],
            "settings/cache":["folder_stats":["value":false]]
        ])
        let plan = try android.plan(for: original, chosen: [.settings], index: nil, known: [])
        let restored = try plan.applying(to: original)
        let actual = restored.state.settings.browsing
        #expect(actual.quotas == [.upload, .offline, .daily])
        #expect(actual.detailed && !actual.folderStats)
        let doc = try restored.export(.settings)
        #expect(doc.records["browseOptions"]?["bands"] == .null)
        var fresh = original
        try fresh.replace(.settings, with: doc)
        #expect(fresh.state.settings.browsing == actual)
        let old = try JSON.wrap(AppPreferences())
        #expect(old["browseOptions"] == .null)
        #expect(try old.unpack(AppPreferences.self).browsing == BrowsePreferences())
    }
}
