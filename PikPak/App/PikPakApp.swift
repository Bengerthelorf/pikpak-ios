import SwiftUI

@main
struct PikPakApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #endif
    var body: some Scene {
        WindowGroup {
            #if os(iOS)
            ApplicationRoot(delegate: delegate, accounts: delegate.accounts)
            #else
            SampleRoot()
            #endif
        }
    }
}

struct SampleRoot: View {
    @StateObject private var model = Workspace()
    @State private var opened = false
    var body: some View {
        if opened {
            MainTabs(model: model)
        } else {
            WelcomeScreen { opened = true }
        }
    }
}

enum Area: Int, Hashable, CaseIterable, Codable {
    case drive, library, transfers, settings
    var title: String {
        switch self {
        case .drive: L("云盘")
        case .library: L("影视库")
        case .transfers: L("传输")
        case .settings: L("设置")
        }
    }
}

struct MainTabs: View {
    @ObservedObject var model: Workspace

    #if arch(wasm32)
    @State private var driveReady = false
    @State private var announcedTab = Area.drive.title + " · " + DisplayMode.system.title
    private var currentTab: String {
        model.area.title + " · " + model.state.settings.appearance.title
    }
    #endif

    private var colorScheme: ColorScheme? {
        switch model.state.settings.appearance {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }

    var body: some View {
        TabView(selection: $model.area) {
            Tab("云盘", systemImage: "folder", value: Area.drive) {
                #if arch(wasm32)
                // Give the subset a frame to install the tab bar before it
                // expands the grid and the scroll views in the first tab.
                if driveReady {
                    DriveNavigation(model: model)
                } else {
                    ProgressView()
                        .task {
                            try? await Task.sleep(for: .milliseconds(120))
                            if !Task.isCancelled { driveReady = true }
                        }
                }
                #else
                DriveNavigation(model: model)
                #endif
            }
            Tab("影视库", systemImage: "film", value: Area.library) {
                NavigationStack {
                    #if arch(wasm32)
                    if model.area == .library { LibraryPage(model: model) }
                    #else
                    LibraryPage(model: model)
                    #endif
                }
            }
            Tab("传输", systemImage: "arrow.up.arrow.down", value: Area.transfers) {
                NavigationStack {
                    #if arch(wasm32)
                    if model.area == .transfers { TransferPage(model: model) }
                    #else
                    TransferPage(model: model)
                    #endif
                }
            }
            Tab("设置", systemImage: "gearshape", value: Area.settings) {
                NavigationStack {
                    #if arch(wasm32)
                    if model.area == .settings { SettingsPage(model: model) }
                    #else
                    SettingsPage(model: model)
                    #endif
                }
            }
        }
        #if arch(wasm32)
        // The preview caches an adjacent tab's icon tint during transitions.
        // Republish the label once settled, keeping the same TabView, navigation
        // stacks and selection. This is never compiled into an Apple target.
        .accessibilityValue(announcedTab)
        .task(id: currentTab) {
            if announcedTab == currentTab { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { announcedTab = currentTab }
        }
        #endif
        .preferredColorScheme(colorScheme)
        #if os(iOS)
        .nativeWorkspace(model)
        #endif
        #if arch(wasm32)
        .alert("无法完成操作", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("好") { model.error = nil }
        } message: { Text(model.error ?? "") }
        #endif
        .task(id: model.example && model.sampleCloud.running) {
            if model.example { await model.advanceSampleCloud() }
        }
        .sheet(isPresented: $model.showingTabs) { FolderTabs(model: model) }
        .sheet(item: $model.sampleRequest) { request in SampleSheet(model: model, request: request) }
        .sheet(item: $model.samplePlaying) { file in SamplePlayback(model: model, file: file) }
    }
}
