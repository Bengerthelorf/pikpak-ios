import Foundation

/// These fields supplement a title. Local titles, episode membership and
/// playback availability always come from the drive.
struct ScreenFacts: Sendable, Equatable {
    var date: String?
    var votes: Int?
    var originalLanguage: String?
    var countries = [String]()
    var studios = [String]()
    var networks = [String]()
    var status: String?
    var certifications = [Certification]()
    var crew = [Person]()

    struct Certification: Sendable, Equatable, Identifiable {
        var region: String
        var rating: String
        var id: String { region }
    }

    enum Credit: String, Sendable {
        case director, creator, writer
        var title: String {
            switch self {
            case .director: L("导演")
            case .creator: L("创作者")
            case .writer: L("编剧")
            }
        }
    }
}

extension Person {
    var creditLine: String? {
        if let credits, !credits.isEmpty { return credits.map(\.title).joined(separator: " · ") }
        return role
    }
}

struct SeasonEpisode: Identifiable, Equatable, Sendable {
    let episode: Int
    var name: String?
    var minutes: Int?
    var date: String?
    var summary: String?
    var image: URL?
    var id: Int { episode }

    var label: String {
        let base = L("第 %@ 集").replacingOccurrences(of: "%@", with: String(episode))
        return [base, name].compactMap { $0 }.joined(separator: "  ")
    }
}

struct SeasonGuide: Sendable, Equatable {
    let titleID: String
    let season: Int
    let entries: [SeasonEpisode]

    /// A single file can represent more than one episode. Keep only the
    /// user's chosen rendition per slot before computing these links.
    func files(in work: Work, choices: [String: String], history: [HistoryEntry] = []) -> [Int: MediaPart] {
        guard work.metadata?.id == titleID, work.category != .restricted else { return [:] }
        let sequence = work.playback(history: history, choices: choices, inSeason: season).ordered.filter { $0.episode != nil }
        var files = [Int: MediaPart]()
        let numbers = Set(entries.map(\.episode))
        for part in sequence {
            guard let start = part.episode, numbers.contains(start) else { continue }
            if files[start] == nil || part.through == nil { files[start] = part }
        }
        for part in sequence {
            guard let start = part.episode, let end = part.through, start < end else { continue }
            for number in numbers where start < number && number <= end && files[number] == nil {
                files[number] = part
            }
        }
        return files
    }
}

#if !arch(wasm32)
extension ScreenFacts: Codable {}
extension ScreenFacts.Certification: Codable {}
extension ScreenFacts.Credit: Codable {}
#endif
