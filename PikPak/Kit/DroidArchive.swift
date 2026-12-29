#if !arch(wasm32)
import Foundation

/// Read-only adapter for pikpak-droid's SyncVault and PersonalDocument v1.
/// The chosen files are read directly. Pending transactions and history
/// folders are not published, recovered or mutated by the iOS client.
struct DroidArchive: Sendable {
    private let storage: BackupFolder
    init(drive: any BackupDrive) { storage = BackupFolder(drive: drive) }

    private func locate() async throws -> (String, VaultHeader)? {
        guard let root = try await storage.folder(".pikpak-droid", parent: "") else { return nil }
        guard let header = try await storage.unique("sync.json", parent: root, folder: false) else {
            let listing = try await storage.drive.files(.folder(root))
            if listing.isEmpty { return nil }
            guard !listing.contains(where: { $0.name == "credentials" || $0.name == "key.json" }) else { throw PikError.damaged }
            return (root, try VaultHeader.new(password: nil))
        }
        return (root, try VaultHeader.decode(await storage.drive.read(header, limit: 4096)))
    }

    func mode() async throws -> VaultMode {
        try await locate()?.1.mode ?? .absent
    }

    private func plain(_ file: CloudItem, scope: String, master: Data?, limit: Int) async throws -> Data {
        let bytes = try await storage.drive.read(file, limit: limit * 2 + 512)
        try Task.checkCancellation()
        let result: Data
        if let master {
            let envelope = try JSON(data: bytes)
            guard envelope["version"] == 1,
                  let sealed = Data(base64Encoded: envelope["ciphertext"].text) else { throw PikError.malformed }
            let key = Digest.mac(Data(("encryption-v1/" + scope).utf8), key: master)
            let purpose = "pikpak-sync-v1/" + String(file.name.dropLast(5))
            result = try BackupCrypto.open(sealed, key: key, purpose: purpose)
        } else { result = bytes }
        guard result.count <= limit else { throw PikError.oversized }
        return result
    }

    func pull(expected: VaultMode, password: String?, selected: Set<SyncArea>) async throws -> DroidData {
        guard let (root, header) = try await locate(), header.mode == expected else { throw PikError.stale }
        let master = try header.open(password: password)
        var result = DroidData()
        var remaining = 56 << 20
        var targets = [String: Set<String>]()
        if selected.contains(.drive) { targets["drive"] = ["file-annotations","folder-covers"] }
        if selected.contains(.library) {
            targets["media-library"] = ["roots","screen-bindings","tmdb-matches","tmdb-artwork","categories","metatube-matches","collection"]
            targets["settings", default: []].formUnion(["matching", "providers"])
        }
        if selected.contains(.playback) { targets["playback"] = ["marks","skips","danmaku-seasons","danmaku-offsets"] }
        if selected.contains(.settings) {
            targets["settings", default: []].formUnion(["appearance","video","danmaku","subtitles","library","cache","device","schedule","language","providers"])
        }
        if selected.contains(.services) { targets["connections"] = ["services"] }
        for (directory, files) in targets {
            guard let parent = try await storage.folder(directory, parent: root) else { continue }
            let contents = try await storage.drive.files(.folder(parent))
            for name in files {
                let matches = contents.filter { $0.name == name + ".json" }
                if matches.isEmpty {
                    if contents.contains(where: { $0.name.hasPrefix(".pending--" + name + "--") }) { throw PikError.stale }
                    continue
                }
                guard matches.count == 1, let file = matches.first, !file.folder, file.parent == parent else { throw PikError.duplicate }
                let bytes = try await plain(file, scope: "personal", master: master, limit: 8 << 20)
                remaining -= bytes.count
                guard remaining >= 0 else { throw PikError.oversized }
                let data = try JSON(data: bytes)
                guard data["schemaVersion"] == 1, case .object(let records) = data["records"],
                      case .array(let removed) = data["deleted"], removed.allSatisfy({ records[$0.text] == nil && !$0.text.isEmpty }),
                      records.values.allSatisfy({ if case .object = $0 { return true }; return false }) else { throw PikError.malformed }
                result.groups[directory + "/" + name] = records
            }
        }
        if selected.contains(.sources),
           let library = try await storage.folder("media-library", parent: root),
           let folder = try await storage.folder("sources", parent: library) {
            for kind in ["builtin", "custom"] {
                guard let directory = try await storage.folder(kind, parent: folder) else { continue }
                let files = try await storage.drive.files(.folder(directory)).filter {
                    !$0.folder && $0.parent == directory && $0.name.captures(#"^[a-z][a-z0-9_-]{0,31}\.json$"#) != nil
                }
                guard files.count <= 256 else { throw PikError.oversized }
                for file in files {
                    let bytes = try await plain(file, scope: "sources", master: master, limit: 64 << 10)
                    remaining -= bytes.count
                    guard remaining >= 0, let text = String(data: bytes, encoding: .utf8) else { throw PikError.malformed }
                    guard let parsed = try? CatalogRule(text), parsed.id + ".json" == file.name else {
                        result.notImported += 1
                        continue
                    }
                    result.rules[parsed.id] = text
                }
            }
        }
        return result
    }
}

struct DroidData: Sendable {
    private static let categories: [String: Shelf] = ["Films": .film, "Series": .series, "Anime": .anime, "Variety": .variety,
                                      "Concerts": .concert, "Documentaries": .documentary, "Nsfw": .restricted, "Unclassified": .unknown]

    var groups = [String: [String: JSON]]()
    var rules = [String: String]()
    var notImported = 0

    subscript(_ key: String) -> [String: JSON] { groups[key] ?? [:] }

    // Android JSONArray uses compact UTF-8, then the store uses URL-safe
    // Base64 without padding. The lookup is restricted to known drive IDs.
    static func key(_ parts: [String]) -> String {
        Digest.sha256(Data(JSON(parts).serialized.utf8)).urlBase64
    }

    func plan(for current: SyncContent, chosen: Set<SyncArea>, index: DriveIndex?, known: [CloudItem]) throws -> DroidPlan {
        var updated = current
        var skipped = notImported
        if chosen.contains(.drive) { try importDrive(&updated.state) }
        let unindexed = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var files = index?.snapshot.rows ?? [:]
        files.merge(unindexed, uniquingKeysWith: { a, _ in a })
        if chosen.contains(.library) { try importLibrary(&updated.state, files: files, skipped: &skipped) }
        if chosen.contains(.settings) { importSettings(&updated.state.settings) }
        if chosen.contains(.services) { try importKeys(&updated.keys) }
        if chosen.contains(.sources) {
            var custom = [String: String]()
            for raw in updated.state.localRules { custom[try CatalogRule(raw).id] = raw }
            custom.merge(rules, uniquingKeysWith: { _, new in new })
            updated.state.localRules = custom.sorted { $0.key < $1.key }.map(\.value)
        }
        if chosen.contains(.playback) {
            try importPlayback(&updated, files: files, index: index, skipped: &skipped)
        }
        var plan = DroidPlan(skipped: skipped)
        if chosen.contains(.settings) { plan.deviceReview = deviceReview }
        for area in chosen {
            let before = try current.export(area)
            let after = try updated.export(area)
            let delta = after.records.filter { before.records[$0.key] != $0.value }
            if !delta.isEmpty {
                plan.changes[area] = SyncDocument(records: delta)
                plan.starting[area] = before
            }
        }
        // Validate the complete proposed import, including typed settings,
        // before showing a confirmation view or touching account data.
        _ = try plan.applying(to: current)
        return plan
    }

    private func importDrive(_ state: inout AccountState) throws {
        for (id, record) in self["drive/file-annotations"] {
            guard id.isIdentifier, case .string(let note) = record["note"], note.utf16.count <= 1200 else { throw PikError.malformed }
            var entry = state.annotations[id] ?? Annotation()
            let color = Annotation.Mark(rawValue: record["label"].text.lowercased())
            if record["label"] != .null && color == nil { throw PikError.malformed }
            guard entry.note != note || entry.color != color else { continue }
            entry.note = note
            entry.color = color
            entry.modified = Date()
            state.annotations[id] = entry
        }
        for (folder, value) in self["drive/folder-covers"] {
            let pictures = value["items"].list.map { $0["id"].text }
            guard folder.isIdentifier, (1...Annotation.maximumCoverIDs).contains(pictures.count),
                  Set(pictures).count == pictures.count, !pictures.contains(folder),
                  pictures.allSatisfy(\.isIdentifier) else { throw PikError.malformed }
            var entry = state.annotations[folder] ?? Annotation()
            if entry.coverIDs != pictures {
                entry.coverIDs = pictures
                entry.modified = Date()
                state.annotations[folder] = entry
            }
        }
    }

    private func importLibrary(_ state: inout AccountState, files: [String: CloudItem], skipped: inout Int) throws {
        var library = state.library
        // Android has one MetaTube entry for both local execution and its remote server.
        // Keep the route without importing on-device consents or enabling requests.
        let remote = self["settings/providers"]["remote"]?["value"].flag
        let tube: [MetadataProvider] = remote == false ? [.embedded, .rules] : [.metaTube]
        let options: [String: [MetadataProvider]] = ["tmdb": [.tmdb], "metatube": tube, "theporndb": [.pornDB]]
        for (key, record) in self["media-library/roots"] {
            let id = key == "root" ? "" : String(key.dropFirst(7))
            guard key == "root" || (key.hasPrefix("folder:") && id.isIdentifier) else { throw PikError.malformed }
            let root = id.isEmpty ? CloudItem.root :
                CloudItem(id: id, name: try record["name"].required(), parent: files[id]?.parent ?? "", folder: true)
            library.roots.removeAll { $0.id == id }
            library.roots.append(root)
            let metadata = record["metadata"]
            let legacy: [String: [String]] = ["TmdbOnly": ["tmdb"], "MetaTubeOnly": ["metatube"],
                                               "TmdbFirst": ["tmdb", "metatube"], "MetaTubeFirst": ["metatube", "tmdb"]]
            let keys = metadata["sources"] == .null ? legacy[metadata["order"].text] ?? ["tmdb"] : metadata["sources"].list.map(\.text)
            let providers = keys.flatMap { options[$0] ?? [] }.unique { $0 }
            let restricted = !keys.isEmpty && keys.allSatisfy { $0 == "metatube" || $0 == "theporndb" }
            let excluded = Set(record["excluded"].list.map(\.text))
            guard excluded.allSatisfy(\.isIdentifier), !excluded.contains(id) else { throw PikError.malformed }
            library.policies[id] = FolderPolicy(providers: providers, excluded: excluded, category: restricted ? .restricted : nil,
                                                automatic: metadata["automatic"].flag ?? false)
        }
        for (id, row) in self["media-library/screen-bindings"] {
            guard id.isIdentifier else { throw PikError.malformed }
            func assignment(_ item: JSON) throws -> VersionIdentity {
                guard let title = item["title"].text.trimmed.nonempty, title.count <= 1024 else { throw PikError.malformed }
                for field in ["year", "season", "episode", "last"] {
                    if item[field] != .null && item[field].integer == nil { throw PikError.malformed }
                }
                let episode = item["episode"].integer
                let fallback: PartKind = episode == nil ? .film : .episode
                guard let kind = PartKind(rawValue: item["kind"].text.nonempty ?? fallback.rawValue) else { throw PikError.malformed }
                let result = VersionIdentity(title: title, year: item["year"].integer, kind: kind, season: item["season"].integer,
                                             episode: episode, last: item["last"].integer,
                                             partition: item["partition"].text.nonempty ?? "directory:" + (files[id]?.parent ?? ""))
                guard result.valid else { throw PikError.malformed }
                return result
            }
            var entry = library.corrections[id] ?? LibraryBinding()
            let current = try assignment(row)
            entry.identity = current
            entry.personal = nil
            if row["local"] != .null {
                let data = row["local"]
                let previous = row["previous"]
                guard previous["previous"] == .null, previous["local"] == .null,
                      let category = Self.categories[data["category"].text], case .string(let title) = data["title"],
                      data["year"].text.trimmed.isEmpty || data["year"].integer != nil else { throw PikError.malformed }
                let details = PersonalDescription(title: title.trimmed, year: data["year"].integer, category: category,
                    people: PersonalDescription.names(data["cast"].text), genres: PersonalDescription.names(data["tags"].text),
                    summary: data["summary"].text.trimmed, previous: previous == .null ? nil : try assignment(previous))
                entry.personal = details
                guard entry.consistentDescription else { throw PikError.malformed }
            } else if row["previous"] != .null { throw PikError.malformed }
            library.corrections[id] = entry
        }
        let kinds = Self.categories
        if let item = self["media-library/collection"]["custom"] {
            let kind = item["kind"].text
            let category = kinds[kind]
            let watch = WatchCondition.allCases.first { $0.rawValue.lowercased() == item["watch"].text.lowercased() }
            let color = Annotation.Mark(rawValue: item["color"].text.lowercased())
            guard (category != nil || kind == "All"), let watch, color != nil || item["color"] == .null else { throw PikError.malformed }
            let rule = ShelfRule(id: "droid-custom", title: String(item["title"].text.trimmed.prefix(60)),
                                 category: category, color: color, watch: watch, days: item["days"].integer)
            guard rule.isValid else { throw PikError.malformed }
            library.upsert(rule)
        }
        for (id, record) in self["media-library/tmdb-matches"] {
            guard id.isIdentifier, let number = record["id"].integer, number > 0,
                  ["Movie", "Tv"].contains(record["kind"].text) else { throw PikError.malformed }
            let tv = record["kind"].text == "Tv"
            let prefix = tv ? "tv" : "movie"
            let key = prefix + ":\(number)"
            let category = kinds[self["media-library/categories"][key]?["value"].text ?? ""]
            var entry = library.corrections[id] ?? LibraryBinding()
            let title = entry.title ?? entry.identity?.title ?? files[id].map { ScreenTitle.parse($0).title }?.nonempty ?? key
            if let artwork = self["media-library/tmdb-artwork"][key] {
                func image(_ field: String, width: String) -> URL? {
                    let path = artwork[field]["path"].text
                    guard !path.contains(".."), path.utf8.count <= 180,
                          path.captures(#"^/[A-Za-z0-9._-]+\.(?:jpg|png|webp)$"#) != nil else { return nil }
                    return URL(string: "https://image.tmdb.org/t/p/" + width + path)
                }
                entry.poster = image("poster", width: "w500")
                let type = artwork["hero"]["type"].text
                if type == "Backdrop" || type == "Poster" {
                    entry.backdrop = image("hero", width: type == "Backdrop" ? "w1280" : "w500")
                }
            }
            let media = Metadata(provider: .tmdb, key: prefix + "/\(number)", title: title, category: category ?? (tv ? .series : .film), series: tv)
            library.metadata[media.id] = library.metadata[media.id] ?? media
            entry.match = media.id
            if let category { entry.category = category }
            library.corrections[id] = entry
        }
        for (id, row) in self["settings/matching"] where id.isIdentifier {
            if let value = row["value"].flag { library.corrections[id, default: LibraryBinding()].skipped = value }
        }
        let meta = self["media-library/metatube-matches"]
        if !meta.isEmpty {
            var found = Set<String>()
            for id in files.keys {
                let hash = Self.key([id])
                guard let row = meta[hash] else { continue }
                found.insert(hash)
                var entry = library.corrections[id] ?? LibraryBinding()
                if row["skipAutomatic"].flag == true { entry.skipped = true }
                else {
                    let provider = try row["provider"].required()
                    let identity = try row["id"].required()
                    let number = try row["number"].required()
                    guard provider.isIdentifier, provider.count <= 32, identity.isIdentifier, identity.count <= 120,
                          number.captures(#"^[\p{L}\p{N}._+() -]{1,80}$"#) != nil else { throw PikError.malformed }
                    let kind: MetadataProvider
                    let origin: String
                    if row["local"].flag == true {
                        if provider.hasPrefix("Go_") {
                            kind = .embedded
                            origin = String(provider.dropFirst(3))
                            guard origin.isIdentifier else { throw PikError.malformed }
                        } else {
                            kind = .rules
                            let names = ["JAV321": "jav321", "JavBus": "javbus", "MissAV": "missav"]
                            origin = names[provider] ?? provider
                            guard origin.captures(#"^[a-z][a-z0-9_-]{0,31}$"#, options: []) != nil else {
                                skipped += 1
                                continue
                            }
                        }
                    } else {
                        kind = .metaTube
                        origin = provider
                    }
                    let media = Metadata(provider: kind, key: origin + "/" + identity, title: number, category: .restricted, code: number)
                    library.metadata[media.id] = library.metadata[media.id] ?? media
                    entry.match = media.id
                    entry.category = .restricted
                }
                library.corrections[id] = entry
            }
            skipped += meta.count - found.count
        }
        state.library = library
    }
    private func importSettings(_ prefs: inout AppPreferences) {
        let appearance = self["settings/appearance"].mapValues { $0["value"] }
        if let theme = DisplayMode(rawValue: appearance["theme"]?.text.lowercased() ?? "") { prefs.appearance = theme }
        if let view = appearance["drive_view"] { prefs.grid = view.text == "Icons" }
        if let enabled = appearance["thumbnails"]?.flag { prefs.covers = enabled }
        if let enabled = self["settings/cache"]["folder_stats"]?["value"].flag { prefs.browsing.folderStats = enabled }
        if let selection = appearance["drawer_quotas"], case .array(let values) = selection {
            let keys = Set(values.map(\.text))
            if keys.isEmpty || QuotaKind.allCases.contains(where: { keys.contains($0.rawValue) }) {
                prefs.browsing.quotas = QuotaKind.allCases.filter { keys.contains($0.rawValue) }
            }
        }
        if let detail = appearance["drawer_quota_density"] { prefs.browsing.detailed = detail.text == "Detailed" }
        if let home = appearance["startup_page"] { prefs.startTab = home.text == "Library" ? 1 : 0 }
        if let order = appearance["drive_sort"] {
            let types: [String: FileOrder] = ["Name": .name, "Size": .size, "Kind": .kind, "Recent": .modified, "Created": .created]
            prefs.order = types[order.text] ?? .name
        }
        if let descending = appearance["drive_descending"]?.flag { prefs.descending = descending }
        if let group = appearance["drive_group"] {
            let types: [String: FileGrouping] = ["None": .none, "Kind": .kind, "Size": .size]
            prefs.grouping = types[group.text] ?? .date
        }
        let video = self["settings/video"].mapValues { $0["value"] }
        if let quality = video["playback_default_quality"]?.text {
            let height = quality == "original" ? 0 : Int(quality.lowercased().replacingOccurrences(of: "p", with: ""))
            if let height, MediaSource.resolutions.contains(height) { prefs.quality = height }
        }
        if let rate = video["playback_rate_display"]?.text { prefs.speedDisplay = rate == "Always" ? .always : rate == "Off" ? .never : .automatic }
        if let mode = video["video_processing_mode"]?.text {
            switch mode {
            case "Animation": prefs.filter = .animation
            case "Cinema": prefs.filter = .natural
            case "Auto", "Balanced":
                // In the Android client the stored preset has no effect
                // until the user assigns at least one processing target.
                prefs.filter = video.keys.contains(where: { $0.hasPrefix("video_output.") }) ? .automatic : .off
            case "PowerSave", "Efficient": prefs.filter = .economy
            default: prefs.filter = .off
            }
        }
        for key in video.keys.sorted() where key.hasPrefix("video_output.") {
            let value = String(key.dropFirst("video_output.".count))
            guard let edge = VideoResolution.key(value).flatMap(Int.init),
                  let target = VideoResolution.restored(video[key]?.text ?? "") else { continue }
            prefs.setVideoRoute(for: edge, to: target)
        }
        if let count = video["video_frame_multiplier"]?.integer { prefs.interpolation = count }
        if let sharpen = video["video_sharpen"]?.flag { prefs.sharpening = sharpen ? 1 : 0 }
        let comments = self["settings/danmaku"].mapValues { $0["value"] }
        if !comments.isEmpty {
            var visibility = prefs.visibility
            if let enabled = comments["scrolling"]?.flag { visibility.scrolling = enabled }
            if let enabled = comments["top"]?.flag { visibility.top = enabled }
            if let enabled = comments["bottom"]?.flag { visibility.bottom = enabled }
            if visibility != prefs.visibility { prefs.visibility = visibility }
        }
        if let size = comments["font_size"]?.number { prefs.danmakuSize = size }
        if let opacity = comments["opacity"]?.number { prefs.danmakuOpacity = opacity / 100 }
        if let area = comments["area"]?.number { prefs.danmakuCoverage = area / 100 }
        if let speed = comments["scroll_seconds"]?.number { prefs.danmakuSeconds = speed }
        if let row = self["settings/subtitles"]["defaults"] {
            var options = prefs.captions
            if let value = CaptionLanguage(rawValue: row["language"].text) { options.language = value }
            if let value = CaptionEncoding(rawValue: row["encoding"].text) { options.encoding = value }
            if let value = CaptionPosition(rawValue: row["placement"].text) { options.placement = value }
            if let value = CaptionTreatment(rawValue: row["style"].text) { options.style = value }
            if let value = row["delay"].number { options.delay = value / 1000 }
            if let value = row["secondDelay"].number { options.secondDelay = value / 1000 }
            if let value = row["size"].number { prefs.subtitlesSize = value / 100 * 21 }
            prefs.captions = options
        }
        if let excluded = self["settings/library"]["library_excluded_categories"]?["value"],
           case .array(let entries) = excluded {
            let hidden = Set(entries.compactMap { Self.categories[$0.text] })
            if entries.isEmpty || !hidden.isEmpty {
                prefs.browsing.hiddenCategories = hidden.isEmpty ? nil : Shelf.allCases.filter(hidden.contains)
            }
        }
        if let language = self["settings/library"]["tmdb_metadata_language"]?["value"].text,
           ["zh-CN","zh-TW","ja-JP","en-US","ko-KR"].contains(language) { prefs.libraryLanguage = language }
        prefs.validate()
    }

    private func importKeys(_ keys: inout ServiceKeys) throws {
        let rows = self["connections/services"]
        if let server = rows["metatube"] {
            keys.metaTube = try server["endpoint"].required()
            keys.metaTubeToken = server["token"].text
        }
        if let tmdb = rows["tmdb"] { keys.tmdb = try tmdb["value"].required() }
        if let pornDB = rows["theporndb"] { keys.pornDBToken = try pornDB["value"].required() }
        if let comments = rows["danmaku"] { keys.danmaku = try comments["value"].required() }
    }

    private func importPlayback(_ content: inout SyncContent, files: [String: CloudItem],
                                index: DriveIndex?, skipped: inout Int) throws {
        var marks = self["playback/marks"]
        var offsets = self["playback/danmaku-offsets"]
        let series = self["playback/danmaku-seasons"]
        let skips = self["playback/skips"]
        let bindings = self["media-library/screen-bindings"]
        var usedSeasons = Set<String>()
        var usedSkips = Set<String>()
        let catalog = try index.map { try Catalog.build($0, preferences: content.state.library) }
        let endpoint = content.keys.danmaku.trimmed
        var identities = ["dandanplay"]
        if !endpoint.isEmpty {
            let base = endpoint.hasSuffix("/") ? String(endpoint.dropLast()) : endpoint
            identities = [Self.key(["danmaku-service",base]), Self.key(["danmaku-service",base + "/"])]
        }
        for (id, file) in files where file.kind.playable {
            try Task.checkCancellation()
            if let record = marks.removeValue(forKey: Self.key(["cloud:" + id])) {
                let values = try record["points"].requireList()
                guard values.count <= 64 else { throw PikError.malformed }
                for point in values {
                    guard let ms = point.size, ms < 1_000_000_000_000 else { throw PikError.malformed }
                    let seconds = Double(ms) / 1000
                    if !(content.state.notes.bookmarks[id] ?? []).contains(where: { abs($0.seconds - seconds) < 0.25 }) {
                        content.state.notes.record(id, title: "", at: seconds)
                    }
                }
                if let a = record["a"].size, let b = record["b"].size {
                    let range = RepeatRange(start: Double(a)/1000, end: Double(b)/1000)
                    if range.valid { content.state.notes.loops[id] = range } else { skipped += 1 }
                } else if record["a"] != .null || record["b"] != .null { skipped += 1 }
            }
            for service in identities where !offsets.isEmpty {
                if let offset = offsets.removeValue(forKey: Self.key(["offset", service, id]))?["milliseconds"].integer {
                    guard (-60_000...60_000).contains(offset) else { throw PikError.malformed }
                    content.state.notes.commentDelay[id] = Double(offset)/1000
                }
            }
            guard !series.isEmpty || !skips.isEmpty, file.kind == .video else { continue }
            let binding = bindings[id] ?? [:]
            let parsed = ScreenTitle.parse(file, parents: index?.path(file) ?? [])
            let title = binding["title"].text.nonempty ?? parsed.title
            let normalized = title.precomposedStringWithCompatibilityMapping.lowercased()
                .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression).trimmed
            let year = binding["year"].integer ?? parsed.year
            let season = binding["season"].integer ?? parsed.season
            let episode = binding["episode"].integer ?? parsed.episode
            let partition = binding["partition"].text.nonempty ?? ("directory:" + file.parent)
            let hash = Self.key([normalized, year.map(String.init) ?? "", partition])
            if let rule = skips[hash] {
                func interval(_ entry: JSON) throws -> RepeatRange? {
                    if entry == .null { return nil }
                    guard let a = entry["start"].size, let b = entry["end"].size, b <= 86_400_000 else { throw PikError.malformed }
                    let range = RepeatRange(start: Double(a)/1000, end: Double(b)/1000)
                    guard range.valid else { throw PikError.malformed }
                    return range
                }
                let key = catalog?.work(for: id)?.id ?? id
                content.state.notes.skip[key] = try SkipRule(opening: interval(rule["intro"]), ending: interval(rule["outro"]))
                usedSkips.insert(hash)
            }
            guard let episode else { continue }
            let kind = binding["kind"].text.nonempty ?? (parsed.special ? "Special" : "Episode")
            for service in identities {
                let key = Self.key(["season", service, hash, season.map(String.init) ?? ""])
                if let episodeID = series[key]?["episodes"]["\(kind):\(episode)"].integer, episodeID > 0 {
                    content.state.notes.commentEpisodes[id] = String(episodeID)
                    usedSeasons.insert(key)
                }
            }
        }
        skipped += marks.count + offsets.count + series.count - usedSeasons.count + skips.count - usedSkips.count
    }
}

struct DroidPlan: Sendable {
    var skipped: Int
    var deviceReview = [DroidDeviceReview]()
    var changes = [SyncArea: SyncDocument]()
    var starting = [SyncArea: SyncDocument]()
    var count: Int { changes.values.reduce(0) { $0 + $1.records.count } }

    func applying(to live: SyncContent) throws -> SyncContent {
        var result = live
        for area in SyncArea.allCases {
            guard let delta = changes[area], let initial = starting[area] else { continue }
            let current = try live.export(area)
            for id in delta.records.keys where initial.records[id] != current.records[id] {
                throw PikError.stale
            }
            try result.replace(area, with: current.overlay(delta))
        }
        return result
    }
}
#endif
