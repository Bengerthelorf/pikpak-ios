import Foundation

enum SyncArea: String, CaseIterable, Sendable, Identifiable {
    case drive, library, playback, settings, sources, services
    var id: Self { self }
    var title: String {
        switch self {
        case .drive: L("文件备注与封面")
        case .library: L("影视库与配对")
        case .playback: L("书签、字幕与弹幕")
        case .settings: L("应用设置")
        case .sources: L("自定义资料规则")
        case .services: L("服务地址与令牌")
        }
    }
    var symbol: String {
        switch self {
        case .drive: "folder"
        case .library: "film"
        case .playback: "bookmark"
        case .settings: "gearshape"
        case .sources: "doc.text"
        case .services: "key"
        }
    }
}

struct SyncConfiguration: Equatable, Sendable {
    var selected: Set<SyncArea> = [.drive, .library, .playback, .settings, .sources]
    var automatic = false
    var lastSync: Date?
    var lastConflicts = 0
}

#if !arch(wasm32)
struct SyncDocument: Codable, Equatable, Sendable {
    typealias Ledger = [String: String]
    var records: [String: JSON] = [:]
    var deleted = Set<String>()
    var empty: Bool { records.isEmpty && deleted.isEmpty }
    var keys: Set<String> { Set(records.keys).union(deleted) }

    func validate() throws {
        guard records.count + deleted.count <= 150_000, deleted.isDisjoint(with: records.keys),
              keys.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 4096 &&
                  !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }),
              !records.values.contains(.null) else { throw PikError.malformed }
    }

    func ledger(key: Data?) throws -> Ledger {
        var map = Dictionary(uniqueKeysWithValues: deleted.map { ($0, "-") })
        for (id, value) in records {
            let bytes = try value.encoded()
            if let key { map[id] = Digest.mac(bytes, key: key).hex }
            else { map[id] = Digest.sha256(bytes).hex }
        }
        return map
    }

    mutating func set(_ value: JSON?, for id: String) {
        records[id] = value
        if value == nil { deleted.insert(id) } else { deleted.remove(id) }
    }

    /// The user may still be editing while the network operation is in flight.
    /// Reapply those edits on top of the merged document, leaving the server
    /// ledger intact for the next comparison.
    func retainingChanges(from observed: SyncDocument, to current: SyncDocument) -> Self {
        var merged = self
        for id in observed.keys.union(current.keys) where observed.records[id] != current.records[id] {
            merged.set(current.records[id], for: id)
        }
        return merged
    }

    func overlay(_ saved: SyncDocument) -> Self {
        var result = self
        // Restoring a historical copy must never replay a historical deletion.
        for (id, value) in saved.records { result.set(value, for: id) }
        return result
    }
}

struct Reconciliation: Equatable, Sendable {
    var document: SyncDocument
    var conflicts: SyncDocument
    var ledger: SyncDocument.Ledger

    /// Three-way merge. A tombstone distinguishes a deliberate deletion
    /// from a record never seen on this device. The first publisher wins
    /// concurrent edits. The other edit is retained as a recovery copy.
    static func merge(local: SyncDocument, cloud: SyncDocument, base: SyncDocument.Ledger, key: Data?) throws -> Self {
        try local.validate()
        try cloud.validate()
        let localIDs = try local.ledger(key: key)
        let cloudIDs = try cloud.ledger(key: key)
        var result = cloud
        var conflicts = SyncDocument()
        for id in Set(base.keys).union(local.keys).union(cloud.keys) {
            let a = localIDs[id] ?? "-"
            let b = cloudIDs[id] ?? "-"
            if a == b {
                if a == "-" && (base[id] != nil || local.deleted.contains(id)) { result.set(nil, for: id) }
                continue
            }
            let original = base[id]
            if let original {
                if original == a { continue }
                if original == b { result.set(local.records[id], for: id) }
                else { conflicts.set(local.records[id], for: id) }
            } else if cloudIDs[id] == nil {
                result.set(local.records[id], for: id)
            } else if local.records[id] != nil || local.deleted.contains(id) {
                conflicts.set(local.records[id], for: id)
            }
        }
        return Self(document: result, conflicts: conflicts, ledger: try result.ledger(key: key))
    }
}

extension JSON {
    static func wrap<T: Encodable>(_ value: T) throws -> JSON {
        try JSON(data: JSONEncoder().encode(value))
    }
    func unpack<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(type, from: encoded())
    }
}

struct SyncContent: Equatable, Sendable {
    var state: AccountState
    var keys: ServiceKeys

    private static let localSettings: Set<String> = ["privacyCover", "automaticMatches", "loadDanmaku", "lastCollection", "localBackgroundAudio", "localLibraryPrivacy"]
    private static let services: Set<String> = ["tmdb", "metaTube", "metaTubeToken", "pornDBToken", "danmaku", "appID", "appSecret"]

    /// Signed CDN locations, cookies, playback history and opt-in switches
    /// stay on the device. Settings are split by key so unrelated edits merge.
    func export(_ area: SyncArea) throws -> SyncDocument {
        var result = SyncDocument()
        switch area {
        case .drive:
            for (id, entry) in state.annotations where !entry.empty { result.records[id] = try JSON.wrap(entry) }
        case .settings:
            let prefs = try JSON.wrap(state.settings).members
            result.records = prefs.filter { !Self.localSettings.contains($0.key) && $0.value != .null }
        case .services:
            // Store endpoint and credential together so two simultaneous
            // edits can never pair a secret with a different server.
            let fields = try JSON.wrap(keys).members.filter { Self.services.contains($0.key) }
            if fields.contains(where: { !$0.value.text.isEmpty }) { result.records["connections"] = .object(fields) }
        case .sources:
            for raw in state.localRules {
                let rule = try CatalogRule(raw)
                result.records[rule.id] = JSON(raw)
            }
        case .playback:
            let notes = try JSON.wrap(state.notes)
            for (group, map) in notes.members {
                for (id, entry) in map.members { result.records[group + "/" + id] = entry }
            }
        case .library:
            let library = state.library
            for root in library.roots {
                let stored = CloudItem(id: root.id, name: root.name, parent: root.parent, folder: true)
                result.records["roots/" + root.id] = try JSON.wrap(stored)
            }
            for (id, policy) in library.policies {
                var value = try JSON.wrap(policy)
                value["excluded"] = JSON(policy.excluded.sorted())
                result.records["policies/" + id] = value
            }
            for (id, binding) in library.corrections {
                var cleaned = binding
                cleaned.poster = Self.publicImage(binding.poster)
                cleaned.backdrop = Self.publicImage(binding.backdrop)
                result.records["corrections/" + id] = try JSON.wrap(cleaned)
            }
            let references = Set(library.corrections.values.compactMap(\.match))
            for (id, record) in library.metadata where references.contains(id) {
                var entry = record
                entry.posters = entry.posters.compactMap(Self.publicImage)
                entry.stills = entry.stills.compactMap(Self.publicImage)
                for index in entry.cast.indices { entry.cast[index].portrait = Self.publicImage(entry.cast[index].portrait) }
                if var facts = entry.facts {
                    for index in facts.crew.indices { facts.crew[index].portrait = Self.publicImage(facts.crew[index].portrait) }
                    entry.facts = facts
                }
                result.records["metadata/" + id] = try JSON.wrap(entry)
            }
            for rule in library.collections ?? [] where rule.isValid {
                result.records["collection/" + rule.id] = try JSON.wrap(rule)
            }
            for id in library.favoriteIDs { result.records["favorites/" + id] = true }
            for (id, season) in library.selectedSeasons { result.records["seasons/" + id] = .int(Int64(season)) }
            for (id, choice) in library.selectedSource { result.records["choice/" + id] = JSON(choice) }
        }
        try result.validate()
        return result
    }

    private static func publicImage(_ url: URL?) -> URL? {
        guard let url, url.query == nil, url.fragment == nil,
              let host = url.host, CatalogRule.publicHost(host) else { return nil }
        return url.absoluteString.asHTTPS
    }

    mutating func replace(_ area: SyncArea, with document: SyncDocument) throws {
        try document.validate()
        let rows = document.records
        switch area {
        case .drive:
            var entries = [String: Annotation]()
            for (id, value) in rows {
                let entry: Annotation = try value.unpack()
                guard id.isIdentifier, entry.note.count <= 8192, entry.coverIDs.count <= Annotation.maximumCoverIDs,
                      Set(entry.coverIDs).count == entry.coverIDs.count, !entry.coverIDs.contains(id),
                      entry.coverIDs.allSatisfy(\.isIdentifier), entry.coverID != nil || entry.additionalCovers == nil,
                      entry.tags.count <= 100, !entry.empty else { throw PikError.malformed }
                entries[id] = entry
            }
            state.annotations = entries
        case .settings:
            var fields = try JSON.wrap(AppPreferences()).members
            let current = try JSON.wrap(state.settings).members
            for field in Self.localSettings { fields[field] = current[field] }
            for (id, value) in rows {
                guard (fields[id] != nil || ["lastCategory", "commentTypes", "captionOptions", "browseOptions", "videoOutputs", "preferredInterface"].contains(id)), !Self.localSettings.contains(id) else { throw PikError.malformed }
                fields[id] = value
            }
            var settings = try JSON.object(fields).unpack(AppPreferences.self)
            settings.validate()
            guard settings.mutedWords.count <= 2000 && settings.mutedWords.allSatisfy({ $0.count <= 200 }) else {
                throw PikError.malformed
            }
            state.settings = settings
        case .services:
            guard rows.keys.allSatisfy({ $0 == "connections" }) else { throw PikError.malformed }
            var copy = try JSON.wrap(keys)
            if let value = rows["connections"] {
                guard case .object = value, Set(value.members.keys) == Self.services else { throw PikError.malformed }
                for (name, item) in value.members {
                    guard case .string(let text) = item, text.utf8.count <= 8192 else { throw PikError.malformed }
                    copy[name] = item
                }
            } else { for name in Self.services { copy[name] = "" } }
            let updated = try copy.unpack(ServiceKeys.self)
            for url in [updated.metaTube, updated.danmaku] where !url.isEmpty {
                guard MetadataServices.resource(url) != nil else { throw PikError.malformed }
            }
            if updated.danmaku != keys.danmaku || updated.appID != keys.appID {
                state.settings.loadDanmaku = false
                state.notes.clearLegacyEpisodes()
            }
            if updated.metaTube != keys.metaTube { state.settings.automaticMatches = false }
            keys = updated
        case .sources:
            state.localRules = try rows.sorted { $0.key < $1.key }.map { id, value in
                guard case .string(let raw) = value, try CatalogRule(raw).id == id else { throw PikError.malformed }
                return raw
            }
        case .playback:
            var maps = try JSON.wrap(PlaybackNotes()).members.mapValues(\.members)
            maps["commentSeasons"] = [:]
            for (name, value) in rows {
                let (group, id) = try Self.identifiers(name)
                guard !id.isEmpty, maps[group] != nil else { throw PikError.malformed }
                maps[group]?[id] = value
            }
            if maps["commentSeasons"]?.isEmpty == true { maps["commentSeasons"] = nil }
            let updated = try JSON.object(maps.mapValues(JSON.object)).unpack(PlaybackNotes.self)
            guard updated.commentEpisodes.values.allSatisfy({ (Int($0) ?? 0) > 0 }),
                  updated.commentSeasons?.values.allSatisfy(\.valid) != false else { throw PikError.malformed }
            for list in updated.bookmarks.values {
                guard list.count <= 4096 && Set(list.map(\.id)).count == list.count,
                      list.allSatisfy({ $0.seconds >= 0 && $0.seconds < 1e9 && $0.name.count <= 500 }) else { throw PikError.malformed }
            }
            for loop in updated.loops.values where !loop.valid || loop.end >= 1e9 { throw PikError.malformed }
            for rule in updated.skip.values {
                guard rule.intro >= 0 && rule.credits >= 0, rule.intervals.allSatisfy({ $0.valid && $0.end < 1e9 }),
                      (rule.opening?.end ?? 0) <= (rule.ending?.start ?? .greatestFiniteMagnitude) else { throw PikError.malformed }
            }
            for offsets in [updated.subtitleDelay, updated.secondDelay, updated.commentDelay] {
                guard offsets.values.allSatisfy({ abs($0) <= 86400 }) else { throw PikError.malformed }
            }
            state.notes = updated
        case .library:
            var library = CatalogPreferences()
            for (name, value) in rows {
                let (group, id) = try Self.identifiers(name)
                switch group {
                case "roots":
                    let item = try value.unpack(CloudItem.self)
                    guard item.id == id, id.isEmpty || id.isIdentifier, item.folder, item.thumbnail == nil,
                          item.parent.isEmpty || item.parent.isIdentifier else { throw PikError.malformed }
                    library.roots.append(item)
                case "policies":
                    let policy = try value.unpack(FolderPolicy.self)
                    guard (id.isEmpty || id.isIdentifier), !policy.providers.contains(.personal), policy.excluded.allSatisfy(\.isIdentifier) else { throw PikError.malformed }
                    library.policies[id] = policy
                case "corrections":
                    let entry = try value.unpack(LibraryBinding.self)
                    guard id.isIdentifier, Self.publicImage(entry.poster) == entry.poster,
                          Self.publicImage(entry.backdrop) == entry.backdrop, entry.identity?.valid != false,
                          entry.consistentDescription else { throw PikError.malformed }
                    library.corrections[id] = entry
                case "metadata":
                    let entry = try value.unpack(Metadata.self)
                    guard entry.id == id, entry.provider != .personal, !entry.title.isEmpty, entry.cast.count <= 2048,
                          (entry.facts?.crew.count ?? 0) <= 40,
                          (entry.facts?.certifications.count ?? 0) <= 50,
                          (entry.facts?.crew ?? []).allSatisfy({ Self.publicImage($0.portrait) == $0.portrait }),
                          (entry.posters + entry.stills + entry.cast.compactMap(\.portrait)).allSatisfy({
                              Self.publicImage($0) == $0
                          }) else { throw PikError.malformed }
                    library.metadata[id] = entry
                case "collection":
                    let rule = try value.unpack(ShelfRule.self)
                    guard rule.id == id, rule.isValid, !ShelfRule.presets.contains(where: { $0.id == id }) else {
                        throw PikError.malformed
                    }
                    library.upsert(rule)
                case "favorites": guard value.flag == true && !id.isEmpty else { throw PikError.malformed }
                    library.favoriteIDs.insert(id)
                case "seasons": library.selectedSeasons[id] = try value.unpack(Int.self)
                case "choice": library.selectedSource[id] = try value.required().validID()
                default: throw PikError.malformed
                }
            }
            library.roots.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            state.library = library
        }
    }

    private static func identifiers(_ name: String) throws -> (String, String) {
        guard let slash = name.firstIndex(of: "/") else { throw PikError.malformed }
        return (String(name[..<slash]), String(name[name.index(after: slash)...]))
    }
}
#endif

#if !arch(wasm32)
extension SyncArea: Codable {}
extension SyncConfiguration: Codable {}
#endif
