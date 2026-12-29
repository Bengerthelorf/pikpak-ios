#if !arch(wasm32)
import Foundation
#if canImport(CMetaTube)
import CMetaTube
#endif

/// Optional static MetaTube SDK. No listener, authentication state, file
/// URL, account identifier, login cookie or drive access token crosses this ABI.
struct LocalSource: Identifiable, Sendable, Equatable {
    let id: String
    let host: String
    var consentKey: String { "go:1.4.1:" + id + ":" + host }

    static let portraits = LocalSource(id: "Gfriends", host: "raw.githubusercontent.com")
    static let movies: [LocalSource] = [
        LocalSource(id: "10musume", host: "www.10musume.com"),
        LocalSource(id: "1Pondo", host: "www.1pondo.tv"),
        LocalSource(id: "AVE", host: "www.aventertainments.com"),
        LocalSource(id: "C0930", host: "www.c0930.com"),
        LocalSource(id: "Caribbeancom", host: "www.caribbeancom.com"),
        LocalSource(id: "CaribbeancomPR", host: "www.caribbeancompr.com"),
        LocalSource(id: "DAHLIA", host: "dahlia-av.jp"),
        LocalSource(id: "DUGA", host: "duga.jp"),
        LocalSource(id: "FALENO", host: "faleno.jp"),
        LocalSource(id: "FANZA", host: "www.dmm.co.jp"),
        LocalSource(id: "FC2", host: "adult.contents.fc2.com"),
        LocalSource(id: "FC2DB", host: "fc2db.net"),
        LocalSource(id: "fc2hub", host: "javten.com"),
        LocalSource(id: "FC2PPVDB", host: "fc2ppvdb.com"),
        LocalSource(id: "Gcolle", host: "gcolle.net"),
        LocalSource(id: "Getchu", host: "dl.getchu.com"),
        LocalSource(id: "H0930", host: "www.h0930.com"),
        LocalSource(id: "H4610", host: "www.h4610.com"),
        LocalSource(id: "HeyDouga", host: "www.heydouga.com"),
        LocalSource(id: "HEYZO", host: "www.heyzo.com"),
        LocalSource(id: "JAV321", host: "www.jav321.com"),
        LocalSource(id: "JavBus", host: "www.javbus.com"),
        LocalSource(id: "JAVFREE", host: "javfree.me"),
        LocalSource(id: "KIN8", host: "www.kin8tengoku.com"),
        LocalSource(id: "MGS", host: "www.mgstage.com"),
        LocalSource(id: "MURAMURA", host: "www.muramura.tv"),
        LocalSource(id: "MYWIFE", host: "mywife.cc"),
        LocalSource(id: "PACOPACOMAMA", host: "www.pacopacomama.com"),
        LocalSource(id: "Pcolle", host: "www.pcolle.com"),
        LocalSource(id: "SOD", host: "ec.sod.co.jp"),
        LocalSource(id: "TOKYO-HOT", host: "my.tokyo-hot.com"),
    ]

    /// Check images separately from provider requests, including when
    /// displaying previously stored metadata on another device.
    func image(_ url: URL) -> URL? {
        guard url.absoluteString.utf8.count <= 2048, url.absoluteString.asHTTPS != nil,
              url.port == nil, url.fragment == nil, url.standardized == url,
              let name = url.host?.lowercased(), CatalogRule.publicHost(name),
              !url.pathComponents.contains("..") else { return nil }
        if id == Self.portraits.id {
            return name == host && url.path.hasPrefix("/gfriends/gfriends/master/Content/") ? url : nil
        }
        let base = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if name == base || name.hasSuffix("." + base) { return url }
        switch id {
        case "JAV321","FANZA","JavBus","JAVFREE":
            return ["pics.dmm.co.jp","pics.dmm.com","awsimgsrc.dmm.co.jp"].contains(name) ? url : nil
        case "FC2","FC2DB","FC2PPVDB","fc2hub":
            return name.hasSuffix(".fc2.com") || name.hasSuffix(".fc2content.net") ? url : nil
        case "MGS": return name.hasSuffix(".mgstage.com") || name.hasSuffix(".mgstage.jp") ? url : nil
        default: return nil
        }
    }

    func decode(_ row: JSON) -> Metadata? {
        guard row["provider"].text == id, let key = row["id"].text.nonempty, key.isIdentifier, key.count <= 120,
              let code = row["number"].text.trimmed.nonempty, let title = row["title"].text.trimmed.nonempty else { return nil }
        let covers = ["big_cover_url","cover_url","big_thumb_url","thumb_url"]
            .compactMap { row[$0].url.flatMap(image) }.unique { $0 }
        let stills = row["preview_images"].list.prefix(24).compactMap { $0.url.flatMap(image) }.unique { $0 }
        let names = row["actors"].list.prefix(60).compactMap { $0.text.trimmed.nonempty }.unique { $0 }
        let credits = names.map { Person(id: "local-actor-" + $0, name: $0) }
        let year = Int(row["release_date"].text.prefix(4))
        return Metadata(provider: .embedded, key: id + "/" + key, title: String(title.prefix(240)),
                        year: year.flatMap { (1888...3000).contains($0) ? $0 : nil }, summary: row["summary"].text.nonempty,
                        category: .restricted, rating: row["score"].number, minutes: row["runtime"].integer,
                        genres: row["genres"].list.prefix(48).compactMap { $0.text.nonempty }, cast: credits,
                        directors: [row["director"].text.nonempty].compactMap { $0 }, posters: covers, stills: stills, code: code)
    }
}

struct EmbeddedProviders: Sendable {
    let keys: ServiceKeys
    static var linked: Bool {
        #if canImport(CMetaTube)
        true
        #else
        false
        #endif
    }
    private var movies: [LocalSource] {
        guard Self.linked, keys.adultEnabled else { return [] }
        return LocalSource.movies.filter { keys.enabledRules.contains($0.consentKey) }
    }
    var available: Bool { !movies.isEmpty }

    func search(_ title: String, exact: Bool, year: Int?, budget provided: MetadataBudget? = nil) async throws -> [Metadata] {
        guard available else { throw PikError.denied }
        let budget = provided ?? MetadataBudget(keys: keys)
        return try await MetadataSearch.sites(movies, parallel: keys.querySitesTogether,
                                              exact: exact, title: title, year: year) { source in
            let reply = try await budget.perform(.site(source.host)) {
                try await Self.request("search", source.id, title)
            }
            return reply.list.prefix(40).compactMap(source.decode)
        }
    }

    func detail(_ provider: String, key: String) async throws -> Metadata? {
        guard let source = movies.first(where: { $0.id == provider }), key.isIdentifier else { throw PikError.denied }
        return source.decode(try await Self.request("details", provider, key))
    }

    func portrait(_ person: Person) async throws -> URL? {
        let source = LocalSource.portraits
        guard Self.linked, keys.adultEnabled, keys.enabledRules.contains(source.consentKey),
              person.id == "local-actor-" + person.name, person.name.count <= 120 else { return nil }
        let values = try await Self.request("actor", source.id, person.name)
        return values.list.lazy.compactMap { $0.url.flatMap(source.image) }.first
    }

    #if canImport(CMetaTube)
    private final class RequestState: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        var active: Bool { lock.withLock { !cancelled } }
    }

    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .utility
        return queue
    }()
    #endif

    static func registry() async throws -> [String: String] {
        try await request("catalog", "", "").members.mapValues(\.text)
    }

    private static func request(_ operation: String, _ provider: String, _ value: String) async throws -> JSON {
        #if canImport(CMetaTube)
        try Task.checkCancellation()
        guard value.utf16.count <= 240, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw PikError.invalidInput }
        let request: JSON = ["operation": JSON(operation), "provider": JSON(provider), "value": JSON(value)]
        let data = try request.encoded()
        guard data.count <= 4096 else { throw PikError.oversized }
        let state = RequestState()
        let answer: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.addOperation {
                    guard state.active else { continuation.resume(throwing: CancellationError()); return }
                    var payload = data
                    let bytes = payload.withUnsafeMutableBytes { input in
                        queryMetadata(input.bindMemory(to: CChar.self).baseAddress, Int32(input.count))
                    }
                    guard let bytes else { continuation.resume(throwing: PikError.unavailable); return }
                    defer { free(bytes) }
                    let length = strnlen(bytes, 524289)
                    guard length <= 524288 else { continuation.resume(throwing: PikError.oversized); return }
                    continuation.resume(returning: Data(bytes: bytes, count: length))
                }
            }
        } onCancel: { state.cancel() }
        try Task.checkCancellation()
        let reply = try JSON(data: answer)
        if reply["missing"] == true { return .null }
        guard let data = reply.members["data"] else { throw PikError.unavailable }
        return data
        #else
        throw PikError.unavailable
        #endif
    }
}
#endif
