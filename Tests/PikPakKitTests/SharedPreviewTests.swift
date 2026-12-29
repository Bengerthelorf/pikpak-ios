import Foundation
import Testing
@testable import PikPakKit

struct SharedPreviewTests {
    private let file = CloudItem(id: "movie", name: "Film.mov", bytes: 99)
    private var share: OpenShare { OpenShare(id: "id", token: "private", code: "lock", parents: [], files: [file]) }

    @Test func requestsOnlyKnownFilesAndChecksReturnedIdentifier() async throws {
        let (client, server) = fixtureClient([
            HTTPReply(["share_status":"OK","file_info":["id":"wrong","name":"Other.mov"]]),
            HTTPReply(["share_status":"OK","file_info":["name":"Unknown.mov"]]),
            HTTPReply(["share_status":"DELETED","file_info":["id":"movie","name":"Film.mov"]])
        ])
        await #expect(throws: PikError.invalidInput) {
            try await client.sharedFile(CloudItem(id: "other", name: "Other.mov"), share: share)
        }
        #expect(await server.requests.isEmpty)
        await #expect(throws: PikError.malformed) { try await client.sharedFile(file, share: share) }
        await #expect(throws: PikError.malformed) { try await client.sharedFile(file, share: share) }
        await #expect(throws: PikError.denied) { try await client.sharedFile(file, share: share) }
        #expect(await server.requests.count == 3)
    }

    @Test func visibleVariantsRetainQuotaWarningsAndNoHiddenDurationLeaks() async throws {
        let (client, server) = fixtureClient([
            HTTPReply(["share_status":"OK","file_info":[
                "id":"movie","name":"Film.mov","size":99,"mime_type":"video/quicktime","medias":[
                    ["media_id":"hidden","is_visible":false,"video":["duration":1970]],
                    ["media_id":"4k","need_more_quota":true,"media_name":"4K","video":["duration":"95.5"],
                     "link":["url":"https://example.org/4k"]],
                    ["media_id":"720","media_name":"720p","link":["url":"https://example.org/720"]],
                    ["media_id":"480","media_name":"480p","link":["url":"http://example.org/480"]]
                ]
            ]])
        ])
        let info = try await client.sharedFile(file, share: share)
        let request = try #require(await server.requests.first)
        #expect(request.param("file_id") == "movie")
        #expect(request.param("share_id") == "id")
        #expect(request.param("pass_code_token") == "private")
        #expect(request.param("pass_code") == nil)
        #expect(info.duration == 95.5 && info.sources.count == 3)
        #expect(info.sources.first?.requiresQuota == true)
        #expect(info.sources.last?.available == false)
        #expect(MediaSource.preferred(info.sources, height: 2160)?.id == "720")
    }
}
