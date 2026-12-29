#if os(iOS)
import SwiftUI
import ImageIO

/// Separate cache roots for each account. Decoding stays off the main actor,
/// and the files on disk have hashed names instead of signed CDN URLs.
actor ImageStorage {
    private var disk: BoundedDisk
    private let memory = NSCache<NSString, UIImage>()
    private var work = [String: Task<UIImage, Error>]()
    private var generation = 0
    private var protectedEndpoint: URL?
    private var token = ""

    func configure(_ keys: ServiceKeys) {
        let endpoint = keys.adultEnabled ? MetadataServices.resource(keys.metaTube) : nil
        let credential = keys.adultEnabled ? keys.metaTubeToken : ""
        if endpoint != protectedEndpoint || credential != token { resetMemory() }
        protectedEndpoint = endpoint
        token = credential
    }

    func setLimits(_ limits: PreviewLimits) {
        if limits.enabled != disk.limits.enabled { resetMemory() }
        disk.configure(limits)
    }

    init(directory: URL) {
        disk = BoundedDisk(directory: directory)
        memory.totalCostLimit = 72 << 20
    }

    func image(_ url: URL, pixels: Int) async throws -> UIImage {
        guard url.absoluteString.asHTTPS != nil else { throw PikError.invalidInput }
        let hash = Digest.sha256(Data(url.absoluteString.utf8)).hex
        let key = hash + "-\(pixels)"
        if let value = memory.object(forKey: key as NSString) { return value }
        if let active = work[key] { return try await active.value }
        let version = generation
        let task = Task<UIImage, Error> {
            var data = self.disk.load(hash)
            var value = data.flatMap { Self.decode($0, pixels: pixels) }
            if value == nil {
                var request = URLRequest(url: url)
                let reply: HTTPReply
                if let base = self.protectedEndpoint, !self.token.isEmpty, url.host == base.host, url.port == base.port,
                   url.path.hasPrefix(base.appendingPathComponent("v1/images/primary/").path + "/"),
                   url.query == nil, url.fragment == nil {
                    request.setValue("Bearer " + self.token, forHTTPHeaderField: "Authorization")
                    reply = try await HTTPClient.shared.isolated(request, limit: 12 << 20)
                } else {
                    reply = try await HTTPClient.shared.isolated(request, limit: 12 << 20)
                }
                try Task.checkCancellation()
                guard reply.succeeded else { throw PikError.unavailable }
                data = reply.data
                value = Self.decode(reply.data, pixels: pixels)
                if value != nil, version == self.generation {
                    try? self.disk.store(reply.data, key: hash)
                }
            }
            guard let value else { throw PikError.malformed }
            if version == self.generation {
                let cost = value.cgImage.map { $0.bytesPerRow * $0.height } ?? data?.count ?? 0
                self.memory.setObject(value, forKey: key as NSString, cost: cost)
            }
            return value
        }
        work[key] = task
        defer { if version == generation { work[key] = nil } }
        return try await task.value
    }

    private static func decode(_ data: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(2560, pixels)]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    func prefetch(_ url: URL) async -> Bool {
        guard disk.limits.enabled, !Task.isCancelled else { return false }
        let key = Digest.sha256(Data(url.absoluteString.utf8)).hex
        if disk.load(key) != nil { return true }
        do {
            _ = try await image(url, pixels: 260)
            return disk.load(key) != nil
        } catch { return false }
    }

    private func resetMemory() {
        generation &+= 1
        for task in work.values { task.cancel() }
        work.removeAll()
        memory.removeAllObjects()
    }

    func clear() throws {
        resetMemory()
        try disk.clear()
    }
}

private struct ArtworkCacheKey: EnvironmentKey {
    static let defaultValue: ImageStorage? = nil
}

extension EnvironmentValues {
    var imageStorage: ImageStorage? {
        get { self[ArtworkCacheKey.self] }
        set { self[ArtworkCacheKey.self] = newValue }
    }
}

struct CachedImage: View {
    let url: URL
    var fallback: String = "photo"
    var pixels = 780
    var fit = false
    @Environment(\.imageStorage) private var storage
    @State private var image: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        Color.secondary.opacity(0.10)
            .overlay {
                if let image, loadedURL == url {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                } else {
                    Image(systemName: fallback).font(.title2).foregroundStyle(.secondary)
                }
            }.clipped()
            .task(id: url) {
                guard let storage else { return }
                do {
                    let value = try await storage.image(url, pixels: pixels)
                    try Task.checkCancellation()
                    image = value
                    loadedURL = url
                } catch { if !Task.isCancelled { image = nil } }
            }.accessibilityHidden(true)
    }
}
extension ImageStorage {
    /// A widget never causes a network image fetch.
    func cachedJPEG(_ url: URL, pixels: Int) -> Data? {
        let key = Digest.sha256(Data(url.absoluteString.utf8)).hex
        guard let data = disk.load(key),
              let image = Self.decode(data, pixels: pixels) else { return nil }
        return image.jpegData(compressionQuality: 0.72)
    }
}
#endif
