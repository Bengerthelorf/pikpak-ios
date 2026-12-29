#if os(iOS)
import SwiftUI
import Photos

struct AlbumSelection: View {
    @ObservedObject var controller: BackupController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var choices: [AlbumChoice]?
    @State private var reading = false
    @State private var failure: String?
    @State private var query = ""
    @State private var request = 0

    private var filtered: [AlbumChoice] {
        (choices ?? []).filter { query.trimmed.isEmpty || $0.name.localizedStandardContains(query.trimmed) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("选择一个你创建的相簿。PikPak 只会备份这个相簿，选好云盘目标后还需单独开启备份。")
                    if status == .notDetermined {
                        Button("允许选择相簿") {
                            Task {
                                status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                                request += 1
                            }
                        }
                    } else if status != .authorized {
                        Text("目前的照片权限可能无法显示相簿。也可以从云盘的“上传照片或视频”单次选择，无须开放照片图库。")
                            .foregroundStyle(.secondary)
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            Link("打开系统设置", destination: url)
                        }
                    }
                } footer: {
                    if controller.source != nil {
                        Text("换用新来源会暂停现有备份。")
                    }
                }
                if reading { ProgressView() }
                if let failure { Text(failure).foregroundStyle(.red) }
                if choices != nil {
                    Section("我的相簿") {
                        if filtered.isEmpty { Text("没有可选的相簿").foregroundStyle(.secondary) }
                        ForEach(filtered) { album in
                            Button {
                                do {
                                    try controller.pick(album)
                                    dismiss()
                                } catch { failure = error.localizedDescription }
                            } label: {
                                HStack {
                                    Label(album.name, systemImage: "photo.stack")
                                    Spacer()
                                    if let count = album.count { Text(String(count)).foregroundStyle(.secondary) }
                                    if album.id == controller.source?.album { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("选取相簿")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .onChange(of: phase) { if phase == .active { request += 1 } }
            .task(id: request) {
                status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                choices = nil
                failure = nil
                guard AlbumChoice.authorized else { reading = false; return }
                reading = true
                do {
                    let result = try await AlbumChoice.all()
                    try Task.checkCancellation()
                    choices = result
                } catch {
                    if !Task.isCancelled { failure = error.localizedDescription }
                }
                if !Task.isCancelled { reading = false }
            }
        }
    }
}
#endif
