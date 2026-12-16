import Foundation
import Testing
@testable import KodaCore

private final class PlaylistSearchProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard request.url?.path.hasSuffix("/search") == true else {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"responseContext":{"visitorData":"fixture-visitor"}}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let data: Data
        if let body = request.httpBody { data = body }
        else if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var body = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            data = body
        } else { data = Data() }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let params = body?["params"] as? String
        let community = params == SearchFilter.communityPlaylistsParams
        #expect(community || params == SearchFilter.playlists.params)
        let mode = request.value(forHTTPHeaderField: "X-Fixture") ?? "both"
        if mode == "both-fail" || (community && mode == "community-fails") || (!community && mode == "mixed-fails") {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let ids = community ? ["community", "shared"] : ["featured", "shared"]
        let rows: [[String: Any]] = ids.map { id in
            ["musicResponsiveListItemRenderer": [
                "navigationEndpoint": ["browseEndpoint": ["browseId": "VL" + id]],
                "flexColumns": [["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": id]]]]]]
            ]]
        }
        let response = try! JSONSerialization.data(withJSONObject: ["musicShelfRenderer": ["contents": rows]])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response)
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct SearchPlaylistTests {
    @Test(arguments: ["both", "community-fails", "mixed-fails", "both-fail"])
    func communityPlaylistsComeFirstWithoutDuplicatesAndPartialFailuresKeepResults(_ mode: String) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlaylistSearchProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": mode]
        let suite = "koda.playlist-search-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let music = YouTubeMusic(session: URLSession(configuration: config), defaultsSuite: suite)
        do {
            let found = try await music.search("fixture", filter: .playlists)
            #expect(mode != "both-fail")
            let expected = mode == "community-fails" ? ["featured", "shared"]
                : mode == "mixed-fails" ? ["community", "shared"] : ["community", "shared", "featured"]
            #expect(found.playlists.map(\.id) == expected)
        } catch { #expect(mode == "both-fail") }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KODA_LIVE"] == "1"))
    func liveCommunityPlaylistSearch() async throws {
        let music = YouTubeMusic()
        let found = try await music.search("zedd clarity", filter: .playlists)
        #expect(!found.playlists.isEmpty)
        print("Public playlist search: \(found.playlists.count) results; \(found.playlists.prefix(3).map { $0.title }.joined(separator: "; "))")
    }
}
