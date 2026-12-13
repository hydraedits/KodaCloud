import Foundation
import Testing
@testable import KodaCore

/// Synthetic provider responses preserve language only from the selected document.
private final class LyricsDocumentProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        let title = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "title" || $0.name == "track_name" }?.value ?? ""
        var status = 404
        var object: [String: Any] = [:]
        if url.path == "/v2/lyrics/get" {
            status = 200
            object = ["type": "None", "metadata": ["language": title == "Rank fixture" ? "fr" : "en"],
                      "lyrics": [["time": 0, "duration": 0, "text": "First fixture", "syllabus": []],
                                 ["time": 0, "duration": 0, "text": "Second fixture", "syllabus": []]]]
        } else if url.host == "lrclib.net", url.path == "/api/get", title == "Rank fixture" {
            status = 200
            object = ["syncedLyrics": "[00:00.00]First timed fixture\n[00:10.00]Second timed fixture"]
        }
        let data = try! JSONSerialization.data(withJSONObject: object)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct LyricsDocumentTests {
    private func client() -> LyricsClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LyricsDocumentProtocol.self]
        return LyricsClient(session: URLSession(configuration: config))
    }

    @Test func plainProviderLanguageSurvivesSelectionAndCacheHits() async throws {
        let api = client()
        let song = Song(id: "lyrics-fixture:\(UUID())", title: "English fixture", artistLine: "Fixture artist", duration: 180)
        let found = try #require(await api.document(for: song))
        #expect(found.source == .youLyPlus)
        #expect(found.languageHint == "en")
        #expect(found.lyrics == .plain("First fixture\nSecond fixture"))
        #expect(await api.document(for: song) == found)
        #expect(await api.lyrics(for: song) == found.lyrics)
    }

    @Test func higherQualityWinnerDoesNotInheritAnotherProvidersLanguage() async throws {
        let api = client()
        let song = Song(id: "lyrics-fixture:\(UUID())", title: "Rank fixture", artistLine: "Fixture artist", duration: 180)
        let found = try #require(await api.document(for: song))
        #expect(found.source == .lrclib)
        #expect(found.languageHint == nil)
        #expect(found.lyrics.quality == 1)
        #expect(await api.document(for: song) == found)
    }
}
