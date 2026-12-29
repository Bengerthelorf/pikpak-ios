import Foundation
import Testing
@testable import PikPakKit

struct LibraryVisibilityTests {
    private func entry(_ id: String) -> HistoryEntry {
        HistoryEntry(id: id, name: id + ".mp4", seconds: 40, duration: 200)
    }

    @Test func restrictedMustBeExplicitAndEachSurfaceHasItsOwnOptIn() {
        var settings = AppPreferences()
        let initial = LibraryVisibility(settings, enabled: true)
        #expect(initial.includes(.series))
        #expect(!initial.includes(.restricted))
        #expect(initial.initial(.restricted) == nil)
        #expect(initial.includes(.restricted, selecting: .restricted))
        var library = CatalogPreferences()
        library.corrections["one"] = LibraryBinding(category: .restricted)
        let rows = [entry("one"), entry("two")]
        func ids(_ settings: AppPreferences, enabled: Bool) -> [String] {
            let visibility = LibraryVisibility(settings, enabled: enabled)
            return visibility.recent(rows, catalog: Catalog(), library: library, index: nil, ready: true).map(\.id)
        }
        settings.libraryPrivacy.expandByDefault = true
        #expect(LibraryVisibility(settings, enabled: true).includes(.restricted))
        #expect(ids(settings, enabled: true) == ["two"])
        settings.libraryPrivacy.showInContinue = true
        settings.libraryPrivacy.expandByDefault = false
        #expect(!LibraryVisibility(settings, enabled: true).includes(.restricted))
        #expect(ids(settings, enabled: true) == ["one", "two"])
        #expect(ids(settings, enabled: false) == ["two"])
        settings.browsing.showCategory(.restricted, visible: false)
        let hidden = LibraryVisibility(settings, enabled: true)
        #expect(!hidden.offers(.restricted))
        #expect(!hidden.includes(.restricted, selecting: .restricted))
        #expect(ids(settings, enabled: true) == ["two"])
    }

    @Test func ancestryAndMetadataAreCheckedEvenWhenAMovieIsOutsideTheIndex() throws {
        let source = CloudItem(id: "folder", name: "Hidden", folder: true)
        let nested = CloudItem(id: "nested", name: "Level 2", parent: source.id, folder: true)
        let files = [source, nested, CloudItem(id: "one", name: "One.mp4", parent: nested.id),
                     CloudItem(id: "two", name: "Two.mp4"), CloudItem(id: "three", name: "Three.mp4")]
        let index = try DriveIndex(IndexSnapshot(rows: Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) }),
                                                cursor: nil, fullSync: .now, lastSync: .now))
        var library = CatalogPreferences()
        library.policies[source.id] = FolderPolicy(category: .restricted)
        let info = Metadata(provider: .rules, key: "ref", title: "Three", category: .restricted)
        library.metadata[info.id] = info
        library.corrections["three"] = LibraryBinding(match: info.id)
        let history = [entry("one"), entry("two"), entry("three"), entry("unavailable")]
        let visibility = LibraryVisibility(AppPreferences(), enabled: false)
        #expect(visibility.recent(history, catalog: Catalog(), library: library, index: index, ready: false).isEmpty)
        let recent = visibility.recent(history, catalog: Catalog(), library: library, index: index, ready: true)
        #expect(recent.map(\.id) == ["two"])
        library.policies[""] = FolderPolicy(category: .restricted)
        #expect(visibility.recent(history, catalog: Catalog(), library: library, index: index, ready: true).isEmpty)
    }

    @Test func categoryDisplayCanMigrateButPrivateVisibilityStaysOnDevice() throws {
        var existing = SyncContent(state: AccountState(), keys: ServiceKeys())
        let android = DroidData(groups: ["settings/library": [
            "library_excluded_categories": ["value":["Series","Films","Series","unsupported"]],
            "library_nsfw_in_watching": ["value":true],
            "library_nsfw_expanded_default": ["value":true]
        ]])
        let importPlan = try android.plan(for: existing, chosen: [.settings], index: nil, known: [])
        var restored = try importPlan.applying(to: existing)
        #expect(restored.state.settings.browsing.hiddenCategories == [.film, .series])
        #expect(restored.state.settings.localLibraryPrivacy == nil)
        restored.state.settings.libraryPrivacy.showInContinue = true
        var doc = try restored.export(.settings)
        #expect(doc.records["localLibraryPrivacy"] == nil)
        existing.state.settings.libraryPrivacy.expandByDefault = true
        try existing.replace(.settings, with: doc)
        #expect(!existing.state.settings.libraryPrivacy.showInContinue)
        #expect(existing.state.settings.libraryPrivacy.expandByDefault)
        #expect(existing.state.settings.browsing.hiddenCategories == [.film, .series])
        doc.records["localLibraryPrivacy"] = try JSON.wrap(restored.state.settings.libraryPrivacy)
        #expect(throws: (any Error).self) { try existing.replace(.settings, with: doc) }
    }
}
