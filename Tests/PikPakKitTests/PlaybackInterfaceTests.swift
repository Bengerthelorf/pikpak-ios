import Foundation
import Testing
@testable import PikPakKit

struct PlaybackInterfaceTests {
    @Test func usesAVKitUnlessVideoProcessingOrExplicitOverrideRequiresCustomControls() {
        var settings = AppPreferences()
        #expect(settings.usesSystemPlayer(for: .video))
        #expect(!settings.usesSystemPlayer(for: .audio))
        #expect(!settings.usesSystemPlayer(for: nil))
        #expect(!settings.usesSystemPlayer(for: .video, override: .extended))
        #expect(settings.playbackInterface == .automatic)
        settings.outputHeight = -1
        #expect(!settings.usesSystemPlayer(for: .video))
        settings.outputHeight = 0
        settings.interpolation = 2
        #expect(!settings.usesSystemPlayer(for: .video))
        settings.interpolation = 1
        settings.sharpening = 0.3
        #expect(!settings.usesSystemPlayer(for: .video))
        settings.sharpening = 0
        settings.filter = .natural
        #expect(!settings.usesSystemPlayer(for: .video))
        #expect(settings.usesSystemPlayer(for: .video, override: .system))
        #expect(settings.filter == .natural)
        settings.playbackInterface = .system
        #expect(settings.usesSystemPlayer(for: .video))
        #expect(!settings.usesSystemPlayer(for: .audio))
        settings.filter = .off
        settings.playbackInterface = .extended
        #expect(!settings.usesSystemPlayer(for: .video))
    }

    @Test func localTrialRejectsPlaylistsAndUsesTheMovieExtension() {
        for name in ["电影.mp4", "Short.MOV", "01.m4v"] {
            #expect(LocalVideoPolicy.allows(name: name))
        }
        for name in ["0.m3u8", "movie.mp4.url", "movie.mp4.zip", "mov", "untitled", "readme.txt"] {
            #expect(!LocalVideoPolicy.allows(name: name))
        }
    }

    @Test func olderPreferencesAndAutomaticUseTheSameWireFormat() throws {
        var settings = AppPreferences()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let old = try encoder.encode(settings)
        #expect(!String(decoding: old, as: UTF8.self).contains("preferredInterface"))
        #expect(try JSONDecoder().decode(AppPreferences.self, from: old).playbackInterface == .automatic)
        for style in PlaybackInterface.allCases {
            settings.playbackInterface = style
            let encoded = try encoder.encode(settings)
            let copy = try JSONDecoder().decode(AppPreferences.self, from: encoded)
            #expect(copy.playbackInterface == style)
        }
        settings.playbackInterface = .automatic
        #expect(try encoder.encode(settings) == old)
    }

    @Test func AVKitAndPiPTransportChangesDoNotResumeInterruptedOrSeekingMedia() {
        let live = TransportIntent(wantsPlayback: true, wasRunning: true, ended: false, seeking: false, interrupted: false)
        #expect(live.change(playing: false, waiting: true, atEnd: false) == nil)
        #expect(live.change(playing: false, waiting: false, atEnd: true) == nil)
        #expect(live.change(playing: false, waiting: false, atEnd: false) == .pause)
        let stopped = TransportIntent(wantsPlayback: false, wasRunning: false, ended: true, seeking: false, interrupted: false)
        #expect(stopped.change(playing: true, waiting: false, atEnd: false) == .resume)
        #expect(stopped.change(playing: false, waiting: true, atEnd: false) == .resume)
        #expect(stopped.change(playing: false, waiting: false, atEnd: false) == nil)
        for seeking in [true, false] {
            let ignore = TransportIntent(wantsPlayback: false, wasRunning: false, ended: false,
                                         seeking: seeking, interrupted: !seeking)
            #expect(ignore.change(playing: true, waiting: false, atEnd: false) == nil)
        }
    }
}
