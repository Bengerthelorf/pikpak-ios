#if os(iOS)
import SwiftUI
import UIKit

struct ApplicationRoot: View {
    @ObservedObject var delegate: AppDelegate
    @ObservedObject var accounts: Accounts
    @Environment(\.scenePhase) private var phase
    @State private var shield = SnapshotShield()

    var body: some View {
        Group {
            if !accounts.ready {
                ProgressView()
            } else if accounts.locked {
                VStack(spacing: 22) {
                    Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
                    Text("PikPak").font(.largeTitle.bold())
                    Button("解锁") { Task { await accounts.unlock() } }.primaryActionStyle()
                }
                .task { await accounts.unlock() }
            } else if let workspace = accounts.current {
                MainTabs(model: workspace)
                    .id(ObjectIdentifier(workspace))
            } else {
                WelcomeScreen(login: { accounts.presentLogin() }) { accounts.explore() }
            }
        }
        .environmentObject(accounts)
        .task { await accounts.restore() }
        .onOpenURL { accounts.handle($0) }
        .onChange(of: delegate.notificationRoute, initial: true) { _, route in
            if let route { accounts.handle(route); delegate.notificationRoute = nil }
        }
        .sheet(isPresented: $accounts.loginPresented) {
            LoginScreen().environmentObject(accounts)
        }
        .alert(L("无法完成操作"), isPresented: .error($accounts.error)) { Button("好") {} } message: { Text(accounts.error ?? "") }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .inactive:
                if accounts.current?.state.settings.privacyCover == true || accounts.requiresUnlock { shield.install() }
            case .background:
                accounts.current?.native?.background()
                accounts.lockIfNeeded()
            case .active:
                shield.remove()
                if !accounts.locked { accounts.current?.native?.foreground() }
            default: break
            }
        }
    }
}

@MainActor
private final class SnapshotShield {
    private var window: UIWindow?
    func install() {
        guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState != .background }) else { return }
        let shield = UIWindow(windowScene: scene)
        shield.windowLevel = .alert + 1
        shield.isUserInteractionEnabled = false
        let content = ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            Image(systemName: "lock.icloud.fill").font(.largeTitle).foregroundStyle(.secondary)
        }
        shield.rootViewController = UIHostingController(rootView: content)
        shield.isHidden = false
        self.window = shield
    }
    func remove() { window?.isHidden = true; window = nil }
}

struct LoginScreen: View {
    @EnvironmentObject private var accounts: Accounts
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""
    @State private var remember = false
    @State private var initialized = false
    @State private var failure: String?
    @State private var attempt: Task<Void, Never>?
    @FocusState private var focus: Field?
    enum Field { case account, password }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("邮箱或手机号", text: $username)
                        .keyboardType(.emailAddress).textContentType(.username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(accounts.loginAccount != nil)
                        .focused($focus, equals: .account).submitLabel(.next)
                        .onSubmit { focus = .password }
                    SecureField("密码", text: $password)
                        .textContentType(.password).focused($focus, equals: .password)
                        .submitLabel(.go).onSubmit { signIn() }
                    Toggle("记住密码", isOn: $remember)
                } footer: {
                    Text("这是第三方客户端。密码直接提交给 PikPak。开启后仅保存在本机钥匙串，登录过期时在前台尝试重新登录。")
                }
                .disabled(accounts.transitioning)
                Section {
                    Button(action: signIn) {
                        HStack {
                            Spacer()
                            if accounts.transitioning { ProgressView() }
                            if failure != nil { Text("重试登录") } else { Text("登录") }
                            Spacer()
                        }
                    }.disabled(!canSubmit)
                }
                if let failure { Text(failure).foregroundStyle(.red) }
                if !accounts.known.isEmpty && accounts.current == nil {
                    Section("已登录的账号") {
                        ForEach(accounts.known) { account in
                            Button(account.username) {
                                Task {
                                    do { try await accounts.choose(account.id); dismiss() }
                                    catch { failure = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
                Section {
                    Link("PikPak 官网", destination: URL(string: "https://mypikpak.com/")!)
                }
            }
            .navigationTitle(accounts.loginAccount == nil ? L("登录 PikPak") : L("重新登录"))
            .onAppear {
                guard !initialized else { return }
                initialized = true
                remember = accounts.rememberOnLogin
                if let account = accounts.loginAccount {
                    username = account.username
                    focus = .password
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { attempt?.cancel(); dismiss() } }
            }
            .interactiveDismissDisabled(accounts.transitioning)
            .onDisappear { attempt?.cancel(); password = "" }
        }
    }

    private var canSubmit: Bool { !username.trimmed.isEmpty && !password.isEmpty && !accounts.transitioning }

    private func signIn() {
        guard canSubmit else { return }
        focus = nil
        failure = nil
        attempt = Task {
            do {
                try await accounts.signIn(username: username, password: password, remember: remember)
                password = ""
                dismiss()
            } catch is CancellationError { }
            catch {
                failure = error.localizedDescription
                if (error as? PikError) == .credentials { password = ""; focus = .password }
            }
        }
    }
}

extension Binding where Value == Bool {
    static func error(_ value: Binding<String?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}
#endif
