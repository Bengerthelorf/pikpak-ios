#if os(iOS)
import Foundation
import Combine
@preconcurrency import FileProvider

/// One publisher, one active domain. Do not put the access grant or the
/// provider catalog in the widget and sharing group.
@MainActor
final class FilesBridge: ObservableObject {
    private weak var services: NativeServices?
    private var writer: Task<Void, Never>?
    private var generation = UUID()
    @Published private(set) var busy = false
    @Published private(set) var expires: Date?
    @Published private(set) var error: String?

    init(services: NativeServices) { self.services = services }
    var available: Bool { ProviderAccess.root != nil }

    private static func registered() async throws -> [NSFileProviderDomain] {
        try await withCheckedThrowingContinuation { continuation in
            NSFileProviderManager.getDomainsWithCompletionHandler { domains, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: domains) }
            }
        }
    }

    private static func register(_ domain: NSFileProviderDomain) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSFileProviderManager.add(domain) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    private static func remove(_ domain: NSFileProviderDomain) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSFileProviderManager.remove(domain) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    private static func catalog(_ id: UUID) throws -> FilesCatalog {
        guard let base = ProviderAccess.root else { throw PikError.denied }
        let directory = base.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        try AppGroup.directory(directory)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        var path = directory
        try path.setResourceValues(flags)
        return FilesCatalog(root: directory, domain: id)
    }

    func enable() {
        guard let services, !services.closed, let model = services.model, services.accounts?.requiresUnlock == false,
              model.state.filesDomain == nil, available, !busy else { return }
        error = nil
        model.state.filesDomain = UUID()
        services.persist()
        model.ensureIndex()
    }

    func publish(_ index: DriveIndex) {
        guard let services, let model = services.model, let id = model.state.filesDomain, !services.closed,
              services.accounts?.requiresUnlock == false, available else { return }
        let previous = writer
        previous?.cancel()
        generation = UUID()
        let attempt = generation
        writer = Task { [weak self, weak services] in
            await previous?.value
            guard let self, let services, self.generation == attempt, !services.closed, !Task.isCancelled else { return }
            self.busy = true
            self.error = nil
            defer { if self.generation == attempt { self.busy = false; self.writer = nil } }
            do {
                let catalog = try Self.catalog(id)
                let worker = Task.detached(priority: .utility) { try catalog.publish(index.snapshot.rows) }
                _ = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                let known = try await Self.registered()
                for domain in known where domain.identifier.rawValue != id.uuidString {
                    try Task.checkCancellation()
                    try await Self.remove(domain)
                    if let prior = UUID(uuidString: domain.identifier.rawValue) { try Self.catalog(prior).discard() }
                }
                let grant = try await services.client.filesGrant(domain: id)
                try Task.checkCancellation()
                guard self.generation == attempt, !services.closed, services.model?.state.filesDomain == id,
                      services.accounts?.requiresUnlock == false else { throw PikError.ownerChanged }
                try ProviderAccess.save(grant)
                let provider = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier(id.uuidString), displayName: "PikPak")
                if !known.contains(where: { $0.identifier == provider.identifier }) {
                    do { try await Self.register(provider) }
                    catch {
                        if self.generation == attempt { try? ProviderAccess.revoke() }
                        throw error
                    }
                }
                try Task.checkCancellation()
                guard self.generation == attempt, !services.closed else { return }
                self.expires = grant.expires
                let manager = NSFileProviderManager(for: provider)
                manager?.signalEnumerator(for: .workingSet) { _ in }
                manager?.signalEnumerator(for: .rootContainer) { _ in }
            } catch {
                if self.generation == attempt && !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    /// Revoke first, then wait out any pending registration before removal.
    func disable() async {
        guard let services, let model = services.model, let id = model.state.filesDomain else { return }
        generation = UUID()
        let previous = writer
        previous?.cancel()
        writer = nil
        busy = true
        error = nil
        expires = nil
        model.state.filesDomain = nil
        services.persist()
        if available {
            do { try ProviderAccess.revoke() }
            catch { self.error = error.localizedDescription }
        }
        await previous?.value
        if available {
            do { try Self.catalog(id).discard() }
            catch { self.error = error.localizedDescription }
            do {
                for provider in try await Self.registered() where provider.identifier.rawValue == id.uuidString {
                    try await Self.remove(provider)
                }
            } catch { self.error = error.localizedDescription }
        }
        busy = false
    }
}
#endif
