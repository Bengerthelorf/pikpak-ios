import Foundation
@preconcurrency import FileProvider
import UniformTypeIdentifiers

final class DriveDocument: NSObject, NSFileProviderItemProtocol {
    let document: ProviderDocument?
    init(_ document: ProviderDocument?) {
        self.document = document
        super.init()
    }

    static func identifier(_ id: String) -> NSFileProviderItemIdentifier {
        id.isEmpty ? .rootContainer : NSFileProviderItemIdentifier("cloud-" + id)
    }

    static func decode(_ identifier: NSFileProviderItemIdentifier) throws -> String {
        if identifier == .rootContainer { return "" }
        guard identifier.rawValue.hasPrefix("cloud-") else { throw NSFileProviderError(.noSuchItem) }
        let raw = String(identifier.rawValue.dropFirst(6))
        guard raw.isIdentifier else { throw NSFileProviderError(.noSuchItem) }
        return raw
    }

    var itemIdentifier: NSFileProviderItemIdentifier { Self.identifier(document?.id ?? "") }
    var parentItemIdentifier: NSFileProviderItemIdentifier { Self.identifier(document?.parent ?? "") }
    var filename: String { document?.name ?? "PikPak" }
    private var folder: Bool { document?.folder ?? true }
    var capabilities: NSFileProviderItemCapabilities { folder ? [.allowsContentEnumerating] : [.allowsReading, .allowsEvicting] }
    var contentType: UTType {
        if folder { return .folder }
        return UTType(filenameExtension: (filename as NSString).pathExtension) ?? .data
    }
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: document?.contentVersion ?? Data([1]),
                                  metadataVersion: document?.metadataVersion ?? Data([1]))
    }
    var documentSize: NSNumber? { document?.bytes.map { NSNumber(value: $0) } }
    var creationDate: Date? { document?.created }
    var contentModificationDate: Date? { document?.modified }
}

/// All objects for a domain share the same invalidation flag. A suspended
/// read cannot resume under a new account, even if a file ID is reused.
final class FilesContext: @unchecked Sendable {
    let domain: NSFileProviderDomain
    private let lock = NSLock()
    private var invalid = false

    init(_ domain: NSFileProviderDomain) { self.domain = domain }
    func invalidate() { lock.withLock { invalid = true } }

    func open() throws -> (FilesCatalog, FilesGrant) {
        try Task.checkCancellation()
        guard !lock.withLock({ invalid }), let id = UUID(uuidString: domain.identifier.rawValue),
              let base = ProviderAccess.root else { throw NSFileProviderError(.notAuthenticated) }
        let catalog = FilesCatalog(root: base.appendingPathComponent("Drive", isDirectory: true), domain: id)
        return (catalog, try ProviderAccess.read(id))
    }

    func lookup(_ identifier: NSFileProviderItemIdentifier) throws -> DriveDocument {
        let raw = try DriveDocument.decode(identifier)
        let (catalog, _) = try open()
        if raw.isEmpty { return DriveDocument(nil) }
        guard let entry = try catalog.lookup(raw) else { throw NSFileProviderError(.noSuchItem) }
        return DriveDocument(entry)
    }

    static func report(_ error: Error) -> Error {
        if error is CancellationError { return CocoaError(.userCancelled) }
        if error is NSFileProviderError { return error }
        switch error as? PikError {
        case .signedOut, .ownerChanged, .verify, .denied, .service(401, _), .service(403, _):
            return NSFileProviderError(.notAuthenticated)
        // This read-only catalog cannot vend old content. On iOS the requested
        // snapshot is no longer an available item in the domain.
        case .stale, .service(404, _), .oversized, .invalidInput: return NSFileProviderError(.noSuchItem)
        default: return NSFileProviderError(.serverUnreachable)
        }
    }
}
