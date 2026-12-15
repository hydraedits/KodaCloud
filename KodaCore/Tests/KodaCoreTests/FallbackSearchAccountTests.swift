import Foundation
import Testing
@testable import KodaCore

private final class FallbackSearchProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if request.url?.path.hasSuffix("/search") == true {
            let data = request.httpBody ?? request.httpBodyStream.map { stream in
                stream.open(); defer { stream.close() }
                var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    result.append(buffer, count: count)
                }
                return result
            }
            let body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let context = body?["context"] as? [String: Any]
            if request.value(forHTTPHeaderField: "X-Fixture") == "anonymous" {
                for header in ["Authorization", "Cookie", "X-Goog-AuthUser", "X-Goog-PageId"] {
                    #expect(request.value(forHTTPHeaderField: header) == nil)
                }
                #expect(context?["user"] == nil)
            } else {
                #expect(request.value(forHTTPHeaderField: "Authorization") != nil)
                #expect(request.value(forHTTPHeaderField: "X-Goog-AuthUser") == "1")
                #expect(request.value(forHTTPHeaderField: "X-Goog-PageId") == "2002")
                #expect((context?["user"] as? [String: String])?["onBehalfOfUser"] == "2002")
            }
        }
        let data = Data(#"{"responseContext":{"visitorData":"fixture-visitor"}}"#.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct FallbackSearchAccountTests {
    @Test func publicCatalogueLookupsOmitAccountRoutingWhileNormalSearchKeepsTheSelectedChannel() async throws {
        let accounts = AccountSessions()
        let selection = try #require(YouTubeAccountSelection(authUser: 1, datasyncId: "2002||1001"))
        let session = AccountSession(profileID: UUID(), cookies: YouTubeCookies(header: "SID=fixture; SAPISID=fixture"), selection: selection)
        await accounts.signIn(session)
        let before = await accounts.ticket()
        for mode in ["anonymous", "normal"] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [FallbackSearchProtocol.self]
            config.httpAdditionalHeaders = ["X-Fixture": mode]
            let suite = "koda.fallback-account-\(UUID())"
            defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
            let music = YouTubeMusic(session: URLSession(configuration: config), defaultsSuite: suite, accounts: accounts)
            for filter in [SearchFilter.songs, .all] {
                if mode == "anonymous" {
                    _ = try await music.searchForFallback("2hollis trauma", filter: filter)
                    _ = try await music.categoryPortrait(for: "ROSALÍA")
                }
                else { _ = try await music.search("2hollis trauma", filter: filter) }
            }
        }
        #expect(await accounts.ticket()?.selection == before?.selection)
        #expect(await accounts.ticket()?.cookies == before?.cookies)
    }
}
