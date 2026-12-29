import SwiftUI
#if os(iOS)
import UniformTypeIdentifiers
#endif

struct DeviceTools: View {
    @ObservedObject var model: Workspace
    var body: some View {
        Form {
            Section {
                #if os(iOS)
                Button("播放本机视频", systemImage: "play.rectangle") {
                    model.picker = .trial
                    model.importing = true
                }.disabled(model.pendingTrial != nil)
                if model.pendingTrial != nil {
                    HStack {
                        ProgressView()
                        Spacer()
                        Button("取消") { model.pendingTrial = nil }
                    }
                }
                if model.native != nil {
                    Button("打开 ZIP 或种子文件", systemImage: "doc.zipper") {
                        model.picker = .local
                        model.importing = true
                    }
                }
                #endif
                NavigationLink {
                    FileIDScreen()
                } label: {
                    Label("计算本地文件 GCID", systemImage: "number")
                }
            } footer: {
                #if os(iOS)
                Text("播放和计算 GCID 都在本机完成，不会上传所选文件。")
                #else
                Text("在 iPhone 或 iPad 上可以从“文件”选择视频、压缩包和其他文件。预览使用示例文件。")
                #endif
            }
        }
        .navigationTitle("本机工具")
    }
}

struct FileIDScreen: View {
    var expected: String?
    @State private var output: FileFingerprint?
    @State private var comparison = ""
    #if os(iOS)
    @State private var importing = false
    @State private var completed: Int64 = 0
    @State private var total: Int64 = 0
    @State private var generation: UUID?
    @State private var worker: Task<FileFingerprint, Error>?
    @State private var message: String?
    @State private var copied = false
    #endif

    var body: some View {
        Form {
            Section {
                #if os(iOS)
                if generation != nil {
                    if total > 0 {
                        ProgressView(value: Double(completed), total: Double(total)) {
                            Text("正在计算文件哈希")
                        } currentValueLabel: {
                            Text(Display.bytes(completed) + " / " + Display.bytes(total)).monospacedDigit()
                        }
                    } else {
                        HStack { ProgressView(); Text("正在计算文件哈希") }
                    }
                    Button("取消", role: .cancel) { cancel() }
                } else {
                    Button("选择文件", systemImage: "doc") { importing = true }
                    Button("使用内置片段 Lake.mp4") {
                        if let url = Bundle.main.url(forResource: "Lake", withExtension: "mp4") { inspect(url) }
                        else { message = PikError.unavailable.localizedDescription }
                    }
                    if let message { Text(message).foregroundStyle(.secondary) }
                }
                #else
                Button("使用示例文件 Lake.mp4") { output = .sample }
                #endif
            } footer: {
                Text("GCID 是 PikPak 的文件内容标识。可以用它核对本地文件和云盘文件，不用于验证来源。")
            }
            if let output {
                Section("GCID") {
                    LabeledContent("文件", value: output.name)
                    LabeledContent("大小", value: Display.bytes(output.count))
                    #if os(iOS)
                    Text(output.gcid).font(.callout.monospaced()).textSelection(.enabled)
                    Button(copied ? L("已拷贝") : L("拷贝 GCID"), systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": output.gcid]],
                                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                        copied = true
                    }
                    SwiftUI.ShareLink(item: output.gcid) { Label("共享 GCID", systemImage: "square.and.arrow.up") }
                    #else
                    Text(output.gcid).font(.callout.monospaced())
                    #endif
                }
            }
            Section("核对 GCID") {
                if let expected {
                    Text(expected).font(.callout.monospaced())
                } else {
                    TextField("输入要核对的 GCID", text: $comparison)
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        #endif
                }
                if let output, !(expected ?? comparison).trimmed.isEmpty {
                    if let match = FileFingerprint.normalized(expected ?? comparison) {
                        if match == output.gcid {
                            Label("内容标识一致", systemImage: "checkmark.circle")
                        } else {
                            Label("内容标识不一致", systemImage: "exclamationmark.triangle")
                        }
                    } else {
                        Text("GCID 应为 40 个十六进制字符。").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("计算本地文件 GCID")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            do { inspect(try result.get()) }
            catch { message = error.localizedDescription }
        }
        .onDisappear { cancel() }
        #endif
    }

    #if os(iOS)
    private func cancel() {
        generation = nil
        worker?.cancel()
        worker = nil
    }
    private func inspect(_ url: URL) {
        cancel()
        let token = UUID()
        generation = token
        completed = 0
        total = 0
        copied = false
        output = nil
        message = nil
        let task = Task.detached(priority: .userInitiated) {
            try FileFingerprint.inspect(url) { _, n, size in
                let interval = max(1, size / Int64(ContentID.blockSize(size)) / 128)
                guard n == size || (n / Int64(ContentID.blockSize(size))).isMultiple(of: interval) else { return }
                Task { @MainActor in
                    if generation == token && completed <= n { total = size; completed = n }
                }
            }
        }
        worker = task
        Task {
            defer {
                if generation == token { worker = nil; generation = nil }
            }
            do {
                let checked = try await task.value
                if generation == token { output = checked }
            } catch {
                if generation == token && !(error is CancellationError) { message = error.localizedDescription }
            }
        }
    }
    #endif
}
