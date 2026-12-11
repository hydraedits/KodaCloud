import Foundation
import Testing
@testable import KodaCore

// Reduced from the empty Albums response observed on the owner's phone. No account data.
private func emptyAlbumsPage(text: String = "No albums yet", icon: String = "ALBUM") -> [String: Any] {
    ["contents": ["singleColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": [
        "content": ["sectionListRenderer": ["contents": [["itemSectionRenderer": ["contents": [
            ["messageRenderer": ["icon": ["iconType": icon], "style": ["value": "RENDER_STYLE_VERTICAL_CENTERED"],
                "text": ["runs": [["text": text]]],
                "subtext": ["messageSubtextRenderer": ["text": ["runs": [["text": "Albums you save to your library will show here"]]]]]]]
        ]]]]]]
    ]]]]]]
}

private final class LibraryReadProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data: Data? = request.httpBody ?? request.httpBodyStream.map { stream in
            stream.open(); defer { stream.close() }
            var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }; result.append(buffer, count: n)
            }
            return result
        }
        let payload = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let browseId = payload?["browseId"] as? String
        let scenario = request.value(forHTTPHeaderField: "X-Fixture") ?? ""
        let body: [String: Any]
        switch browseId {
        case "VLLM":
            body = ["contents": ["musicPlaylistShelfRenderer": ["contents": [["musicResponsiveListItemRenderer": [
                "playlistItemData": ["videoId": "fixture-song"],
                "flexColumns": [["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Fixture song"]]]]]]
            ]]]]]]
        case "FEmusic_liked_albums":
            body = emptyAlbumsPage(text: scenario == "error" ? "Something went wrong" : "No albums yet")
        case "FEmusic_liked_playlists":
            body = try! fixture("library-playlists").raw as! [String: Any]
        case "FEmusic_library_corpus_artists":
            body = try! fixture("library-artists").raw as! [String: Any]
        default:
            body = [:]
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite struct YouTubeLibraryReadTests {
    private func readLibrary(_ scenario: String) async throws -> AccountLibrary {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LibraryReadProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": scenario]
        let accounts = AccountSessions()
        await accounts.signIn(AccountSession(profileID: UUID(), cookies: YouTubeCookies(header: "SID=fixture; SAPISID=fixture")))
        let api = YouTubeMusic(session: URLSession(configuration: config), defaultsSuite: "library-read-\(UUID())", accounts: accounts)
        async let liked = api.likedSongs()
        async let albums = api.libraryAlbums()
        async let playlists = api.libraryPlaylists()
        async let artists = api.libraryArtists()
        return try await AccountLibrary(liked: liked, albums: albums, playlists: playlists, artists: artists)
    }

    @Test func emptyAlbumsDoNotPreventLikesPlaylistsAndArtistsFromSyncing() async throws {
        let library = try await readLibrary("empty")
        #expect(library.albums.isEmpty)
        #expect(library.liked.map(\.id) == ["fixture-song"])
        #expect(library.playlists.count == 3)
        #expect(library.artists.count >= 2)
    }

    @Test func anAlbumErrorMustStillRejectTheWholeSnapshot() async {
        await #expect(throws: MusicError.badResponse(200)) { _ = try await readLibrary("error") }
    }

    @Test func emptyAlbumMessagesAreScopedToTheExpectedLibraryContent() {
        let empty = emptyAlbumsPage()
        #expect(AccountPages.isLibraryPage(JSON(empty), browseId: "FEmusic_liked_albums"))
        #expect(!AccountPages.isLibraryPage(JSON(empty), browseId: "FEmusic_liked_playlists"))
        #expect(!AccountPages.isLibraryPage(JSON(["overlay": empty]), browseId: "FEmusic_liked_albums"))
        #expect(!AccountPages.isLibraryPage(JSON(emptyAlbumsPage(icon: "ERROR")), browseId: "FEmusic_liked_albums"))
        #expect(!AccountPages.isLibraryPage(JSON(emptyAlbumsPage(text: "Sign in")), browseId: "FEmusic_liked_albums"))
    }
}
