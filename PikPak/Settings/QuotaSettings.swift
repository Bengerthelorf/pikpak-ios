import SwiftUI

struct QuotaSummary: View {
    let info: AccountInfo
    let preferences: BrowsePreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(preferences.quotas) { kind in
                if let band = info.quota(kind) {
                    VStack(alignment: .leading, spacing: 5) {
                        if kind != .storage || preferences.quotas.count > 1 || preferences.detailed {
                            Text(kind.title).font(.subheadline)
                        }
                        if let fraction = band.fraction {
                            ProgressView(value: fraction).accessibilityLabel(kind.title)
                        }
                        Text(band.summary).font(.caption).foregroundStyle(.secondary)
                        if preferences.detailed, let left = band.remaining {
                            Text(L("剩余额度") + " " + Display.bytes(left)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

struct QuotaSettings: View {
    @ObservedObject var model: Workspace
    private var options: BrowsePreferences { model.state.settings.browsing }

    var body: some View {
        Form {
            if let info = model.account, !options.quotas.isEmpty {
                Section {
                    QuotaSummary(info: info, preferences: options)
                        .padding(.vertical, 6)
                        #if arch(wasm32)
                        .padding(.horizontal, 18)
                        #endif
                }
            }
            Section {
                ForEach(QuotaKind.allCases) { kind in
                    Toggle(kind.title, isOn: Binding(get: { options.quotas.contains(kind) }, set: { visible in
                        model.state.settings.browsing.show(kind, visible: visible)
                    }))
                }
            } header: { Text("显示项目") } footer: {
                Text("在设置主页和 iPad 侧边栏显示已选额度。服务未返回的项目会自动隐藏。")
            }
            Section {
                Toggle("显示剩余额度", isOn: $model.state.settings.browsing.detailed)
            }
        }
        .navigationTitle("容量与流量")
    }
}
