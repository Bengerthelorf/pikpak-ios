#if os(iOS)
import SwiftUI
import LocalAuthentication
import AuthenticationServices
import WidgetKit

struct KnownAccount: Identifiable, Codable, Equatable {
    var id: String
    var username: String
}

@MainActor
final class Accounts: ObservableObject {
    @Published private(set) var known: [KnownAccount] = []
    @Published private(set) var current: Workspace?
    @Published private(set) var ready = false
    @Published var loginPresented = false
    @Published private(set) var hasSavedPassword = false
    @Published private(set) var retryingLogin = false
    private(set) var loginAccount: KnownAccount?
    private(set) var rememberOnLogin = false
    @Published var locked = false
    @Published var error: String?
    @Published var transitioning = false
    @Published var requiresUnlock = false
    private var authenticating = false
    private var mustReadPolicy = true
    private var accessEpoch = UUID()
    private var retainedURL: URL?
    private let verification = VerificationFlow()
    private let defaults = UserDefaults.standard
    private let lastID = "active-account"

    private var restoring: Task<Void, Never>?

    func restore() async {
        guard !ready else { return }
        if let restoring { await restoring.value; return }
        let task = Task { await restoreOnce() }
        restoring = task
        await task.value
        restoring = nil
    }

    private func restoreOnce() async {
        defer { ready = true }
        #if DEBUG
        if let sample = NativeSample.launch {
            current = sample.makeWorkspace()
            return
        }
        #endif
        do {
            try readPolicy()
            if requiresUnlock { locked = true; return }
            try await restoreActive()
        } catch {
            // Never offer a new login, account picker or deep-link handler
            // when protected storage was unavailable during cold launch.
            if mustReadPolicy { locked = true }
            self.error = error.localizedDescription
        }
    }

    private func readPolicy() throws {
        let required = try Keychain.read(Bool.self, key: "require-auth") ?? false
        let names = try Keychain.read([KnownAccount].self, key: "accounts") ?? []
        requiresUnlock = required
        known = names
        mustReadPolicy = false
    }

    private func restoreActive() async throws {
        guard let key = defaults.string(forKey: lastID), known.contains(where: { $0.id == key }) else { return }
        try await choose(key)
    }

    func presentLogin(for account: KnownAccount? = nil, remember: Bool = false) {
        guard !locked, !transitioning, !retryingLogin else { return }
        loginAccount = account
        rememberOnLogin = remember
        loginPresented = true
    }

    private func authenticate(username: String, password: String) async throws -> Session {
        let epoch = accessEpoch
        let session: Session
        do { session = try await SignIn.login(username: username, password: password) }
        catch PikError.verify(let url, let expected) {
            guard !locked, epoch == accessEpoch else { throw CancellationError() }
            let answer = try await verification.present(url, expected: expected)
            try Task.checkCancellation()
            guard !locked, epoch == accessEpoch else { throw CancellationError() }
            session = try await SignIn.login(username: username, password: password, answer: answer)
        }
        try Task.checkCancellation()
        guard !locked, epoch == accessEpoch else { throw PikError.stale }
        return session
    }

    func signIn(username: String, password: String, remember: Bool) async throws {
        guard !transitioning, !locked, !retryingLogin else { throw PikError.stale }
        transitioning = true
        defer { transitioning = false }
        let epoch = accessEpoch
        let expected = loginAccount
        let session = try await authenticate(username: username, password: password)
        if let expected, expected.id != session.namespace { throw PikError.ownerChanged }
        let profile = KnownAccount(id: session.namespace, username: session.username)
        if current?.native?.namespace == profile.id { await closeWorkspace() }
        guard !locked, epoch == accessEpoch else { throw CancellationError() }
        let key = "password." + profile.id
        if remember {
            try Keychain.write(password, key: key, whenUnlocked: true)
        } else {
            try Keychain.delete(key)
        }
        try Keychain.write(session, key: session.credentialKey)
        var saved = known.filter { $0.id != profile.id }
        saved.insert(profile, at: 0)
        try Keychain.write(saved, key: "accounts")
        known = saved
        try await show(session)
        loginPresented = false
    }

    /// Called only after a rejected PikPak session, or an explicit retry.
    /// The shared client validates the returned identity before committing it.
    func recover(_ expired: Session) async throws -> Session {
        guard let services = current?.native, services.namespace == expired.namespace,
              !services.closed, !transitioning, !locked, !loginPresented,
              UIApplication.shared.applicationState == .active else { throw PikError.signedOut }
        let key = "password." + expired.namespace
        guard hasSavedPassword, let password = try Keychain.read(String.self, key: key), !password.isEmpty
        else { throw PikError.signedOut }
        let epoch = accessEpoch
        do {
            let fresh = try await authenticate(username: expired.username, password: password)
            guard !locked, !transitioning, !loginPresented, accessEpoch == epoch, hasSavedPassword,
                  current?.native === services, !services.closed else { throw CancellationError() }
            return fresh
        } catch PikError.credentials {
            // Never keep submitting a rejected password for subsequent page requests.
            guard current?.native === services, accessEpoch == epoch, !locked,
                  !transitioning, !loginPresented else { throw CancellationError() }
            try forgetPassword()
            throw PikError.signedOut
        }
    }

    func retryLogin() async {
        guard !transitioning, !retryingLogin, !locked, let services = current?.native,
              let account = known.first(where: { $0.id == services.namespace }) else { return }
        guard hasSavedPassword else { presentLogin(for: account); return }
        retryingLogin = true
        defer { retryingLogin = false }
        do {
            try await services.client.retryLogin()
            guard current?.native === services, !services.closed, !locked, let current else { return }
            current.loginRequired = false
            current.error = nil
            services.run { services, workspace in
                var info = try await services.client.account()
                if info.name.isEmpty { info.name = services.username }
                workspace.account = info
            }
            await current.refresh(current.path.last ?? .folder(.root))
            if !current.libraryFolders.isEmpty { current.ensureIndex() }
        } catch is CancellationError {
        } catch {
            guard current?.native === services, !locked else { return }
            services.report(error)
        }
    }

    func forgetPassword() throws {
        guard !locked, let namespace = current?.native?.namespace else { throw PikError.stale }
        try Keychain.delete("password." + namespace)
        hasSavedPassword = false
    }

    func choose(_ namespace: String) async throws {
        guard !transitioning, !locked, known.contains(where: { $0.id == namespace }) else { throw PikError.stale }
        if current?.native?.namespace == namespace { return }
        transitioning = true
        defer { transitioning = false }
        guard let session = try Keychain.read(Session.self, key: "session." + namespace), session.namespace == namespace
        else { throw PikError.signedOut }
        try await show(session)
    }

    private func show(_ session: Session) async throws {
        let epoch = accessEpoch
        let services = try NativeServices(session: session, accounts: self)
        let workspace = Workspace(services: services)
        await closeWorkspace()
        guard !locked, epoch == accessEpoch else { throw CancellationError() }
        defaults.set(session.namespace, forKey: lastID)
        hasSavedPassword = Keychain.contains("password." + session.namespace)
        current = workspace
        services.accounts = self
        services.attach(workspace)
        if let url = retainedURL {
            retainedURL = nil
            handle(url)
        }
    }

    func explore() { if !locked && !transitioning { current = Workspace() } }

    func remove(_ namespace: String, includingFiles: Bool) async throws {
        guard !locked, !transitioning, known.contains(where: { $0.id == namespace }) else { throw PikError.stale }
        transitioning = true
        defer { transitioning = false }
        let session = try Keychain.read(Session.self, key: "session." + namespace)
        if current?.native?.namespace == namespace { await closeWorkspace() }
        if defaults.string(forKey: lastID) == namespace { defaults.removeObject(forKey: lastID) }
        try AppBridge.removeInbox(scope: namespace)
        try Keychain.delete("password." + namespace)
        try Keychain.delete("session." + namespace)
        try Keychain.delete("vault." + namespace)
        try Keychain.delete("providers." + namespace)
        try Keychain.delete("folder-backup." + namespace)
        try Keychain.delete("follow-routes." + namespace)
        let remaining = known.filter { $0.id != namespace }
        try Keychain.write(remaining, key: "accounts")
        known = remaining
        if includingFiles, let session, session.namespace == namespace {
            let disk = try LocalFiles(owner: session.owner)
            try FileManager.default.removeItem(at: disk.root)
            try FileManager.default.removeItem(at: disk.cache)
        }
    }

    func closeWorkspace() async {
        verification.cancel()
        let workspace = current
        current = nil
        hasSavedPassword = false
        workspace?.endTrial()
        await workspace?.native?.close()
        withExtendedLifetime(workspace) {}
        if workspace?.native != nil { AppBridge.clearWidget() }
    }

    func setLock(_ enabled: Bool) async {
        guard !authenticating else { return }
        authenticating = true
        defer { authenticating = false }
        do {
            guard try await authenticate() else { return }
            try Keychain.write(enabled, key: "require-auth")
            requiresUnlock = enabled
            if enabled {
                AppBridge.clearWidget()
                await current?.native?.folderBackup.stop()
                await current?.native?.follows.stop()
                await current?.native?.files.disable()
            } else {
                current?.native?.folderBackup.schedule()
                current?.native?.follows.schedule()
            }
            current?.native?.publishWidget()
            current?.native?.player.updatePicturePolicy()
            current?.native?.player.updateNowPlaying()
        } catch { self.error = error.localizedDescription }
    }

    func lockIfNeeded() {
        if requiresUnlock {
            accessEpoch = UUID()
            locked = true
            loginPresented = false
            verification.cancel()
            current?.endTrial()
            current?.native?.player.pause()
        }
    }

    func unlock() async {
        guard locked, !authenticating else { return }
        authenticating = true
        defer { authenticating = false }
        do {
            if mustReadPolicy { try readPolicy() }
            let epoch = accessEpoch
            if requiresUnlock {
                guard try await authenticate(), accessEpoch == epoch else { return }
            }
            locked = false
            if current == nil { try await restoreActive() }
            else { current?.native?.foreground() }
            if let url = retainedURL { retainedURL = nil; handle(url) }
            current?.native?.checkInbox()
        } catch { self.error = error.localizedDescription }
    }

    private func authenticate() async throws -> Bool {
        let context = LAContext()
        var reason: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &reason) else {
            if let reason { throw reason }
            throw PikError.unavailable
        }
        return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: L("验证身份以访问 PikPak"))
    }

    func handle(_ url: URL) {
        guard !locked, let services = current?.native else { retainedURL = url; return }
        services.handle(url)
    }

    func resolve(_ url: URL, expected: String?) async throws -> String {
        let epoch = accessEpoch
        guard !locked, !transitioning else { throw CancellationError() }
        let result = try await verification.present(url, expected: expected)
        guard !locked, !transitioning, accessEpoch == epoch else { throw CancellationError() }
        return result
    }
}

/// The system's authentication sheet handles the provider's challenge.
/// Record the presenter and continuation under one attempt ID. Starting a
/// new sheet must not allow a late callback from an old sheet to finish it.
@MainActor
private final class VerificationFlow: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var window: UIWindow?
    private var active: UUID?
    private var waiting: CheckedContinuation<URL, Error>?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }

    func cancel() {
        if let active { cancel(active) }
    }

    private func cancel(_ attempt: UUID) {
        guard attempt == active else { return }
        let pending = session
        complete(attempt, url: nil, error: CancellationError())
        pending?.cancel()
    }

    private func complete(_ attempt: UUID, url: URL?, error: Error?) {
        guard active == attempt, let waiting else { return }
        active = nil
        self.waiting = nil
        window = nil
        session = nil
        if let error { waiting.resume(throwing: error) }
        else if let url { waiting.resume(returning: url) }
        else { waiting.resume(throwing: CancellationError()) }
    }

    func present(_ url: URL, expected: String?) async throws -> String {
        try Task.checkCancellation()
        guard active == nil, ServiceChallenge.allows(url),
              let keyWindow = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive && $0.keyWindow != nil })?.keyWindow
        else { throw PikError.denied }
        let attempt = UUID()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                window = keyWindow
                waiting = continuation
                active = attempt
                let auth = ASWebAuthenticationSession(url: url, callback: .customScheme(ServiceChallenge.scheme)) {
                    [weak self] callback, error in
                    Task { @MainActor in self?.complete(attempt, url: callback, error: error) }
                }
                auth.presentationContextProvider = self
                auth.prefersEphemeralWebBrowserSession = true
                session = auth
                if !auth.start() { complete(attempt, url: nil, error: PikError.unavailable) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(attempt) }
        }
        try Task.checkCancellation()
        return try ServiceChallenge.response(result, expected: expected)
    }
}
#endif
