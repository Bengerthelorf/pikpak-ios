#if os(iOS)
import SwiftUI
import Photos
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Only a completed, app-owned file is eligible. Never feed a streaming
/// URL or an authorization header to an export or a share sheet.
private enum ClipWriter {
    static func export(_ input: URL, target: URL, start: Double, end: Double?) async throws {
        guard input.isFileURL, start.isFinite, start >= 0 else { throw PikError.invalidInput }
        let source = AVURLAsset(url: input)
        let duration = try await source.load(.duration).seconds
        guard duration.isFinite && duration > start else { throw PikError.unavailable }
        let time = CMTime(seconds: start, preferredTimescale: 60_000)
        if let end {
            guard end.isFinite, end <= duration + 0.05, end > start, end - start <= 60 else { throw PikError.invalidInput }
            let track = try await source.loadTracks(withMediaType: .video).first
            guard track != nil, let session = AVAssetExportSession(asset: source, presetName: AVAssetExportPresetHighestQuality),
                  session.supportedFileTypes.contains(.mp4) else { throw PikError.unavailable }
            session.timeRange = CMTimeRange(start: time, end: CMTime(seconds: min(duration, end), preferredTimescale: 60_000))
            try Task.checkCancellation()
            try await session.export(to: target, as: .mp4)
        } else {
            let reader = AVAssetImageGenerator(asset: source)
            reader.appliesPreferredTrackTransform = true
            reader.requestedTimeToleranceBefore = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
            reader.requestedTimeToleranceAfter = reader.requestedTimeToleranceBefore
            let frame = try await reader.image(at: time).image
            try Task.checkCancellation()
            guard let writer = CGImageDestinationCreateWithURL(target as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw PikError.unavailable }
            CGImageDestinationAddImage(writer, frame, nil)
            if !CGImageDestinationFinalize(writer) { throw PikError.unavailable }
        }
    }
}

struct LocalVideoExport: View {
    @ObservedObject var player: PlayerSession
    @State private var mode = 0
    @State private var start = 0.0
    @State private var end = 5.0
    @State private var initialized = false
    @State private var work: Task<Void, Never>?
    @State private var result: URL?
    @State private var copyToFiles = false
    @State private var saved = false
    @State private var error: String?
    @State private var temporary: URL?
    @State private var restorePlayback = false

    private var valid: Bool {
        guard player.local, player.duration > 0, start >= 0, start < player.duration else { return false }
        return mode == 0 || (end <= player.duration && end - start >= 0.25 && end - start <= 60)
    }
    var body: some View {
        Form {
            Section {
                Picker("导出", selection: $mode) {
                    Text("截图").tag(0)
                    Text("视频片段").tag(1)
                }.pickerStyle(.segmented)
            }
            if mode == 1 {
                TimeFields(start: $start, end: $end, duration: player.duration, current: player.position)
                Text("可以导出最长 60 秒的片段。").font(.footnote).foregroundStyle(.secondary)
            } else {
                Section("截图时间") {
                    LabeledContent("时间点", value: Display.duration(start))
                    Slider(value: $start, in: 0...max(0.01, player.duration - 0.03))
                }
            }
            Section {
                if let work {
                    ProgressView()
                    Button("取消", role: .cancel) { work.cancel() }
                } else if let result {
                    Button("存储到文件") { copyToFiles = true }
                    Button(saved ? L("已保存") : L("存入照片")) { addPhoto(result) }.disabled(saved)
                    SwiftUI.ShareLink(item: result)
                } else {
                    Button("生成文件") { generate() }.disabled(!valid)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("导出截图或片段")
        .onAppear {
            guard !initialized else { return }
            initialized = true
            restorePlayback = player.playing
            player.pause()
            start = min(player.position, max(0, player.duration - 0.03))
            end = min(start + 5, player.duration)
        }
        .onChange(of: start) { reset() }
        .onChange(of: end) { reset() }
        .onChange(of: mode) {
            reset()
            if mode == 1 && (end - start < 0.25 || end - start > 60) { end = min(start + 5, player.duration) }
        }
        .onDisappear {
            work?.cancel()
            if let temporary { try? FileManager.default.removeItem(at: temporary) }
            if restorePlayback { player.resume() }
        }
        .sheet(isPresented: $copyToFiles) {
            if let result { FolderExport(directory: result) { _ in copyToFiles = false } }
        }
    }

    private func reset() {
        work?.cancel()
        if let result { try? FileManager.default.removeItem(at: result) }
        result = nil
        error = nil
        saved = false
    }

    private func generate() {
        guard work == nil, valid, let source = player.source?.url, source.isFileURL else { return }
        error = nil
        let folder = temporary ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let name = "PikPak-\(Int(start * 1000))-" + UUID().uuidString.prefix(6)
        let target = folder.appendingPathComponent(String(name)).appendingPathExtension(mode == 0 ? "png" : "mp4")
        temporary = folder
        let a = start
        let b = mode == 0 ? nil : end
        work = Task {
            defer { work = nil }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.protectionKey: FileProtectionType.complete])
                try await ClipWriter.export(source, target: target, start: a, end: b)
                try Task.checkCancellation()
                guard player.source?.url == source else { throw PikError.stale }
                result = target
            } catch {
                try? FileManager.default.removeItem(at: target)
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func addPhoto(_ target: URL) {
        guard work == nil else { return }
        let type: PHAssetResourceType = mode == 0 ? .photo : .video
        work = Task {
            defer { work = nil }
            do {
                let authorization = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard authorization == .authorized || authorization == .limited else { throw PikError.denied }
                try Task.checkCancellation()
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: type, fileURL: target, options: nil)
                }
                saved = true
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
#endif
