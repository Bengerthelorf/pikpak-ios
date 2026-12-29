#if os(iOS)
import AVFoundation
import UniformTypeIdentifiers

/// AVFoundation calls this delegate on the main queue. Only request state and
/// respond(with:) live there. Network and file operations run outside the UI actor.
@MainActor
final class StreamLoader: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    private let metadata: Task<any PlaybackByteStream, Error>
    private let clip: ClipStream?
    private var jobs = [ObjectIdentifier: Task<Void, Never>]()
    private var stopped = false
    private(set) var transferred: Int64 = 0

    init(source: MediaSource, file: CloudItem, cache: StreamCache) {
        clip = nil
        metadata = Task { try await ProgressiveStream.open(source, file: file, cache: cache) }
        super.init()
    }

    init(clip: ClipStream) {
        self.clip = clip
        metadata = Task { clip }
        super.init()
    }

    func makeItem() -> AVPlayerItem {
        var url = URL(string: "pikpak-media://content")!
        url.appendPathComponent(UUID().uuidString)
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(self, queue: .main)
        return AVPlayerItem(asset: asset)
    }

    func cancel() {
        stopped = true
        metadata.cancel()
        if let clip { Task { await clip.close() } }
        for job in jobs.values { job.cancel() }
        jobs.removeAll()
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !stopped, request.request.url?.scheme == "pikpak-media",
              request.contentInformationRequest != nil || request.dataRequest != nil else { return false }
        let key = ObjectIdentifier(request)
        guard jobs[key] == nil else { return true }
        guard jobs.count < 12 else { return false }
        jobs[key] = Task { [weak self] in
            guard let self else { return }
            defer { self.jobs[key] = nil }
            do {
                let stream = try await self.metadata.value
                try self.check(request)
                if let info = request.contentInformationRequest {
                    guard let type = UTType(mimeType: stream.mime) else { throw PikError.unavailable }
                    info.contentType = type.identifier
                    info.contentLength = stream.length
                    info.isByteRangeAccessSupported = true
                }
                if let dataRequest = request.dataRequest {
                    let window = try stream.requestWindow(start: dataRequest.requestedOffset, current: dataRequest.currentOffset,
                                                          count: dataRequest.requestedLength,
                                                          throughEnd: dataRequest.requestsAllDataToEndOfResource)
                    var offset = window.lowerBound
                    while offset < window.upperBound {
                        try self.check(request)
                        let slice = try await stream.read(from: offset, to: window.upperBound)
                        try self.check(request)
                        guard !slice.data.isEmpty else { throw PikError.damaged }
                        dataRequest.respond(with: slice.data)
                        offset += Int64(slice.data.count)
                        self.transferred += Int64(slice.transferred)
                    }
                }
                try self.check(request)
                request.finishLoading()
            } catch {
                guard !request.isFinished, !request.isCancelled, !self.stopped else { return }
                request.finishLoading(with: error)
            }
        }
        return true
    }

    private func check(_ request: AVAssetResourceLoadingRequest) throws {
        try Task.checkCancellation()
        if stopped || request.isCancelled || request.isFinished { throw CancellationError() }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        jobs.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }
}
#endif
