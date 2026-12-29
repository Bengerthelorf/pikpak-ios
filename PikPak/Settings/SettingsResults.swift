import SwiftUI

/// Keep results as links to the real settings pages. Keywords describe the
/// controls inside a page and are localized with those controls.
struct SettingsResults: View {
    @ObservedObject var model: Workspace
    let query: String
    private var sourceNames: [String] {
        #if os(iOS)
        guard let service = model.native else { return [] }
        var sources = service.matches.rules.filter { !$0.restricted || service.keys.adultEnabled }
            .flatMap { [$0.name, $0.id, $0.base.host ?? ""] }
        #if canImport(CMetaTube)
        if service.keys.adultEnabled {
            sources += (LocalSource.movies + [LocalSource.portraits]).flatMap { [$0.id, $0.host] }
        }
        #endif
        return sources.filter { !$0.isEmpty }.unique { $0 }
        #else
        return []
        #endif
    }
    private var matches: [SettingsLookup.Match] {
        #if os(iOS)
        let index = SettingsLookup(account: model.native != nil, systemAPIs: true,
                                   restricted: model.restrictedEnabled, sourceNames: sourceNames)
        #else
        let index = SettingsLookup(account: false, systemAPIs: false)
        #endif
        return index.matches(query)
    }

    var body: some View {
        let results = matches
        if results.isEmpty {
            #if os(iOS)
            ContentUnavailableView.search(text: query)
            #else
            Text("没有匹配的设置").foregroundStyle(.secondary)
            #endif
        } else {
            Section {
                ForEach(results) { match in
                    if match.id == .space {
                        Button { model.showSpace() } label: { row(match) }
                            .accessibilityIdentifier("setting-space")
                    } else {
                        NavigationLink {
                            screen(match.id)
                        } label: { row(match) }
                        .accessibilityIdentifier("setting-" + match.id.rawValue)
                    }
                }
            }
        }
    }

    private func row(_ match: SettingsLookup.Match) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(match.title)
            if let context = match.context {
                Text(context).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func screen(_ page: SettingsLookup.Page) -> some View {
        switch page {
        #if os(iOS)
        case .account: AccountScreen(model: model)
        case .appearance: AppearanceSettings(model: model)
        case .privacy: if let service = model.native { PrivacySettings(model: model, service: service) }
        case .providers:
            let source = sourceNames.first { $0.localizedStandardContains(query.trimmed) }
            ProviderSettings(model: model, selectedSource: source == nil ? "" : query.trimmed)
        case .comments: CommentsConfiguration(model: model)
        case .transfers:
            if let service = model.native { LocalSettings(model: model, services: service) }
            else { SampleStorage(model: model) }
        case .folderBackup: if let service = model.native { FolderBackupSettings(model: model, controller: service.folderBackup) }
        case .updates:
            if let service = model.native { FollowSettings(model: model, controller: service.follows) }
            else { SampleFollows(model: model) }
        case .cache: if let service = model.native { CacheOptions(model: model, warmer: service.warmer) }
        case .sync:
            if let service = model.native { SyncSettings(model: model, manager: service.backup) }
            else { SampleSync(model: model) }
        case .files: if let service = model.native { FilesSettings(model: model, publisher: service.files) }
        case .about: AboutScreen()
        #else
        case .transfers: SampleStorage(model: model)
        case .sync: SampleSync(model: model)
        case .updates: SampleFollows(model: model)
        case .appearance: Form { AppearanceChoice(model: model) }.navigationTitle("外观")
        case .about: Form { SampleAbout() }.navigationTitle("关于 PikPak")
        case .account, .privacy, .providers, .comments, .folderBackup, .cache, .files:
            EmptyView()
        #endif
        case .space: EmptyView()  // Space analysis uses the same presentation as the account screen.
        case .browsing: BrowseSettings(model: model)
        case .quotas: QuotaSettings(model: model)
        case .video: Form { VideoPreferences(options: $model.state.settings) }.navigationTitle("播放器")
        case .gestures: Form { GesturePreferences(model: model) }.navigationTitle("播放器")
        case .display: LibraryDisplaySettings(model: model)
        case .library: SourceSettings(model: model)
        case .player: PlayerSettings(model: model)
        case .captions: CaptionStyle(model: model)
        case .tools: DeviceTools(model: model)
        }
    }
}
