import Foundation
import Testing
@testable import PikPakKit

struct FileFingerprintTests {
    @Test func portableGCIDMatchesTheActualMovieAndPreview() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("PikPak")
        let result = try FileFingerprint.inspect(app.appendingPathComponent("Resources/Lake.mp4"))
        #expect(result.count == 2_403_590)
        #expect(result.gcid == "D673F89CCBD4EAE033BD585A698087067D3F9EDA")
        let source = try String(contentsOf: app.appendingPathComponent("Kit/FileFingerprint.swift"), encoding: .utf8)
        #expect(source.contains(result.gcid))
        #expect(FileFingerprint.normalized("\n" + result.gcid.lowercased() + "  ") == result.gcid)
    }

    @Test func rejectsInvalidInputAndChangesDuringHashing() throws {
        #expect(FileFingerprint.normalized(String(repeating: "z", count: 40)) == nil)
        #expect(FileFingerprint.normalized(String(repeating: "Ｆ", count: 40)) == nil)
        #expect(FileFingerprint.normalized("12") == nil)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(repeating: 1, count: 544_000).write(to: file)
        #expect(throws: PikError.self) {
            try FileFingerprint.inspect(file) { _, n, total in
                if n == total { try? Data([1,2]).write(to: file, options: .atomic) }
            }
        }
        #expect(throws: PikError.self) { try FileFingerprint.inspect(file.deletingLastPathComponent()) }
        #expect(throws: PikError.self) { try FileFingerprint.inspect(URL(string: "https://example.com/demo")!) }
    }

    @Test func cancellingDoesNotYieldPartialFingerprint() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(repeating: 2, count: 544_000).write(to: file)
        let task = Task {
            try FileFingerprint.inspect(file) { _, n, _ in
                if n > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await task.value
            Issue.record("Cancelled check unexpectedly returned a hash")
        } catch is CancellationError {}
    }
}
