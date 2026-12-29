#if os(iOS)
import SwiftUI

struct FilesSettings: View {
    @ObservedObject var model: Workspace
    @ObservedObject var publisher: FilesBridge
    @EnvironmentObject private var accounts: Accounts
    @State private var asking = false
    private var enabled: Bool { model.state.filesDomain != nil }

    var body: some View {
        Form {
            Section {
                Toggle("在“文件”中浏览", isOn: Binding(get: { enabled }, set: { value in
                    if value { asking = true }
                    else { Task { await publisher.disable() } }
                }))
                .disabled(!enabled && (!publisher.available || accounts.requiresUnlock || publisher.busy))
                if let count = model.indexProgress, enabled {
                    ProgressView(L("正在更新索引") + " · " + String(count))
                } else if publisher.busy {
                    ProgressView()
                }
                if let expires = publisher.expires, enabled {
                    LabeledContent("访问授权到期", value: expires.formatted(date: .abbreviated, time: .shortened))
                }
                if enabled {
                    Button("刷新目录与授权") { model.ensureIndex() }
                        .disabled(publisher.busy || model.indexProgress != nil || accounts.requiresUnlock)
                }
                if let error = publisher.error { Text(error).foregroundStyle(.red) }
            } footer: {
                if !publisher.available {
                    Text("此版本未配置“文件”扩展的共享容器。")
                } else if accounts.requiresUnlock {
                    Text("使用应用锁时，系统“文件”访问会关闭。")
                } else {
                    Text("在系统“文件”App 的“浏览”中启用 PikPak。只读显示文件夹和不超过 32 MiB 的文件，不显示隐藏项目。授权过期后重新打开 PikPak 刷新。")
                }
            }
        }
        .navigationTitle("系统文件访问")
        .confirmationDialog("允许通过“文件”访问云盘？", isPresented: $asking, titleVisibility: .visible) {
            Button("允许只读访问") { publisher.enable() }
        } message: {
            Text("系统可缓存文件名和打开过的文件。切换账号、退出登录或启用应用锁时会关闭此位置。其他应用已保存的副本仍会保留。")
        }
    }
}
#endif
