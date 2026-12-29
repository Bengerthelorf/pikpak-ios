import Foundation
import Testing
@testable import PikPakKit

struct PlaybackTransitionTests {
    @Test func countdownUsesTimeLeftAtCurrentSpeedAndRespectsOneOffCancellation() {
        var policy = PlaybackTransition()
        #expect(policy.countdown(position: 91, duration: 100, rate: 1) == nil)
        #expect(policy.countdown(position: 91, duration: 100, rate: 2) == 5)
        #expect(policy.countdown(position: 99.9, duration: 100, rate: 0.5) == 1)
        #expect(policy.countdown(position: 100, duration: 100, rate: 1) == nil)
        #expect(policy.countdown(position: .nan, duration: 100, rate: 1) == nil)
        #expect(policy.countdown(position: 0, duration: .infinity, rate: 1) == nil)
        #expect(policy.countdown(position: 10, duration: 11, rate: 0) == nil)
        #expect(policy.prepare(position: 70, duration: 100, rate: 2))
        #expect(!policy.prepare(position: 69, duration: 100, rate: 2))
        #expect(!policy.canAdvance(autoplay: true, repeating: true, timer: .hour))
        #expect(!policy.canAdvance(autoplay: true, repeating: false, timer: .endOfItem))
        #expect(!policy.canAdvance(autoplay: false, repeating: false, timer: nil))
        #expect(policy.canAdvance(autoplay: true, repeating: false, timer: .quarter))
        policy.cancelled = true
        #expect(!policy.canAdvance(autoplay: true, repeating: false, timer: nil))
        #expect(policy.countdown(position: 99.8, duration: 100, rate: 1) == nil)
        #expect(!policy.prepare(position: 99, duration: 100, rate: 1))
        #expect(PlaybackTransition().canAdvance(autoplay: true, repeating: false, timer: nil))
    }

    @Test func undoRestoresPositionAndDisablesAutomaticSkipsOnlyForThisEpisode() throws {
        var decision = SkipDecision()
        let rule = SkipRule(opening: RepeatRange(start: 5, end: 40), ending: RepeatRange(start: 260, end: 300))
        #expect(decision.jump(at: 5.1, duration: 300, rule: rule) == 40)
        let jump = try #require(decision.notice)
        #expect(jump.intro)
        #expect(decision.undo(jump.id) == 5.1)
        #expect(decision.undo(jump.id) == nil && decision.cancelled)
        #expect(decision.jump(at: 262, duration: 300, rule: rule) == nil)
        var another = SkipDecision()
        #expect(another.jump(at: 262, duration: 300, rule: rule) == 299)
        let outro = try #require(another.notice)
        #expect(!outro.intro && outro.id != jump.id)
        #expect(another.undo(jump.id) == nil)
        another.seek(from: 299, to: 90, rule: rule)
        #expect(another.undo(outro.id) == nil)
    }

    @Test func implicitQueueUsesSeriesChoicesBeforeSiblingFilesAndDoesNotWrap() {
        let one = CloudItem(id: "one", name: "a.mp4")
        let two = CloudItem(id: "two", name: "b.mp4")
        let alt = CloudItem(id: "hd", name: "c.mp4")
        let other = CloudItem(id: "bonus", name: "e.mp4")
        let work = Work(id: "series", title: "Series", category: .series, parts: [
            MediaPart(file: one, season: 1, episode: 1), MediaPart(file: two, season: 1, episode: 2),
            MediaPart(file: alt, season: 1, episode: 2)
        ], root: "")
        let choices = ["series:1.2":"hd"]
        #expect(PlaybackSequence.next(after: one, queue: [one, other], work: work, choices: choices, siblings: []) == other)
        #expect(PlaybackSequence.next(after: one, queue: [], work: work, choices: choices, siblings: []) == alt)
        #expect(PlaybackSequence.next(after: two, queue: [], work: work, choices: choices, siblings: [two, other]) == nil)
        #expect(PlaybackSequence.next(after: one, queue: [], work: nil, choices: [:], siblings: [other, two, one]) == two)
        #expect(PlaybackSequence.next(after: one, queue: [], work: nil, choices: [:], siblings: [one]) == nil)
    }
}
