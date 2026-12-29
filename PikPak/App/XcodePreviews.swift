#if os(iOS) && DEBUG
import SwiftUI

/// Supply an initial location to the real app. Xcode's canvas and the Sample
/// scheme use the same TabView, navigation stack and data as the demo.
enum NativeSample: String {
    case drive, library, firstSeason, secondSeason, transfers, offline, settings

    static var launch: NativeSample? {
        let process = ProcessInfo.processInfo
        let arguments = process.arguments
        guard arguments.contains("-sample-workspace") || process.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" else {
            return nil
        }
        let prefix = "-sample-start="
        guard let selection = arguments.first(where: { $0.hasPrefix(prefix) }) else { return .drive }
        return NativeSample(rawValue: String(selection.dropFirst(prefix.count))) ?? .drive
    }

    @MainActor func makeWorkspace(appearance: DisplayMode = .system) -> Workspace {
        let space = Workspace()
        space.isolatedExample = true
        space.state.settings.appearance = appearance
        switch self {
        case .drive: space.area = .drive
        case .library: space.area = .library
        case .firstSeason, .secondSeason:
            space.area = .library
            if let title = space.catalog.work(for: "e2") {
                space.selectedSeasons[title.id] = self == .secondSeason ? 2 : 1
                space.openExampleTitle = true
            }
        case .transfers, .offline:
            space.area = .transfers
            space.transferMode = self == .offline ? 2 : 0
        case .settings: space.area = .settings
        }
        return space
    }
}

private struct NativeSampleView: View {
    @StateObject private var accounts = Accounts()
    @StateObject private var model: Workspace

    init(_ page: NativeSample, appearance: DisplayMode = .system) {
        _model = StateObject(wrappedValue: page.makeWorkspace(appearance: appearance))
    }

    var body: some View {
        MainTabs(model: model).environmentObject(accounts)
    }
}

#Preview("云盘") { NativeSampleView(.drive) }
#Preview("影视库") { NativeSampleView(.library) }
#Preview("第 1 季") { NativeSampleView(.firstSeason) }
#Preview("第 2 季") { NativeSampleView(.secondSeason) }
#Preview("第 2 季 · 深色") { NativeSampleView(.secondSeason, appearance: .dark) }
#Preview("剧季 · 大字体") { NativeSampleView(.firstSeason).dynamicTypeSize(.accessibility2) }
#Preview("传输") { NativeSampleView(.transfers) }
#Preview("离线库") { NativeSampleView(.offline) }
#Preview("设置") { NativeSampleView(.settings) }
#endif
