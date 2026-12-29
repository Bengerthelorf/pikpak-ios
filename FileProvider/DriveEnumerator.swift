import Foundation
@preconcurrency import FileProvider

final class DriveEnumerator: NSObject, NSFileProviderEnumerator, @unchecked Sendable {
    private let source: FilesContext
    private let parent: String?
    private let lock = NSLock()
    private var invalid = false

    init(context: FilesContext, identifier: NSFileProviderItemIdentifier) throws {
        source = context
        parent = identifier == .workingSet ? nil : try DriveDocument.decode(identifier)
        super.init()
    }

    func invalidate() { lock.withLock { invalid = true } }
    private func open() throws -> FilesCatalog {
        guard !lock.withLock({ invalid }) else { throw CancellationError() }
        return try source.open().0
    }

    private struct Cursor: Codable {
        let revision: Int64
        let after: String
    }

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        Task.detached(priority: .userInitiated) { [self] in
            do {
                let catalog = try open()
                let start: Cursor?
                if page.rawValue == NSFileProviderPage.initialPageSortedByName as Data ||
                   page.rawValue == NSFileProviderPage.initialPageSortedByDate as Data || page.rawValue.isEmpty {
                    start = nil
                } else {
                    guard page.rawValue.count <= 1024,
                          let decoded = try? JSONDecoder().decode(Cursor.self, from: page.rawValue),
                          decoded.after.isIdentifier else { throw NSFileProviderError(.pageExpired) }
                    start = decoded
                }
                let result = try catalog.page(parent: parent, after: start?.after ?? "", expected: start?.revision)
                var next: NSFileProviderPage?
                if result.more, let last = result.items.last {
                    let cursor = Cursor(revision: result.revision, after: last.id)
                    next = NSFileProviderPage(try JSONEncoder().encode(cursor))
                }
                _ = try open()
                observer.didEnumerate(result.items.map { DriveDocument($0) })
                observer.finishEnumerating(upTo: next)
            } catch PikError.stale {
                observer.finishEnumeratingWithError(NSFileProviderError(.pageExpired))
            } catch { observer.finishEnumeratingWithError(FilesContext.report(error)) }
        }
    }

    private func anchor(_ revision: Int64) -> NSFileProviderSyncAnchor {
        NSFileProviderSyncAnchor(rawValue: Data(String(revision).utf8))
    }

    func currentSyncAnchor(completionHandler: @escaping @Sendable (NSFileProviderSyncAnchor?) -> Void) {
        Task.detached { [self] in
            completionHandler(try? anchor(open().revision()))
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        Task.detached { [self] in
            do {
                guard syncAnchor.rawValue.count < 24,
                      let revision = Int64(String(decoding: syncAnchor.rawValue, as: UTF8.self)) else { throw PikError.stale }
                let result = try open().changes(parent: parent, after: revision) { updates, deleted in
                    _ = try open()
                    if !deleted.isEmpty { observer.didDeleteItems(withIdentifiers: deleted.map(DriveDocument.identifier)) }
                    if !updates.isEmpty { observer.didUpdate(updates.map { DriveDocument($0) }) }
                }
                _ = try open()
                observer.finishEnumeratingChanges(upTo: anchor(result), moreComing: false)
            } catch PikError.stale {
                observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
            } catch { observer.finishEnumeratingWithError(FilesContext.report(error)) }
        }
    }
}
