import Foundation

/// These two choices are local to the signed-in account on this device.
/// They do not grant permission to contact a metadata service.
struct LocalLibraryPrivacy: Equatable, Sendable {
    var showInContinue = false
    var expandByDefault = false
}

extension BrowsePreferences {
    mutating func showCategory(_ shelf: Shelf, visible: Bool) {
        var hidden = Set(hiddenCategories ?? [])
        if visible { hidden.remove(shelf) } else { hidden.insert(shelf) }
        hiddenCategories = hidden.isEmpty ? nil : Shelf.allCases.filter(hidden.contains)
    }
}

struct LibraryVisibility: Equatable, Sendable {
    private let hidden: Set<Shelf>
    private let privacy: LocalLibraryPrivacy
    private let enabled: Bool

    init(_ settings: AppPreferences, enabled: Bool) {
        self.hidden = Set(settings.browsing.hiddenCategories ?? [])
        self.privacy = settings.libraryPrivacy
        self.enabled = enabled
    }

    func offers(_ category: Shelf) -> Bool {
        !hidden.contains(category) && (category != .restricted || enabled)
    }

    func includes(_ category: Shelf, selecting: Shelf? = nil) -> Bool {
        guard offers(category) else { return false }
        if let selecting { return category == selecting }
        return category != .restricted || privacy.expandByDefault
    }

    /// Only an explicit selection should open the private category. Loading
    /// a saved filter, changing account or restoring settings isn't a selection.
    func initial(_ category: Shelf?) -> Shelf? {
        guard let category, includes(category) else { return nil }
        return category
    }

    /// Recently played content is joined by file ID, never guessed by name.
    /// A private root may be loading or excluded from the catalog. In that
    /// case, consult the local policy and ancestry before exposing a filename.
    func recent(_ history: [HistoryEntry], catalog: Catalog, library: CatalogPreferences,
                index: DriveIndex?, ready: Bool) -> [HistoryEntry] {
        guard ready else { return [] }
        let showPrivate = offers(.restricted) && privacy.showInContinue
        let privateRoots = Set(library.policies.compactMap { $0.value.category == .restricted ? $0.key : nil })
        return history.filter { entry in
            let binding = library.corrections[entry.id]
            let matched = binding?.match.flatMap { library.metadata[$0]?.category }
            let classified = catalog.work(for: entry.id)?.category
            let category = classified ?? binding?.personal?.category ?? binding?.category ?? matched
            if let category, hidden.contains(category) { return false }
            if showPrivate { return true }
            if classified == .restricted || binding?.personal?.category == .restricted || binding?.category == .restricted || matched == .restricted { return false }
            if privateRoots.isEmpty { return true }
            guard let index, let file = index.snapshot.rows[entry.id] else { return false }
            return !privateRoots.contains("") && !index.path(file).contains { privateRoots.contains($0.id) }
        }
    }
}

#if !arch(wasm32)
extension LocalLibraryPrivacy: Codable {}
#endif
