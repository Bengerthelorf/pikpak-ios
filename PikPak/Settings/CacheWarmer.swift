#if os(iOS)
import SwiftUI

@MainActor
final class CacheWarmer: ObservableObject {
    enum Mode: Equatable, Sendable { case directories, thumbnails, posters }
    @Published var mode: Mode?
    @Published var progress = 0
    @Published var count = 0
    @Published var summary: String?
    private weak var services: NativeServices?
    private var task: Task<Void, Never>?
    private var generation = UUID()

    init(services: NativeServices) { self.services = services }

    func cancel() {
        generation = UUID()
        task?.cancel()
        mode = nil
        task = nil
    }

    func start(_ mode: Mode) {
        guard let services, !services.closed, let model = services.model else { return }
        services.persist()
        cancel()
        let ticket = generation
        self.mode = mode
        summary = nil
        progress = 0
        count = 0
        let limits = model.state.previewLimits
        task = Task {
            defer {
                if generation == ticket { self.mode = nil; task = nil }
            }
            do {
                await services.images.setLimits(limits)
                let index = try await services.repo.synchronize { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.mode != nil, self.generation == ticket, self.count == 0 else { return }
                        self.progress = value
                    }
                }
                try Task.checkCancellation()
                guard generation == ticket, !services.closed else { return }
                model.index = index
                services.rebuildCatalog()
                if mode == .directories {
                    summary = L("已更新目录索引") + " · " + String(index.snapshot.rows.count) + " " + L("项")
                    return
                }
                guard limits.enabled else { return }
                let policy = services.matches.api
                let library = model.snapshot().library
                let urls = try await Task.detached(priority: .utility) {
                    let candidates: [URL]
                    switch mode {
                    case .directories: return [URL]()
                    case .thumbnails:
                        let sorted = index.snapshot.rows.values.sorted {
                            ($0.modified ?? .distantPast, $0.id) > ($1.modified ?? .distantPast, $1.id)
                        }
                        candidates = sorted.compactMap(\.thumbnail)
                    case .posters:
                        let safe = try Catalog.build(index, preferences: policy.display(library))
                        let works = safe.works.filter { $0.category != .restricted || policy.keys.adultEnabled }
                        let ordered = works.sorted { $0.added > $1.added }
                        candidates = ordered.compactMap(\.posterURL) + ordered.compactMap(\.backdropURL)
                    }
                    // Populate the newest entries last so eviction preserves them.
                    return Array(candidates.unique { $0 }.prefix(limits.entries).reversed())
                }.value
                try Task.checkCancellation()
                guard generation == ticket, !services.closed else { return }
                count = urls.count
                progress = 0
                let images = services.images
                var stored = 0
                await withTaskGroup(of: Bool.self) { group in
                    for (i, url) in urls.enumerated() {
                        if Task.isCancelled { group.cancelAll(); break }
                        if i >= 3, let success = await group.next() {
                            guard generation == ticket else { group.cancelAll(); break }
                            if success { stored += 1 }
                            progress += 1
                        }
                        group.addTask { await images.prefetch(url) }
                    }
                    while let success = await group.next() {
                        guard generation == ticket else { group.cancelAll(); break }
                        if success { stored += 1 }
                        progress += 1
                    }
                }
                try Task.checkCancellation()
                guard generation == ticket else { return }
                summary = L("预载完成") + " · \(stored)/\(count)"
            } catch is CancellationError { }
            catch { if generation == ticket { summary = error.localizedDescription } }
        }
    }
}
#endif
