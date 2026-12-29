import Foundation
import Testing
@testable import PikPakKit

struct TimelineTests {
    @Test func overlappingAndBackwardsSeeking() throws {
        let data = """
        1
        00:00:02,260 --> 00:00:06,001
        <i>第一行</i>
        第二行

        2
        00:00:03,000 --> 00:00:04,000
        重叠 &amp; more
        """
        let track = try SubtitleTrack(Data(data.utf8), name: "A.srt")
        #expect(track.text(at: 1.0) == nil)
        #expect(track.text(at: 4.0) == "第一行\n第二行")
        #expect(track.text(at: 3.0) == "第一行\n第二行\n重叠 & more")
        #expect(track.text(at: 3.2, delay: 1) == nil)
        #expect(track.text(at: 2.0, delay: -0.5) == "第一行\n第二行")
        #expect(track.text(at: .infinity) == nil)
        #expect(track.text(at: 6.001) == nil)
    }

    @Test func alternateSubtitleFormats() throws {
        let vtt = "\u{feff}WEBVTT\r\n\r\n00:02.000 --> 00:03.000 align:start\r\n<c>hello</c>"
        let web = try SubtitleTrack(Data(vtt.utf8), name: "a.vtt")
        #expect(web.text(at: 2.5) == "hello")
        let ass = "[Events]\nFormat: Start, End, Text\nDialogue: 0:00:01.00,0:00:03.70,{\\i1}a,b\\Ntwo"
        let track = try SubtitleTrack(Data(ass.utf8), name: "a.ass")
        #expect(track.text(at: 2.5) == "a,b\ntwo")
        #expect(throws: PikError.malformed) { try SubtitleTrack(Data("no timing".utf8), name: "bad.srt") }
        let movie = CloudItem(id: "id", name: "Film.S01E02.mov")
        let pool = ["Film.S01E02.ass","Film.S01E020.srt","Film.S01E02.zh.srt","Film.S01E03.srt"]
            .map { CloudItem(id: $0, name: $0) }
        #expect(SubtitleTrack.matches(movie, in: pool).map(\.id) == ["Film.S01E02.ass","Film.S01E02.zh.srt"])
        #expect(!RepeatRange(start: 2, end: 2).valid)
    }

    @Test func xmlAndServiceComments() throws {
        let xml = #"<i><d p="4,4,25,255,0">blue</d><d p="1.5,1,25,16711680">red</d><d p="NaN,1,25,2">fail</d><d p="-1,4,0">bad</d></i>"#
        let track = try CommentTrack(xml: Data(xml.utf8))
        #expect(track.list.map(\.color) == [0xff0000,0xff])
        #expect(track.visible(at: 4, duration: 2).map(\.text) == ["blue"])
        #expect(track.visible(at: 4, delay: 2, duration: 4).map(\.text) == ["red"])
        let malicious = #"<!DOCTYPE i [<!ENTITY bad "text">]><i/>"#
        #expect(throws: PikError.malformed) { try CommentTrack(xml: Data(malicious.utf8)) }
        let cloud = try CommentTrack(data: ["comments": [["p":"0,1,65280,77","m":"green"],["p":"1,2,255","m":"bad"]]])
        #expect(cloud.list.map(\.color) == [0x00ff00])
    }

    @Test func lanesDoNotCollide() throws {
        let messages: JSON = ["comments":[["p":"0,1,255","m":"First"],["p":"0,1,255","m":"Second"],
                                         ["p":"0.1,1,255","m":"Too close"],["p":"4,1,255","m":"Ad"],
                                         ["p":"5,5,255","m":"Fixed"],["p":"12,4,255","m":"End"]]]
        let track = try CommentTrack(data: messages)
        let layout = CommentLayout(track, width: 300, lanes: 2, duration: 6, blocked: ["ad"]) { _ in 100 }
        #expect(layout.visible(at: 1).map(\.row) == [0,1])
        #expect(layout.visible(at: 1).map(\.comment.text) == ["First","Second"])
        #expect(layout.visible(at: 3).first?.x(at: 3, in: 300) == 150)
        #expect(layout.visible(at: 7).isEmpty)
        #expect(layout.visible(at: 12).first?.row == 1)
        #expect(layout.visible(at: 1).count == 2)
    }

    @Test func compatibleEndpointNeverReceivesOfficialSecrets() async throws {
        let keys = ServiceKeys(danmaku: "https://catalog.example.org/token/api/v2", appID: "id", appSecret: "secret")
        let body: JSON = ["animes": [["animeTitle":"Sea","animeId":56,"episodes":[["episodeId":31,"episodeTitle":"First"]]]]]
        let http = Fixture(replies: [HTTPReply(body), HTTPReply(["comments":[]])])
        let client = try CommentService(keys: keys, http: http)
        let results = try await client.search("Sea", episode: "1")
        #expect(results.first?.title == "Sea · First")
        _ = try await client.comments("31")
        let sent = await http.requests
        #expect(sent[0].url?.path == "/token/api/v2/search/episodes")
        #expect(sent[1].param("withRelated") == "true")
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "X-Signature") == nil })
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "X-AppId") == nil })
        let official = Fixture(replies: [HTTPReply(body)])
        let direct = try CommentService(keys: ServiceKeys(appID: "my-id", appSecret: "my-secret"), http: official)
        _ = try await direct.search("Sea")
        let request = try #require(await official.requests.first)
        #expect(request.value(forHTTPHeaderField: "X-AppId") == "my-id")
        #expect(request.value(forHTTPHeaderField: "X-Signature") != nil)
        #expect(request.url?.absoluteString.contains("my-secret") == false)
    }

    @Test func bundledCommentsUseSignedSearchAndUnsignedDownload() async throws {
        let keys = ServiceKeys(appID: "legacy", appSecret: "old")
        let config = try JSONDecoder().decode(CommentService.Credentials.self, from:
            Data(#"{"appId":"sample","appSecret":"example-key"}"#.utf8))
        let redirect = HTTPReply(data: Data(), status: 302, headers: ["Location": "https://cas2.dandanplay.net/test"])
        let http = Fixture(replies: [redirect, HTTPReply(["comments": [["p":"1,1,255,0","m":"test"]]])])
        let client = try CommentService(keys: keys, http: http, bundled: config)
        let comments = try await client.comments("31")
        #expect(comments.list.first?.text == "test")
        let requests = await http.requests
        #expect(requests.count == 2)
        #expect(requests[0].url?.host == "api.dandanplay.net")
        #expect(requests[0].value(forHTTPHeaderField: "X-AppId") == "sample")
        let timestamp = try #require(requests[0].value(forHTTPHeaderField: "X-Timestamp"))
        let payload = Data(("sample" + timestamp + "/api/v2/comment/31" + "example-key").utf8)
        #expect(requests[0].value(forHTTPHeaderField: "X-Signature") == Digest.sha256(payload).base64EncodedString())
        #expect(requests[1].url?.host == "cas2.dandanplay.net")
        for name in ["X-AppId", "X-Timestamp", "X-Signature"] {
            #expect(requests[1].value(forHTTPHeaderField: name) == nil)
        }
        let backup = String(decoding: try JSONEncoder().encode(keys), as: UTF8.self)
        #expect(!backup.contains("example-key"))
        #expect(!backup.contains("sample"))
        let legacy = try CommentService(keys: keys, bundled: nil)
        #expect(legacy.appID == "legacy")
        #expect(throws: PikError.unavailable) { try CommentService(keys: ServiceKeys(), bundled: nil) }
    }

    @Test func commentsRestrictRedirectsAndIsolateCustomServers() async throws {
        let config = CommentService.Credentials(appId: "sample", appSecret: "example-key")
        for address in ["http://cas2.dandanplay.net/a", "https://bad-dandanplay.net/a",
                        "https://cas2.dandanplay.net:444/a", "https://dandanplay.net.example.org/a"] {
            let http = Fixture(replies: [.init(data: Data(), status: 302, headers: ["Location": address])])
            let client = try CommentService(keys: ServiceKeys(), http: http, bundled: config)
            await #expect(throws: PikError.denied) { try await client.comments("31") }
            #expect(await http.requests.count == 1)
        }
        let http = Fixture(replies: [.init(data: Data(), status: 302, headers: ["Location": "https://cas2.dandanplay.net/test"])])
        let custom = ServiceKeys(danmaku: "https://custom.example.org/")
        let client = try CommentService(keys: custom, http: http, bundled: config)
        await #expect(throws: PikError.denied) { try await client.comments("31") }
        #expect(client.appID.isEmpty && client.secret.isEmpty)
        #expect(await http.requests.first?.value(forHTTPHeaderField: "X-AppId") == nil)
    }

    @Test func skipRulesRespectManualSeeks() {
        let opening = RepeatRange(start: 12, end: 40)
        let ending = RepeatRange(start: 402, end: 438)
        let rule = SkipRule(opening: opening, ending: ending)
        var decision = SkipDecision()
        #expect(decision.jump(at: 15, duration: 450, rule: rule) == 40)
        #expect(decision.jump(at: 16, duration: 450, rule: rule) == nil)
        #expect(decision.jump(at: 401.99, duration: 450, rule: rule) == nil)
        decision.seek(from: 41, to: 404, rule: rule)
        #expect(decision.jump(at: 404, duration: 450, rule: rule) == nil)
        var next = SkipDecision()
        next.seek(from: 401, to: 1, rule: rule)
        #expect(next.jump(at: 15, duration: 450, rule: rule) == nil)
        #expect(next.jump(at: 406, duration: 450, rule: rule) == 438)
        #expect(!rule.valid(for: 400))
        #expect(!SkipRule(opening: ending, ending: opening).valid(for: 450))
        #expect(!SkipRule(opening: opening).valid(for: 55))
    }

    @Test func bookmarkOrderAndDuplicateTime() {
        var notes = PlaybackNotes()
        notes.record("a", title: "later", at: 60)
        notes.record("a", title: "    ", at: 7)
        notes.record("a", title: "edit", at: 60.01)
        notes.record("a", title: "skip", at: .infinity)
        #expect(notes.bookmarks["a"]?.map(\.name) == ["0:07","edit"])
    }
}
extension TimelineTests {
    @Test func hiddenCommentModesDoNotTakeVisibleLanes() throws {
        let data: JSON = ["comments": [
            ["p":"0,1,1", "m":"moving"], ["p":"0.1,4,1", "m":"bottom"], ["p":"0.2,5,1", "m":"top"]
        ]]
        let track = try CommentTrack(data: data)
        let top = CommentVisibility(scrolling: false, top: true, bottom: false)
        let layout = CommentLayout(track, width: 300, lanes: 1, duration: 5, visibility: top) { _ in 40 }
        #expect(layout.visible(at: 2).map(\.comment.text) == ["top"])
        let legacy = try JSON.wrap(AppPreferences()).unpack(AppPreferences.self)
        #expect(legacy.commentTypes == nil && legacy.visibility.shows(1) && legacy.visibility.shows(4))
    }
}
