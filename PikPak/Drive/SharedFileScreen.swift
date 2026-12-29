import SwiftUI
import Foundation
#if os(iOS)
import AVKit
#endif

struct SharedFileScreen: View {
    @ObservedObject var model: Workspace
    let share: OpenShare
    let file: CloudItem
    var onSaved: (() -> Void)?
    @State private var info: FileDetails?
    @State private var loading = false
    @State private var failed = false
    @State private var revision = 0
    @State private var picking = false
    @State private var saving = false
    @State private var destinationName: String?
    @State private var error: String?
    @State private var playing: MediaSource?
    #if os(iOS)
    @State private var player: AVPlayer?
    @Environment(\.scenePhase) private var phase
    #endif

    private var item: CloudItem { info?.item ?? file }
    private var sources: [MediaSource] {
        if model.example && file.kind.playable {
            return [
                MediaSource(id: "original", label: L("原画"), url: nil, original: true, height: 2160, requiresQuota: true),
                MediaSource(id: "high", label: "1080p", url: nil, original: false, height: 1080),
                MediaSource(id: "standard", label: "720p", url: nil, original: false, height: 720)
            ]
        }
        return info?.sources ?? []
    }
    private var duration: Double? { model.example && file.kind.playable ? 2880 : info?.duration }

    var body: some View {
        List {
            Section {
                if file.kind.playable || item.thumbnail != nil || file.thumbnail != nil || file.kind == .image {
                    Artwork(file: file, url: item.thumbnail ?? file.thumbnail, example: model.example,
                            radius: 14, width: 322, height: 186)
                        .aspectRatio(1.73, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                }
                Text(item.name).font(.headline)
                LabeledContent("类型", value: item.kind.title)
                if let size = item.bytes ?? file.bytes { LabeledContent("大小", value: Display.bytes(size)) }
                if let duration { LabeledContent("时长", value: Display.duration(duration)) }
                if let format = info?.originalDescription { LabeledContent("原画", value: format) }
                if loading { ProgressView() }
                if failed {
                    Text("未能获取更多文件信息。").foregroundStyle(.secondary)
                    Button("重试") { revision += 1 }
                }
            }
            if file.kind.playable && !sources.isEmpty {
                Section("可选画质") {
                    ForEach(sources) { source in
                        if source.requiresQuota {
                            LabeledContent(source.title, value: L("需要额外流量"))
                                .foregroundStyle(.secondary)
                        } else if model.example || source.available {
                            Button { play(source) } label: {
                                Label(source.title, systemImage: "play.circle").frame(minHeight: 44)
                            }
                        } else {
                            LabeledContent(source.title, value: L("不可用")).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let destinationName {
                Label(L("已转存到") + " " + destinationName, systemImage: "checkmark.circle.fill")
            } else {
                Button("转存到云盘") { picking = true }.disabled(saving)
                if saving { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("文件简介")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: revision) { await inspect() }
        .sheet(isPresented: $picking) {
            NavigationStack {
                CloudDestination(model: model, title: L("转存到这里")) { destination in
                    picking = false
                    save(to: destination)
                }
            }
        }
        .sheet(item: $playing) { source in
            if model.example {
                SamplePlayback(model: model, file: file, sharedQuality: source.height)
            } else {
                #if os(iOS)
                VideoPlayer(player: player).onAppear { player?.play() }
                    .onChange(of: phase) { if phase != .active { player?.pause() } }
                    .onDisappear { stop() }
                #endif
            }
        }
    }

    private func play(_ source: MediaSource) {
        guard !source.requiresQuota else { return }
        if model.example { playing = source; return }
        #if os(iOS)
        guard let url = source.url, model.native?.accounts?.locked == false else { return }
        model.native?.player.pause()
        player = AVPlayer(url: url)
        playing = source
        #endif
    }

    private func stop() {
        #if os(iOS)
        player?.pause()
        player = nil
        #endif
    }

    private func inspect() async {
        #if os(iOS)
        guard let native = model.native else { return }
        loading = true
        failed = false
        defer { loading = false }
        do {
            let verified = try await native.client.sharedFile(file, share: share)
            guard !Task.isCancelled, !native.closed else { return }
            info = verified
        } catch { if !Task.isCancelled { failed = true } }
        #endif
    }

    private func save(to destination: CloudItem) {
        guard !saving else { return }
        error = nil
        saving = true
        Task {
            defer { saving = false }
            do {
                if model.example {
                    try model.saveSample(share, selected: [file.id], destination: destination)
                } else {
                    #if os(iOS)
                    guard let native = model.native else { throw PikError.ownerChanged }
                    try await native.client.saveShare(share, ids: [file.id], to: destination.id)
                    guard !native.closed else { return }
                    native.didChangeFiles(also: [destination.id])
                    #endif
                }
                destinationName = destination.name
                onSaved?()
            } catch { self.error = error.localizedDescription }
        }
    }
}
