import Foundation
import Testing
@testable import KodaCore

private final class CategoryPortraitProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let json = #"{"musicCardShelfRenderer":{"title":{"runs":[{"text":"ROSALÍA","navigationEndpoint":{"browseEndpoint":{"browseId":"UCfixture","browseEndpointContextSupportedConfigs":{"browseEndpointContextMusicConfig":{"pageType":"MUSIC_PAGE_TYPE_ARTIST"}}}}}]},"thumbnail":{"thumbnails":[{"url":"https://example.test/portrait.jpg","width":300,"height":300}]}}}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct CategoryPortraitTests {
    @Test func topArtistCardSuppliesAnExactNormalizedPortraitAndRejectsUnrelatedArtists() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CategoryPortraitProtocol.self]
        let suite = "koda.category-portrait-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let music = YouTubeMusic(session: URLSession(configuration: config), defaultsSuite: suite)
        let artwork = try await music.categoryPortrait(for: "Rosalia")
        #expect(artwork?.url.absoluteString == "https://example.test/portrait.jpg")
        #expect(try await music.categoryPortrait(for: "Another Artist") == nil)
    }
}
