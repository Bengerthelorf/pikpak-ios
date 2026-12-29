import Foundation

/// A user description lives with the file assignment, never in the provider
/// cache. Keep the previous assignment exactly once, including "unassigned".
struct PersonalDescription: Equatable, Sendable {
    var title: String
    var year: Int?
    var category: Shelf
    var people: [String]
    var genres: [String]
    var summary: String
    var previous: VersionIdentity?

    static func names(_ input: String) -> [String] {
        input.split { $0 == "," || $0 == "，" || $0 == "、" || $0.isNewline }
            .map { String($0).trimmed }.filter { !$0.isEmpty }.unique { LibraryFacets.key($0) }
    }

    var valid: Bool {
        guard !title.isEmpty, title == title.trimmed, title.count <= 250, title.utf8.count <= 1024,
              title.contains(where: { $0.isLetter || $0.isNumber }),
              !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              year.map({ (1800...2200).contains($0) }) ?? true, summary.utf8.count <= 64 << 10,
              people.count <= 512, genres.count <= 256, previous?.valid != false else { return false }
        for values in [people, genres] {
            guard values.allSatisfy({ !$0.isEmpty && $0 == $0.trimmed && $0.utf8.count <= 512 }),
                  Self.names(values.joined(separator: ",")) == values else { return false }
        }
        return true
    }

    func metadata(key: String, category: Shelf, series: Bool) -> Metadata {
        let cast = people.map { Person(id: "personal/" + LibraryFacets.key($0), name: $0) }
        return Metadata(provider: .personal, key: key, title: title, year: year, summary: summary.nonempty,
                        category: category, series: series, genres: genres, cast: cast)
    }
}

struct PersonalDraft: Equatable, Sendable {
    var title = ""
    var year = ""
    var category = Shelf.film
    var people = ""
    var genres = ""
    var summary = ""

    init() {}

    init(work: Work) {
        title = work.title
        year = work.year.map(String.init) ?? ""
        category = work.category
        people = work.metadata?.cast.map(\.name).joined(separator: "、") ?? ""
        genres = work.genres.joined(separator: "、")
        summary = work.metadata?.summary ?? ""
    }

    var parsed: PersonalDescription? {
        let input = year.trimmed
        if !input.isEmpty && (input.count != 4 || !input.utf8.allSatisfy({ (48...57).contains($0) })) { return nil }
        let value = PersonalDescription(title: title.trimmed, year: Int(input), category: category,
                                        people: PersonalDescription.names(people), genres: PersonalDescription.names(genres),
                                        summary: summary.trimmed)
        return value.valid ? value : nil
    }
}

extension LibraryBinding {
    var consistentDescription: Bool {
        guard let personal else { return true }
        return personal.valid && identity?.valid == true && personal.title == identity?.title && personal.year == identity?.year
    }
}

/// Edit all versions as a single operation. Reject a stale sheet before writing
/// even one file if a sync, scan or another window changed the assignments.
struct PersonalEdit: Identifiable, Sendable {
    let work: Work
    let initial: [String: LibraryBinding]
    var id: String { work.id }
    var replacing: Bool { work.metadata?.provider == .personal }

    init(work: Work, library: CatalogPreferences) {
        self.work = work
        var saved = [String: LibraryBinding]()
        for item in work.parts { saved[item.id] = library.corrections[item.id] ?? LibraryBinding() }
        self.initial = saved
    }

    func apply(_ details: PersonalDescription?, to library: inout CatalogPreferences, catalog: Catalog) throws {
        guard let anchor = work.parts.first, anchor.id.isIdentifier, work.parts.count == initial.count,
              details?.valid != false, details != nil || replacing else { throw PikError.invalidInput }
        guard let current = catalog.work(for: anchor.id), current.id == work.id,
              current.parts == work.parts, current.category == work.category, current.metadata == work.metadata,
              current.title == work.title, current.year == work.year else { throw PikError.stale }
        if work.category == .restricted, let details, details.category != .restricted { throw PikError.invalidInput }
        let oldGroup = initial[anchor.id]?.identity?.partition
        let partition = replacing && oldGroup?.hasPrefix("local:") == true ? oldGroup ?? "" : "local:" + anchor.id
        var staged = initial
        for part in work.parts {
            guard part.id.isIdentifier, var binding = initial[part.id],
                  binding == (library.corrections[part.id] ?? LibraryBinding()) else { throw PikError.stale }
            if var details {
                details.previous = binding.personal == nil ? binding.identity : binding.personal?.previous
                var link = VersionIdentity(part, in: work)
                link.title = details.title
                link.year = details.year
                link.partition = partition
                binding.identity = link
                binding.personal = details
                guard binding.consistentDescription else { throw PikError.invalidInput }
            } else {
                guard let local = binding.personal else { throw PikError.stale }
                binding.identity = local.previous
                binding.personal = nil
            }
            staged[part.id] = binding
        }
        for (id, value) in staged { library.corrections[id] = value == LibraryBinding() ? nil : value }
    }
}

extension Catalog {
    func applying(_ bindings: [String: LibraryBinding]) -> Self {
        guard bindings.values.contains(where: { $0.personal != nil }) else { return applyingVersions(bindings) }
        // Compute the original group first. A whole-work edit keeps the same
        // favorite, selected season, comment bindings and preferred quality.
        let baseline = applyingVersions(bindings.mapValues { value in
            var copy = value
            if let local = value.personal { copy.identity = local.previous }
            copy.personal = nil
            return copy
        })
        return baseline.described(bindings)
    }

    private func described(_ bindings: [String: LibraryBinding]) -> Self {
        var result = [Work]()
        var indexes = [String: Int]()
        var origins = [String: String]()
        var counts = [String: Int]()
        for work in works {
            counts[work.id] = work.parts.count
            var bare = work
            bare.parts.removeAll(keepingCapacity: false)
            for var part in work.parts {
                guard let binding = bindings[part.id], let info = binding.personal, binding.consistentDescription,
                      let link = binding.identity else { bare.parts.append(part); continue }
                let category = work.category == .restricted ? Shelf.restricted : info.category
                let key = "personal/" + link.key(restricted: category == .restricted)
                if indexes[key] == nil {
                    indexes[key] = result.count
                    origins[key] = work.id
                    let media = info.metadata(key: key, category: category, series: link.kind != .film)
                    var record = Work(id: key, title: info.title, year: info.year, category: category, parts: [],
                                      root: work.root, metadata: media, confident: true, skipped: work.skipped)
                    if (category == .restricted) == (work.category == .restricted) {
                        record.poster = work.poster ?? work.metadata?.posters.first
                        record.backdrop = work.backdrop ?? work.metadata?.stills.first
                    }
                    result.append(record)
                } else if origins[key] != work.id { origins[key] = nil }
                if part.season != link.displaySeason || part.episode != link.episode { part.subtitle = nil }
                part.season = link.displaySeason
                part.episode = link.episode
                part.through = link.last
                part.partKind = link.kind
                if let position = indexes[key] { result[position].parts.append(part) }
            }
            if !bare.parts.isEmpty { result.append(bare) }
        }
        for (key, index) in indexes {
            result[index].parts.sort(by: MediaPart.precedes)
            if let old = origins[key], counts[old] == result[index].parts.count { result[index].id = old }
        }
        return Self(result)
    }
}

#if !arch(wasm32)
extension PersonalDescription: Codable {}
#endif
