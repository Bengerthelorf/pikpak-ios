#if os(iOS)
import Foundation

@MainActor
final class MatchingService {
    private weak var services: NativeServices?
    let browser = CatalogBrowserSessions()
    private var ruleCache: (inputs: [String], rules: [CatalogRule])?
    private var worker: Task<Void, Never>?
    private var generation = UUID()
    private var retryAfter: [MetadataQuery.ID: Date] = [:]
    static let builtIn: [String] = ["javbus","jav321","missav"].compactMap { id in
        guard let url = Bundle.main.url(forResource: id, withExtension: "json") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    init(services: NativeServices) { self.services = services }

    var rules: [CatalogRule] {
        let inputs = services?.model?.state.localRules ?? []
        if let ruleCache, ruleCache.inputs == inputs { return ruleCache.rules }
        let rules = CatalogRule.effective(inputs, defaults: Self.builtIn, browser: browser)
        ruleCache = (inputs, rules)
        return rules
    }

    var api: MetadataServices {
        let keys = services?.keys ?? ServiceKeys()
        let enabled = rules.filter { keys.enabledRules.contains($0.consentKey) && (!$0.restricted || keys.adultEnabled) }
        return MetadataServices(keys: keys, language: services?.model?.state.settings.libraryLanguage ?? "zh-CN", rules: enabled)
    }

    func cancel(reset: Bool = true) {
        if reset { retryAfter.removeAll() }
        generation = UUID()
        worker?.cancel()
        worker = nil
        services?.model?.matchStatus = nil
    }

    func automatic(force: Bool = false) {
        guard let services, let model = services.model, worker == nil, !services.closed,
              force || model.state.settings.automaticMatches else { return }
        guard let index = model.index else { return }
        var options = api
        options.budget = MetadataBudget(keys: options.keys)
        let lookup = options
        let prefs = model.snapshot().library
        let catalog = model.catalog
        let id = UUID()
        let activeRoots = Set(prefs.roots.map(\.id))
        retryAfter = retryAfter.filter { $0.value > .now && activeRoots.contains($0.key.root) }
        let cooldown = force ? [:] : retryAfter
        generation = id
        worker = Task { [weak self, weak model] in
            guard let self, let model else { return }
            var found = 0
            var failures = 0
            defer {
                if self.generation == id {
                    self.worker = nil
                    model.matchStatus = nil
                    if found > 0 { services.rebuildCatalog() }
                }
            }
            do {
                let prepare = Task.detached(priority: .utility) {
                    try MetadataQuery.candidates(catalog: catalog, index: index, preferences: prefs, api: lookup, retryAfter: cooldown)
                }
                let pending = try await withTaskCancellationHandler {
                    try await prepare.value
                } onCancel: { prepare.cancel() }
                try Task.checkCancellation()
                guard self.generation == id, !pending.isEmpty else { return }
                model.matchStatus = L("配对资料") + " · 0 / \(pending.count)"
                let maximum = min(pending.count, max(6, lookup.keys.libraryLimit))
                try await withThrowingTaskGroup(of: MetadataQuery.Response.self) { group in
                    var next = maximum
                    var completed = 0
                    for request in pending.prefix(maximum) {
                        group.addTask { try await request.resolve(using: lookup) }
                    }
                    for try await result in group {
                        try Task.checkCancellation()
                        guard self.generation == id, !services.closed,
                              activeRoots == Set(model.libraryFolders.map(\.id)),
                              services.keys == lookup.keys, model.state.settings.libraryLanguage == lookup.language
                        else { throw CancellationError() }
                        let request = result.query
                        let work = request.work
                        completed += 1
                        model.matchStatus = L("配对资料") + " · \(completed) / \(pending.count)"
                        if prefs.policies[work.root] == model.state.library.policies[work.root],
                           work.parts.allSatisfy({ part in
                               model.state.library.corrections[part.id] == prefs.corrections[part.id] &&
                               model.index?.snapshot.rows[part.id]?.parent == part.file.parent
                           }) {
                            if let entry = result.entry {
                                self.assign(entry, to: work, in: model)
                                found += 1
                                if found.isMultiple(of: 10) { services.persist() }
                            }
                            if result.failed { failures += 1 }
                            self.retryAfter[request.id] = Date().addingTimeInterval(result.failed ? 300 : 86400)
                        }
                        if next < pending.count {
                            let request = pending[next]
                            next += 1
                            group.addTask { try await request.resolve(using: lookup) }
                        }
                    }
                }
                if force && failures > 0 { model.error = L("部分资料来源没有响应，请检查设置。") }
            } catch is CancellationError { return }
            catch { if self.generation == id { services.report(error) } }
        }
    }

    func assign(_ entry: Metadata?, to work: Work, in model: Workspace) {
        if let entry { model.state.library.metadata[entry.id] = entry }
        for part in work.parts {
            var binding = model.state.library.corrections[part.id] ?? LibraryBinding()
            binding.match = entry?.id
            binding.poster = nil
            binding.backdrop = nil
            binding.skipped = entry == nil
            model.state.library.corrections[part.id] = binding
        }
    }
}
#endif
