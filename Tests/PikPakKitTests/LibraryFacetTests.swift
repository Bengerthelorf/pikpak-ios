import Foundation
import Testing
@testable import PikPakKit

struct LibraryFacetTests {
    private func work(_ id: String, year: Int? = nil, rating: Double? = nil, cast: [String] = [],
                      tags: [String] = [], dates: [Double] = [], category: Shelf = .film) -> Work {
        var parts = dates.enumerated().map { index, seconds in
            var file = CloudItem(id: "\(id)-\(index)", name: id + ".mp4")
            file.created = Date(timeIntervalSince1970: seconds)
            return MediaPart(file: file)
        }
        if parts.isEmpty { parts = [MediaPart(file: CloudItem(id: id, name: id + ".mp4"))] }
        var info = Metadata(provider: .tmdb, key: id, title: id, year: year, category: category)
        info.rating = rating
        info.cast = cast.enumerated().map { Person(id: "\(id)-\($0.offset)", name: $0.element) }
        info.genres = tags
        return Work(id: id, title: id, year: year, category: category, parts: parts, root: "", metadata: info)
    }

    @Test func missingValuesFollowBothDirectionsAndRatingsStayStable() {
        let list = [work("X"), work("A", year: 2000, rating: 9, cast: ["Bea"], tags: ["Art","Zoo"], dates: [3,6]),
                    work("B", year: 2020, rating: 7, cast: ["Alice"], tags: ["Wildlife"], dates: [5])]
        #expect(LibraryOrder.year.sorted(list, descending: false).map(\.title) == ["A","B","X"])
        #expect(LibraryOrder.year.sorted(list, descending: true).map(\.title) == ["B","A","X"])
        #expect(LibraryOrder.rating.sorted(list, descending: true).map(\.title) == ["A","B","X"])
        #expect(LibraryOrder.added.sorted(list, descending: true).map(\.title) == ["A","B","X"])
        #expect(LibraryOrder.actor.sorted(list, descending: false).map(\.title) == ["B","A","X"])
        #expect(LibraryOrder.tag.sorted(list, descending: true).map(\.title) == ["B","A","X"])
        #expect(LibraryOrder.title.sorted(list, descending: true).map(\.title) == ["X","B","A"])
        let ties = [work("Z", rating: 7), work("D", rating: 7), work("B", rating: .infinity)]
        #expect(LibraryOrder.rating.sorted(ties, descending: true).map(\.title) == ["D","Z","B"])
    }

    @Test func countsArePerTitleAndFilterWorksAcrossOverlappingTags() {
        let entries = [work("A", cast: ["Jo","jo "], tags: ["Trip", "snow", "SNOW"]),
                       work("B", cast: [" jo"], tags: ["sun","trip "]),
                       work("C", cast: ["Lee"], tags: ["Trip", "snow"])]
        let actors = LibraryFacets.options(entries, people: true)
        #expect(actors.map(\.count) == [2,1])
        #expect(LibraryFacets.options(entries, people: false).map(\.count) == [3,2,1])
        var facets = LibraryFacets(actor: actors[0].id, tags: ["trip","snow"])
        #expect(entries.filter { facets.matches($0) }.map(\.id) == ["A","B"])
        facets.requireAll = true
        #expect(entries.filter { facets.matches($0) }.map(\.id) == ["A"])
        facets.actor = nil
        #expect(entries.filter { facets.matches($0) }.map(\.id) == ["A","C"])
        #expect(LibraryFacets.key("RoSÉ ") == LibraryFacets.key("rose\u{301}"))
        let sections = LibraryGrouping.actor.sections(entries)
        #expect(sections.map { $0.works.map(\.id) } == [["A","B"],["C"]])
        #expect(LibraryGrouping.tag.sections(entries).map { $0.works.count } == [2,1,3])
    }

    @Test func groupingKeepsNewestAdditionAndUndatedEntries() {
        let list = [work("1"), work("2", year: 2000, dates: [0,31_536_000]), work("3", year: 2023, dates: [80])]
        #expect(LibraryGrouping.year.sections(list).flatMap { $0.works.map(\.id) } == ["3","2","1"])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let months = LibraryGrouping.added.sections(list, calendar: calendar)
        #expect(months.prefix(2).compactMap(\.title) == ["1971-01","1970-01"])
        #expect(months.last?.works.map(\.id) == ["1"])
        #expect(LibraryGrouping.none.sections(list).first?.works.count == 3)
    }

    @Test func privateNamesAndFacetsRequireAnExplicitScope() {
        let entry = work("P", cast: ["Private name"], tags: ["secret"], category: .restricted)
        #expect(LibraryFacets.options([entry], people: true).isEmpty)
        #expect(LibraryFacets.options([entry], people: false).isEmpty)
        #expect(LibraryGrouping.actor.sections([entry]).first?.title != "Private name")
        #expect(!LibraryFacets(tags: ["secret"]).matches(entry))
        #expect(LibraryFacets.options([entry], people: true, includeRestricted: true).count == 1)
        #expect(LibraryFacets(tags: ["secret"]).matches(entry, includeRestricted: true))
        #expect(LibraryGrouping.tag.sections([entry], includeRestricted: true).first?.title == "secret")
    }

    @Test func preferencesRetainOrderAndDoNotRetainNames() throws {
        var prefs = AppPreferences()
        prefs.browseOrder = .year
        #expect(prefs.orderDescending)
        prefs.orderDescending = false
        prefs.libraryGrouping = .actor
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(prefs))
        #expect(decoded.browseOrder == .year && !decoded.orderDescending && decoded.libraryGrouping == .actor)
        prefs.browseOrder = .added
        #expect(prefs.orderDescending)
        prefs.librarySort = "legacy-mode"
        prefs.browsing.groupBy = "newer-mode"
        #expect(prefs.browseOrder == .standard && prefs.libraryGrouping == .none)
    }
}
