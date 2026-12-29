import Foundation
@preconcurrency import FileProvider

final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    private let source: FilesContext

    required init(domain: NSFileProviderDomain) {
        source = FilesContext(domain)
        super.init()
    }

    func invalidate() { source.invalidate() }

    func enumerator(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        try DriveEnumerator(context: source, identifier: identifier)
    }

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        let work = Task.detached(priority: .userInitiated) { [source] in
            defer { progress.completedUnitCount = 1 }
            do {
                let item = try source.lookup(identifier)
                try Task.checkCancellation()
                completionHandler(item, nil)
            } catch { completionHandler(nil, FilesContext.report(error)) }
        }
        progress.cancellationHandler = { work.cancel() }
        return progress
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        let work = Task.detached(priority: .userInitiated) { [source] in
            var temporary: URL?
            do {
                let item = try source.lookup(itemIdentifier)
                guard let file = item.document, !file.folder, let length = file.bytes,
                      let manager = NSFileProviderManager(for: source.domain) else { throw PikError.unavailable }
                if let version = requestedVersion, item.itemVersion.contentVersion != version.contentVersion {
                    throw PikError.stale
                }
                let (_, grant) = try source.open()
                let request = try await grant.contentRequest(for: file)
                let output = try manager.temporaryDirectoryURL().appendingPathComponent(UUID().uuidString)
                temporary = output
                progress.totalUnitCount = max(length, 1)
                try await Self.download(request, to: output, expected: length, progress: progress, source: source)
                if let hash = file.hash, hash.count == 40, try ContentID.hash(output) != hash.uppercased() {
                    throw PikError.damaged
                }
                guard try source.lookup(itemIdentifier).document == file else { throw PikError.stale }
                try Task.checkCancellation()
                progress.completedUnitCount = progress.totalUnitCount
                completionHandler(output, item, nil)
            } catch {
                if let temporary { try? FileManager.default.removeItem(at: temporary) }
                completionHandler(nil, nil, FilesContext.report(error))
            }
        }
        progress.cancellationHandler = { work.cancel() }
        return progress
    }

    private static func download(_ request: URLRequest, to output: URL, expected: Int64,
                                 progress: Progress, source: FilesContext) async throws {
        guard (0...ProviderDocument.maximumBytes).contains(expected) else { throw PikError.oversized }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 300
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        _ = try source.open()
        let (stream, response) = try await transport.bytes(for: request, delegate: HTTPClient.shared)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.expectedContentLength < 0 || response.expectedContentLength == expected else { throw PikError.stale }
        try Data().write(to: output, options: [.withoutOverwriting, .completeFileProtection])
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        var chunk = Data()
        var received: Int64 = 0
        for try await byte in stream {
            guard received < expected else { throw PikError.oversized }
            chunk.append(byte)
            received += 1
            if chunk.count == 64 << 10 {
                try Task.checkCancellation()
                if received.isMultiple(of: 1 << 20) { _ = try source.open() }
                try handle.write(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
                progress.completedUnitCount = received
            }
        }
        guard received == expected else { throw PikError.damaged }
        try handle.write(contentsOf: chunk)
        try handle.synchronize()
    }

    // The item capabilities and every mutation entry point agree on read-only access.
    private func denied(_ finish: (Error) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        progress.completedUnitCount = 1
        finish(CocoaError(.fileWriteNoPermission))
        return progress
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions, request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        denied { completionHandler(nil, fields, false, $0) }
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion,
                    changedFields: NSFileProviderItemFields, contents newContents: URL?,
                    options: NSFileProviderModifyItemOptions, request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        denied { completionHandler(nil, changedFields, false, $0) }
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions, request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        denied { completionHandler($0) }
    }
}
