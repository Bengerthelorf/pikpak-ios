#if os(iOS)
import Foundation
import Photos

struct AlbumChoice: Sendable, Identifiable, Hashable {
    let id: String
    let name: String
    let count: Int?

    static var authorized: Bool {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited: return true
        default: return false
        }
    }

    static func all() async throws -> [AlbumChoice] {
        guard authorized else { throw BackupReason.noAccess }
        let list = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        var choices = [AlbumChoice]()
        for index in 0..<list.count {
            try Task.checkCancellation()
            let album = list.object(at: index)
            guard let title = album.localizedTitle?.trimmed.nonempty, !album.localIdentifier.isEmpty else { continue }
            let approximate = album.estimatedAssetCount
            choices.append(AlbumChoice(id: album.localIdentifier, name: title, count: approximate == NSNotFound ? nil : approximate))
        }
        return choices.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

/// Instances belong to a single backup run. Only explicitly selected personal
/// albums are accepted. Neither a stale identifier nor limited access falls
/// back to the user's entire library, a smart album or a different album.
actor AlbumReader {
    private let id: String
    private let engine: FolderBackup
    private var assets: [String: String] = [:]

    init(id: String, engine: FolderBackup) {
        self.id = id
        self.engine = engine
    }

    private func album() throws -> PHAssetCollection {
        guard AlbumChoice.authorized, !id.isEmpty, id.utf8.count <= 1024,
              let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject,
              album.assetCollectionType == .album, album.assetCollectionSubtype == .albumRegular,
              album.localIdentifier == id else { throw BackupReason.noAccess }
        return album
    }

    private func originals(_ asset: PHAsset) -> [PHAssetResource] {
        guard !asset.isHidden, asset.mediaType == .image || asset.mediaType == .video else { return [] }
        return PHAssetResource.assetResources(for: asset).filter {
            $0.type == .photo || $0.type == .video || $0.type == .pairedVideo
        }
    }

    func listing(_ receipts: FolderReceipts) throws -> FolderBackup.Batch {
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        let collection = try album()
        let selected = PHAsset.fetchAssets(in: collection, options: options)
        var batch = FolderBackup.Batch()
        let deadline = ContinuousClock.now.advanced(by: FolderBackup.maximumTime)
        assets.removeAll()
        for index in 0..<selected.count {
            try Task.checkCancellation()
            // Never back up a partial directory until all name collisions are known.
            if ContinuousClock.now >= deadline {
                return .init(items: [], report: .init(deferred: selected.count))
            }
            autoreleasepool {
                let asset = selected.object(at: index)
                let resources = originals(asset)
                if resources.isEmpty { batch.report.skipped += 1 }
                for entry in resources {
                    guard let item = engine.photoItem(filename: entry.originalFilename, modified: asset.modificationDate) else {
                        batch.report.skipped += 1
                        continue
                    }
                    assets[item.key] = asset.localIdentifier
                    batch.items.append(item)
                }
            }
        }
        return engine.ordered(batch, ledger: receipts)
    }

    func stage(_ item: FolderBackup.Item, output: URL, allowance: Int64) async throws -> Int64 {
        try Task.checkCancellation()
        let collection = try album()
        guard let localID = assets[item.key] else { throw PikError.stale }
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.predicate = NSPredicate(format: "localIdentifier == %@", localID)
        // Verify membership and modification time again immediately before reading.
        guard let asset = PHAsset.fetchAssets(in: collection, options: options).firstObject,
              asset.localIdentifier == localID, asset.modificationDate == item.modified else { throw PikError.stale }
        let matches = originals(asset).filter { $0.originalFilename == item.name }
        guard matches.count == 1, let resource = matches.first else { throw PikError.stale }
        let writer = try BoundedMediaWriter(url: output, limit: allowance)
        let reader = AlbumResourceRequest()
        let complete: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = false
                guard reader.start(continuation) else { return }
                let job = PHAssetResourceManager.default().requestData(for: resource, options: options, dataReceivedHandler: { data in
                    if !writer.accept(data) { reader.cancel() }
                }, completionHandler: { error in
                    reader.finish(error == nil)
                })
                reader.attach(job)
            }
        } onCancel: {
            writer.cancel()
            reader.cancel()
        }
        try Task.checkCancellation()
        guard AlbumChoice.authorized else { throw BackupReason.noAccess }
        return try writer.finish(sourceFailed: !complete)
    }
}

/// A cancellation may precede installation of the request ID or race the
/// completion handler. Never resume twice or call PhotoKit under the lock.
private final class AlbumResourceRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var job: PHAssetResourceDataRequestID?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var cancelled = false
    private var finished = false

    func start(_ waiting: CheckedContinuation<Bool, Never>) -> Bool {
        lock.lock()
        let stopped = cancelled
        if !stopped { continuation = waiting }
        lock.unlock()
        if stopped { waiting.resume(returning: false) }
        return !stopped
    }

    func attach(_ identity: PHAssetResourceDataRequestID) {
        lock.lock()
        let stop = cancelled && !finished
        if !finished && !stop { job = identity }
        lock.unlock()
        if stop { PHAssetResourceManager.default().cancelDataRequest(identity) }
    }

    func finish(_ success: Bool) {
        lock.lock()
        finished = true
        let waiting = continuation
        continuation = nil
        job = nil
        lock.unlock()
        waiting?.resume(returning: success)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let waiting = continuation
        let live = job
        continuation = nil
        job = nil
        lock.unlock()
        if let live { PHAssetResourceManager.default().cancelDataRequest(live) }
        waiting?.resume(returning: false)
    }
}
#endif
