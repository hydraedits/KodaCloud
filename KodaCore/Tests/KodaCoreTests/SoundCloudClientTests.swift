import Foundation
import Testing
@testable import KodaCore

/// Synthetic responses only. No account session or write ever reaches a live service.
private final class SoundCloudFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, ["api-v2.soundcloud.com", "api-mobi.soundcloud.com"].contains(url.host ?? "") else {
            client?.urlProtocol(self, didFailWithError: SoundCloudError.incomplete); return
        }
        let owner: [String: Any] = ["kind": "user", "id": 7, "username": "Fixture", "permalink_url": "https://soundcloud.com/fixture", "likes_count": 1450]
        func track(_ id: Int) -> [String: Any] {
            ["kind": "track", "id": id, "title": "Song \(id)", "user": ["username": "Fixture Artist"], "duration": 120000]
        }
        let scenario = request.value(forHTTPHeaderField: "X-Fixture") ?? ""
        var response: Any = owner, status = 200
        var rawBody: Data?
        if scenario == "session-rejected", request.value(forHTTPHeaderField: "Authorization") != nil {
            status = 401; response = [:]
        } else if scenario == "always-expired" || (scenario == "expired" && request.value(forHTTPHeaderField: "Authorization") != "OAuth fresh-session") {
            status = 401; response = [:]
        } else if scenario.hasPrefix("read-status-") {
            status = Int(scenario.split(separator: "-").last ?? "") ?? 500; response = [:]
        } else if scenario == "rotating-session" {
            let identifier = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "client_id" }?.value
            let token = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "OAuth ", with: "") ?? ""
            status = identifier == "RenewedClient0123456789ABCDEF" && SoundCloudRules.sessionClientID(token) == identifier ? 200 : 401
        } else if scenario.hasPrefix("mobile-"), url.path == "/me" {
            let identifier = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "client_id" }?.value
            status = identifier == "MobileClient0123456789ABCDEF" && request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("OAuth header.") == true ? 200 : 401
        } else if request.httpMethod == "PUT" || request.httpMethod == "DELETE" {
            func requestBody() -> Data {
                if let body = request.httpBody { return body }
                guard let stream = request.httpBodyStream else { return Data() }
                stream.open(); defer { stream.close() }
                var data = Data(), buffer = [UInt8](repeating: 0, count: 1024)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count > 0 else { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
                return data
            }
            let primary = url.path == "/users/7/track_likes/42"
            let alternate = url.path == "/me/likes/42"
            status = 401
            if scenario.hasPrefix("mobile-") {
                let identifier = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "client_id" }?.value
                let valid = url.host == "api-mobi.soundcloud.com" && primary
                    && identifier == "MobileClient0123456789ABCDEF"
                    && request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("OAuth header.") == true
                    && request.value(forHTTPHeaderField: "Origin") == "https://m.soundcloud.com"
                // An alternate call returning success would expose an incorrect retry after 403.
                status = alternate ? 204 : valid && scenario != "mobile-forbidden" ? 204 : 403
            } else if request.value(forHTTPHeaderField: "Authorization") == "OAuth fixture-session" {
                if primary {
                    status = 204
                    if scenario.hasPrefix("alternate-") || scenario.hasPrefix("stop-") {
                        status = Int(scenario.split(separator: "-").last ?? "") ?? 500
                    } else if scenario == "success-text" {
                        status = 201; rawBody = Data("OK".utf8)
                    }
                } else if alternate {
                    let body = requestBody()
                    let parsed = try? JSONSerialization.jsonObject(with: body) as? [String: String]
                    let valid = request.httpMethod == "PUT" ? parsed == ["item_urn": "soundcloud:tracks:42"] : body.isEmpty
                    status = valid ? 204 : 422
                } else if scenario == "alternate-account", url.path == "/users/8/track_likes/42" {
                    status = 404
                }
            }
            response = [:]
        } else if url.path == "/users/7/track_likes" {
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "offset" })?.value.flatMap(Int.init) ?? 0
            if request.value(forHTTPHeaderField: "X-Fixture") == "partial", offset > 0 { status = 503; response = [:] }
            else {
                var rows: [[String: Any]] = (offset..<min(1443, offset + 200)).map {
                    ["track": track($0 + 1), "created_at": "2026/12/05 23:00:00 +0000"]
                }
                if offset > 0 { rows.insert(["track": track(offset)], at: 0) }
                let next: Any = request.value(forHTTPHeaderField: "X-Fixture") == "foreign"
                    ? "https://evil.test/users/7/track_likes" : offset + 200 < 1443
                    ? "https://api-v2.soundcloud.com/users/7/track_likes?offset=\(offset + 200)" : NSNull()
                response = ["collection": rows, "next_href": next]
            }
        } else if url.path == "/tracks/42" || url.path == "/tracks/43" {
            response = ["id": 42, "policy": url.path.hasSuffix("43") ? "SNIP" : "ALLOW", "duration": 120000,
                "media": ["transcodings": [
                    ["url": "https://api-v2.soundcloud.com/stream-low", "preset": "mp3_128k", "format": ["protocol": "progressive", "mime_type": "audio/mpeg"]],
                    ["url": "https://api-v2.soundcloud.com/stream-high", "preset": "aac_256k", "format": ["protocol": "hls", "mime_type": "audio/mp4"]]
                ]]]
        } else if url.path == "/stream-high" { response = ["url": "https://playback.media-streaming.soundcloud.cloud/full.m3u8"] }
        else if url.path == "/stream-low" { response = ["url": "https://cf-media.sndcdn.com/full.mp3"] }
        let bytes = rawBody ?? (status == 204 ? Data() : (try! JSONSerialization.data(withJSONObject: response)))
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct SoundCloudClientTests {
    private actor Renewals {
        var count = 0
        let replacement: String
        init(_ replacement: String = "fresh-session") { self.replacement = replacement }
        func refresh() async throws -> String {
            count += 1
            try await Task.sleep(for: .milliseconds(30))
            return replacement
        }
    }

    private actor BrowserReads {
        var requests: [URLRequest] = []
        let requiresFreshToken: Bool
        let challenged: Bool
        init(requiresFreshToken: Bool = false, challenged: Bool = false) {
            self.requiresFreshToken = requiresFreshToken
            self.challenged = challenged
        }
        func send(_ request: URLRequest) throws -> SoundCloudAccountResponse {
            requests.append(request)
            if challenged { return SoundCloudAccountResponse(data: Data(), status: 403) }
            if requiresFreshToken, request.value(forHTTPHeaderField: "Authorization") != "OAuth fresh-session" {
                return SoundCloudAccountResponse(data: Data(), status: 401)
            }
            let owner: [String: Any] = ["kind": "user", "id": 7, "username": "Fixture", "permalink_url": "https://soundcloud.com/fixture", "likes_count": 0]
            let body: [String: Any] = request.url?.path == "/me" ? owner : ["collection": [], "next_href": NSNull()]
            return SoundCloudAccountResponse(data: try JSONSerialization.data(withJSONObject: body), status: 200)
        }
    }

    private func recoveryClient(_ scenario: String, renewals: Renewals, browser: BrowserReads? = nil, token: String = "expired-session") -> SoundCloudClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SoundCloudFixtureProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": scenario]
        let read: SoundCloudAccountRequest?
        if let browser { read = { request in try await browser.send(request) } }
        else { read = nil }
        return SoundCloudClient(token: token, session: URLSession(configuration: config), clientID: "fixture-client-id",
                                accountRead: read, sessionRefresh: { try await renewals.refresh() })
    }

    @Test func verificationUsesBrowserEvenWhenOrdinaryAccountReadSucceeds() async throws {
        let browser = BrowserReads(), renewals = Renewals()
        let client = recoveryClient("success", renewals: renewals, browser: browser, token: "fixture-session")
        _ = try await client.me()
        #expect(await browser.requests.isEmpty)
        let account = try await client.verifyBrowserAccount()
        #expect(account.id == "7")
        let requests = await browser.requests
        #expect(requests.count == 1)
        #expect(requests.first?.url?.path == "/me")
        #expect(requests.first?.httpMethod == "GET")
        #expect(await renewals.count == 0)
    }

    @Test func verifiedReadOnlySettlesAlreadyConfirmedLikes() async throws {
        let browser = BrowserReads()
        let client = recoveryClient("success", renewals: Renewals(), browser: browser, token: "fixture-session")
        var mirror = AccountMirror()
        for id in [1443, 1501, 1502, 1503] {
            mirror.queue(.liked(Song(id: "sc:\(id)", title: "Fixture", artistLine: "Test"), true))
        }
        let captured = mirror.pending
        let snapshot = try await client.verifyBrowserLikes(expectedOwner: "7")
        snapshot.confirmPendingLikes(in: &mirror, captured: captured)
        #expect(mirror.pending == Array(captured.dropFirst()))
        #expect(await browser.requests.map { $0.url?.path } == ["/me"])
    }

    @Test func verificationRejectsOtherOwnersAndPartialLists() async {
        let client = recoveryClient("partial", renewals: Renewals(), browser: BrowserReads(), token: "fixture-session")
        await #expect(throws: SoundCloudError.signedOut) { try await client.verifyBrowserLikes(expectedOwner: "8") }
        await #expect(throws: SoundCloudError.requestFailed(503)) { try await client.verifyBrowserLikes(expectedOwner: "7") }
    }

    @Test func verificationNeverRenewsOrFallsBackAfterDenial() async {
        let browser = BrowserReads(requiresFreshToken: true), renewals = Renewals()
        let client = recoveryClient("success", renewals: renewals, browser: browser)
        await #expect(throws: SoundCloudError.signedOut) { try await client.verifyBrowserAccount() }
        #expect(await browser.requests.count == 1)
        #expect(await renewals.count == 0)
        let missing = recoveryClient("success", renewals: renewals)
        await #expect(throws: SoundCloudError.verificationRequired) { try await missing.verifyBrowserAccount() }
    }

    @Test func repeatedBrowserChallengeDoesNotRetryThroughTheOrdinaryFallback() async {
        let browser = BrowserReads(challenged: true), renewals = Renewals()
        let client = recoveryClient("success", renewals: renewals, browser: browser)
        await #expect(throws: SoundCloudError.requestFailed(403)) { try await client.verifyBrowserAccount() }
        #expect(await browser.requests.count == 1)
        #expect(await renewals.count == 0)
    }

    @Test func expiredSessionIsRenewedOnceAndCompletePaginationContinues() async throws {
        let renewals = Renewals()
        let snapshot = try await recoveryClient("expired", renewals: renewals).likes()
        #expect(snapshot.songs.count == 1443)
        #expect(await renewals.count == 1)
    }

    @Test func concurrentExpiredRequestsShareOneRenewal() async throws {
        let renewals = Renewals(), api = recoveryClient("expired", renewals: renewals)
        async let first = api.me()
        async let second = api.me()
        let owners = try await [first, second]
        #expect(owners.allSatisfy { $0.id == "7" })
        #expect(await renewals.count == 1)
    }

    @Test func rejectedReplacementDoesNotCauseAnInfiniteSignInLoop() async {
        let renewals = Renewals()
        await #expect(throws: SoundCloudError.signedOut) { try await recoveryClient("always-expired", renewals: renewals).me() }
        #expect(await renewals.count == 1)
    }

    @Test(arguments: [403, 429, 503]) func forbiddenLimitsAndServerReadsDoNotClaimSessionExpiry(status: Int) async {
        let renewals = Renewals()
        await #expect(throws: SoundCloudError.requestFailed(status)) { try await recoveryClient("read-status-\(status)", renewals: renewals).me() }
        #expect(await renewals.count == 0)
    }

    @Test func forbiddenAccountReadsUseTheBrowserButPublicSearchDoesNot() async throws {
        let renewals = Renewals(), browser = BrowserReads()
        let api = recoveryClient("read-status-403", renewals: renewals, browser: browser)
        #expect(try await api.likes().songs.isEmpty)
        await #expect(throws: SoundCloudError.requestFailed(403)) { try await api.search("fixture") }
        #expect(await browser.requests.map { $0.url?.path } == ["/me", "/users/7/track_likes"])
        #expect(await renewals.count == 0)
    }

    @Test func browserReadCanConfirmExpiryBeforeOneRenewal() async throws {
        let renewals = Renewals(), browser = BrowserReads(requiresFreshToken: true)
        #expect(try await recoveryClient("read-status-403", renewals: renewals, browser: browser).me().id == "7")
        #expect(await browser.requests.count == 2)
        #expect(await renewals.count == 1)
    }

    @Test func renewedMobileTokenUsesItsNewIssuingClient() async throws {
        func jwt(_ client: String) -> String {
            let data = try! JSONSerialization.data(withJSONObject: ["client_id": client])
            return "header." + data.base64EncodedString().replacingOccurrences(of: "=", with: "") + ".signature"
        }
        let renewals = Renewals(jwt("RenewedClient0123456789ABCDEF"))
        let api = recoveryClient("rotating-session", renewals: renewals, token: jwt("ExpiredClient0123456789ABCDEF"))
        #expect(try await api.me().id == "7")
        #expect(await renewals.count == 1)
    }

    private actor BrowserWrites {
        var requests: [URLRequest] = []
        let status: Int
        init(status: Int = 204) { self.status = status }
        func send(_ request: URLRequest) -> SoundCloudAccountResponse {
            requests.append(request)
            return SoundCloudAccountResponse(data: Data(), status: status)
        }
    }

    @Test func accountWritesUseTheBrowserSessionWhileReadsStayOnTheReadTransport() async throws {
        let browser = BrowserWrites()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SoundCloudFixtureProtocol.self]
        let api = SoundCloudClient(token: "fixture-session", session: URLSession(configuration: config), clientID: "fixture-client-id",
                                   accountWrite: { request in await browser.send(request) })
        #expect(try await api.me().id == "7")
        #expect(await browser.requests.isEmpty)
        try await api.setLiked(trackID: "42", userID: "7", liked: true)
        try await api.setLiked(trackID: "42", userID: "7", liked: false)
        await #expect(throws: SoundCloudError.incomplete) { try await api.setLiked(trackID: "bad/path", userID: "7", liked: true) }
        let requests = await browser.requests
        #expect(requests.map(\.httpMethod) == ["PUT", "DELETE"])
        #expect(requests.allSatisfy { $0.url?.path == "/users/7/track_likes/42" })
    }

    @Test func aForbiddenBrowserWriteIsNotReplayedOnAnotherRoute() async {
        let browser = BrowserWrites(status: 403)
        let api = SoundCloudClient(token: "fixture-session", clientID: "fixture-client-id",
                                   accountWrite: { request in await browser.send(request) })
        await #expect(throws: SoundCloudError.requestFailed(403)) { try await api.setLiked(trackID: "42", userID: "7", liked: true) }
        #expect(await browser.requests.count == 1)
    }

    private func mobileClient(_ scenario: String = "mobile-session") -> SoundCloudClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SoundCloudFixtureProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": scenario]
        let payload = Data(#"{"client_id":"MobileClient0123456789ABCDEF"}"#.utf8)
            .base64EncodedString().replacingOccurrences(of: "=", with: "")
        return SoundCloudClient(token: "header.\(payload).signature", session: URLSession(configuration: config), clientID: "desktop-fixture-client")
    }

    @Test func mobileSessionValidationUsesItsOwnClientInsteadOfTheDesktopClient() async throws {
        #expect(try await mobileClient().me().id == "7")
    }

    @Test func mobileLikesAndUnlikesUseTheMobileAccountWriteHost() async throws {
        let api = mobileClient()
        try await api.setLiked(trackID: "42", userID: "7", liked: true)
        try await api.setLiked(trackID: "42", userID: "7", liked: false)
    }

    @Test func forbiddenMobileWriteDoesNotTryAnotherRoute() async {
        await #expect(throws: SoundCloudError.requestFailed(403)) {
            try await mobileClient("mobile-forbidden").setLiked(trackID: "42", userID: "7", liked: true)
        }
    }

    private func client(_ scenario: String = "") -> SoundCloudClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SoundCloudFixtureProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": scenario]
        return SoundCloudClient(token: "fixture-session", session: URLSession(configuration: config), clientID: "fixture-client-id")
    }

    @Test func everyLikePageIsReadWithoutDuplicatingBoundarySongs() async throws {
        let snapshot = try await client().likes()
        #expect(snapshot.songs.count == 1443)
        #expect(snapshot.songs.last?.id == "sc:1443")
        #expect(snapshot.profile.reportedLikes == 1450)
        #expect(snapshot.likeDates["sc:42"] == SoundCloudRules.likeDate("2026-12-05T23:00:00Z"))
    }
    @Test func partialAndForeignPaginationThrowRatherThanReturningASnapshot() async {
        await #expect(throws: (any Error).self) { try await client("partial").likes() }
        await #expect(throws: SoundCloudError.self) { try await client("foreign").likes() }
    }
    @Test func accountWritesUseOnlyTheChosenTrackAndAccount() async throws {
        let api = client()
        try await api.setLiked(trackID: "42", userID: "7", liked: true)
        try await api.setLiked(trackID: "42", userID: "7", liked: false)
        await #expect(throws: SoundCloudError.self) { try await api.setLiked(trackID: "bad/path", userID: "7", liked: true) }
        await #expect(throws: SoundCloudError.self) { try await api.setLiked(trackID: "42", userID: "8", liked: true) }
    }
    @Test(arguments: [404, 405, 422]) func unsupportedWriteRouteUsesTheWebsiteAlternate(status: Int) async throws {
        let api = client("alternate-\(status)")
        try await api.setLiked(trackID: "42", userID: "7", liked: true)
        try await api.setLiked(trackID: "42", userID: "7", liked: false)
    }
    @Test(arguments: [401, 403, 429, 503]) func authLimitsAndServerFailuresNeverTryAnotherWriteRoute(status: Int) async {
        let expected: SoundCloudError = status == 401 ? .signedOut : .requestFailed(status)
        await #expect(throws: expected) { try await client("stop-\(status)").setLiked(trackID: "42", userID: "7", liked: true) }
    }
    @Test func successfulNonJSONWriteAcknowledgementIsNotRetried() async throws {
        try await client("success-text").setLiked(trackID: "42", userID: "7", liked: true)
    }
    @Test func theMeRouteCannotReplayAnotherAccountsQueuedChange() async {
        await #expect(throws: SoundCloudError.signedOut) {
            try await client("alternate-account").setLiked(trackID: "42", userID: "8", liked: true)
        }
    }
    @Test func bestAvailableAndDataSaverResolveDifferentSupportedRenditions() async throws {
        let api = client(), song = Song(id: "sc:42", title: "Fixture", artistLine: "Artist")
        let best = try await api.stream(for: song)
        let light = try await api.stream(for: song, quality: .dataSaver)
        #expect(best.isHLS)
        #expect(best.url.path.hasSuffix("full.m3u8"))
        #expect(!light.isHLS && light.isDataSaver)
        await #expect(throws: SoundCloudError.self) { try await api.stream(for: Song(id: "sc:43", title: "Preview", artistLine: "Artist")) }
    }
    @Test func aRejectedSessionDoesNotStopPublicSongsPlaying() async throws {
        // SoundCloud refuses every request that carries this session, as with one that has expired.
        let stream = try await client("session-rejected").stream(for: Song(id: "sc:42", title: "Fixture", artistLine: "Artist"))
        #expect(stream.isHLS)
        #expect(stream.url.path.hasSuffix("full.m3u8"))
    }
}

@Suite struct SoundCloudVerificationTests {
    @Test func aWriteChallengeResumesOnItsOwnAfterAWait() {
        var write = URLRequest(url: URL(string: "https://api-v2.soundcloud.com/users/7/track_likes/42")!)
        write.httpMethod = "PUT"
        let start = Date()
        var verification = SoundCloudVerification()
        verification.requireCheck(for: write, at: start)
        let early = verification.resumeWrites(now: start.addingTimeInterval(59), after: 60)
        #expect(!early)
        #expect(!verification.permits(write, checking: nil))
        let due = verification.resumeWrites(now: start.addingTimeInterval(60), after: 60)
        #expect(due)
        #expect(verification.id == nil && verification.blocked == nil)
        #expect(verification.permits(write, checking: nil))
        // Account and Likes-list challenges still wait for a deliberate check.
        for path in ["/me", "/users/7/track_likes"] {
            var other = SoundCloudVerification()
            other.requireCheck(for: URLRequest(url: URL(string: "https://api-v2.soundcloud.com" + path)!), at: start)
            let resumed = other.resumeWrites(now: start.addingTimeInterval(600), after: 60)
            #expect(!resumed && other.blocked != nil)
        }
    }

    @Test func verificationOnlyOpensPublicSoundCloudTrackLinks() {
        let valid = URL(string: "https://soundcloud.com/fixture-artist/test_song")
        #expect(SoundCloudRules.verificationTrackURL(valid) == valid)
        for url in ["https://soundcloud.com.invalid/a/b", "http://soundcloud.com/a/b",
                    "https://soundcloud.com/a/b?secret=value", "https://soundcloud.com/a/b/c",
                    "https://soundcloud.com/a/b%2Fc", "https://name@soundcloud.com/a/b"] {
            #expect(SoundCloudRules.verificationTrackURL(URL(string: url)) == nil)
        }
    }

    @Test func onlyTheCurrentBrowserCheckCanResumeWrites() throws {
        let me = URLRequest(url: URL(string: "https://api-v2.soundcloud.com/me")!)
        var write = URLRequest(url: URL(string: "https://api-v2.soundcloud.com/users/7/track_likes/42")!)
        write.httpMethod = "PUT"
        var verification = SoundCloudVerification()
        verification.requireCheck(for: write)
        let first = try #require(verification.id)
        #expect(!verification.permits(me, checking: nil))
        #expect(!verification.permits(write, checking: first))
        #expect(!verification.permits(write, checking: nil))
        #expect(verification.permits(me, checking: first))
        verification.requireCheck(for: write)
        let second = try #require(verification.id)
        #expect(!verification.permits(me, checking: first))
        #expect(throws: CancellationError.self) { try verification.confirm(first, owner: "7", expected: "7") }
        #expect(throws: SoundCloudError.signedOut) { try verification.confirm(second, owner: "8", expected: "7") }
        #expect(verification.id == second)
        try verification.confirm(second, owner: "7", expected: "7")
        #expect(verification.permits(write, checking: nil))
        #expect(!verification.permits(me, checking: second))
    }

    @Test func accountCheckThenLikesChallengeRequiresAnotherDeliberateAction() throws {
        let me = URLRequest(url: URL(string: "https://api-v2.soundcloud.com/me")!)
        for method in ["GET", "PUT", "DELETE"] {
            var likes = URLRequest(url: URL(string: "https://api-v2.soundcloud.com/users/7/track_likes")!)
            likes.httpMethod = method
            var verification = SoundCloudVerification()
            #expect(verification.shouldCheckAccount(manual: false))
            verification.requireCheck(for: me)
            #expect(verification.blocked == .account)
            let check = try #require(verification.id)
            try verification.confirm(check, owner: "7", expected: "7")
            #expect(verification.blocked == nil)
            verification.requireCheck(for: likes)
            #expect(verification.blocked == (method == "GET" ? .readLikes : .saveLikes))
            #expect(!verification.shouldCheckAccount(manual: false))
            #expect(verification.shouldCheckAccount(manual: true))
            #expect(!verification.permits(likes, checking: nil))
            #expect(!verification.permits(me, checking: check))
        }
    }

    @Test func onlyTrustedAccountPagesCanResume() {
        for url in ["https://soundcloud.com/", "https://m.soundcloud.com/signin", "https://www.soundcloud.com/"] {
            #expect(SoundCloudRules.isAccountPage(URL(string: url)))
        }
        for url in ["http://soundcloud.com/", "https://soundcloud.com.example.org", "https://captcha-delivery.com/",
                    "https://example.org@soundcloud.com", "https://soundcloud.com:1234/"] {
            #expect(!SoundCloudRules.isAccountPage(URL(string: url)))
        }
    }
}
