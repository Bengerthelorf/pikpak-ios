import Testing
@testable import PikPakKit

struct PlaybackPolicyTests {
    @Test func timerDurationsDoNotTreatTheEndOfTheItemAsZeroSeconds() {
        #expect(SleepMode.allCases.compactMap(\.delay) == [900, 1800, 3600])
        #expect(SleepMode.endOfItem.delay == nil)
    }

    @Test func lockAlwaysPreventsBackgroundPlayback() {
        for enabled in [false, true] {
            for picture in [false, true] {
                for external in [false, true] {
                    #expect(!BackgroundAudio.allowed(enabled: enabled, requiresUnlock: true, picture: picture, external: external))
                    #expect(BackgroundAudio.allowed(enabled: enabled, requiresUnlock: false, picture: picture, external: external)
                            == (enabled || picture || external))
                }
            }
        }
    }

    @Test func aRestoreNeverEnablesBackgroundAudioOrStreamStorage() throws {
        var enabled = SyncContent(state: AccountState(), keys: ServiceKeys())
        var clean = enabled
        enabled.state.settings.backgroundAudio = true
        enabled.state.streamMegabytes = 128
        #expect(!clean.state.settings.backgroundAudio)
        let exported = try enabled.export(.settings)
        #expect(exported.records["localBackgroundAudio"] == nil)
        try clean.replace(.settings, with: exported)
        #expect(!clean.state.settings.backgroundAudio)
        #expect(clean.state.streamMegabytes == 0)
        try enabled.replace(.settings, with: clean.export(.settings))
        #expect(enabled.state.settings.backgroundAudio)
        #expect(enabled.state.streamMegabytes == 128)
    }
}
