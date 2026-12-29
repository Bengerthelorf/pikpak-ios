#if os(iOS) && canImport(CMetaTube)
import SwiftUI

struct EmbeddedSourceSettings: View {
    @Binding var keys: ServiceKeys
    var initialQuery = ""
    @State private var initialized = false
    @State private var query = ""

    var body: some View {
        List {
            Section {
                option(LocalSource.portraits)
            } header: { Text("演员照片") } footer: {
                Text("只在查看本机来源配对的演员时尝试获取照片。")
            }
            Section {
                ForEach(LocalSource.movies.filter { source in
                    query.isEmpty || source.id.localizedStandardContains(query) || source.host.localizedStandardContains(query)
                }) { source in option(source) }
            } header: { Text("本机 MetaTube") } footer: {
                Text("保存后，在目录配对中加入本机 MetaTube。查询只发送作品编号、片名或资料 ID，网站可能使用各自的图片服务。")
            }
        }
        .navigationTitle("本机资料来源")
        .onAppear {
            if !initialized { query = initialQuery; initialized = true }
        }
        .searchable(text: $query, prompt: "搜索名称或域名")
    }

    private func option(_ source: LocalSource) -> some View {
        Toggle(isOn: Binding(get: { keys.enabledRules.contains(source.consentKey) }, set: { enabled in
            if enabled { keys.enabledRules.insert(source.consentKey) }
            else { keys.enabledRules.remove(source.consentKey) }
        })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(source.id)
                Text(source.host).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
#endif
