#if os(iOS)
import UIKit

/// Long-pressing the app icon exposes the same three actions on every
/// device. All actions route through Accounts so a locked app opens no data.
@MainActor
final class QuickActionScene: NSObject, UIWindowSceneDelegate {
    static weak var delegate: AppDelegate?

    private enum Destination: String, CaseIterable {
        case drive
        case recent
        case download = "new-task"

        var title: String {
            switch self {
            case .drive: L("云盘")
            case .recent: L("继续观看")
            case .download: L("新建云下载")
            }
        }

        var symbol: String {
            switch self {
            case .drive: "folder"
            case .recent: "play.circle"
            case .download: "icloud.and.arrow.down"
            }
        }
    }

    static func register(_ application: UIApplication, delegate: AppDelegate) {
        self.delegate = delegate
        application.shortcutItems = Destination.allCases.map { action in
            UIApplicationShortcutItem(type: action.rawValue, localizedTitle: action.title, localizedSubtitle: nil,
                                      icon: UIApplicationShortcutIcon(systemImageName: action.symbol), userInfo: nil)
        }
    }

    @discardableResult
    static func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard let action = Destination(rawValue: item.type), let delegate,
              let url = URL(string: AppGroup.scheme + "://" + action.rawValue) else { return false }
        delegate.notificationRoute = url
        return true
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(Self.handle(shortcutItem))
    }
}

extension AppDelegate {
    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = connectingSceneSession.configuration
        if connectingSceneSession.role == .windowApplication {
            configuration.delegateClass = QuickActionScene.self
            if let item = options.shortcutItem { QuickActionScene.handle(item) }
        }
        return configuration
    }
}
#endif
