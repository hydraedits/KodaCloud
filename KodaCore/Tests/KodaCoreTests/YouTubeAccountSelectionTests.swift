import Foundation
import Testing
@testable import KodaCore

private func accountChoiceFixture(selected: String = "1001||") -> [String: Any] {
    func item(_ name: String, _ id: String, _ user: Int, disabled: Bool = false) -> [String: Any] {
        ["accountItem": ["accountName": ["simpleText": name], "channelHandle": ["simpleText": "@" + name],
            "hasChannel": true, "isSelected": id == selected, "isDisabled": disabled,
            "serviceEndpoint": ["selectActiveIdentityEndpoint": ["supportedTokens": [
                ["datasyncIdToken": ["datasyncIdToken": id]],
                ["accountSigninToken": ["signinUrl": "/signin?authuser=\(user)&unused=fixture-secret"]]
            ]]]]]
    }
    return ["responseContext": ["serviceTrackingParams": [["params": [["key": "logged_in", "value": "1"]]]]],
        "actions": [["accountSectionListRenderer": ["header": ["googleAccountHeaderRenderer": ["email": ["simpleText": "first@example.test"]]],
            "contents": [item("personal", "1001||", 0), item("channel", "2002||1001", 0), item("unavailable", "2003||1001", 0, disabled: true)]]],
            ["accountSectionListRenderer": ["header": ["googleAccountHeaderRenderer": ["email": ["simpleText": "second@example.test"]]],
                "contents": [item("second", "3003||", 1)]]]]]
}

private final class AccountSelectionProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body: [String: Any] = ["responseContext": [:]]
        let scenario = request.value(forHTTPHeaderField: "X-Fixture") ?? ""
        if request.url!.path.contains("/like/") {
            #expect(request.value(forHTTPHeaderField: "X-Goog-AuthUser") == "1")
            #expect(request.value(forHTTPHeaderField: "X-Goog-PageId") == "2002")
            let data: Data? = request.httpBody ?? request.httpBodyStream.map { stream in
                stream.open(); defer { stream.close() }
                var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; result.append(buffer, count: n) }
                return result
            }
            let sent = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let context = sent?["context"] as? [String: Any]
            #expect((context?["user"] as? [String: String])?["onBehalfOfUser"] == "2002")
            body = ["status": "STATUS_SUCCEEDED"]
        } else if request.url!.path.hasSuffix("/accounts_list") {
            body = accountChoiceFixture(selected: scenario == "wrong" ? "1001||" : "2002||1001")
            if scenario == "misleading-checkmark" {
                body["responseContext"] = ["mainAppWebResponseContext": ["datasyncId": "1001||"]]
            }
        } else if request.url!.path.hasSuffix("/browse") {
            body = scenario == "empty" ? ["contents": ["gridRenderer": ["items": []]]] : ["unexpected": "not a library"]
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite struct YouTubeAccountSelectionTests {
    @Test func choicesKeepChannelsGroupedAndIgnoreOpaqueSigninData() throws {
        let choices = AccountPages.accountChoices(JSON(accountChoiceFixture()))
        #expect(choices.count == 4)
        #expect(choices[1].selection.pageID == "2002")
        #expect(choices[1].googleAccount == "first@example.test")
        #expect(choices[2].isDisabled)
        #expect(choices[3].selection.authUser == 1)
        #expect(choices[3].googleAccount == "second@example.test")
        let saved = try JSONEncoder().encode(choices[1].selection)
        #expect(!String(decoding: saved, as: UTF8.self).contains("fixture-secret"))
    }

    @Test func invalidRoutingCannotBecomeAChoice() {
        #expect(YouTubeAccountSelection(authUser: -1, datasyncId: "1001||") == nil)
        #expect(YouTubeAccountSelection(authUser: 0, datasyncId: "not-an-id||") == nil)
        #expect(YouTubeAccountSelection(authUser: 0, datasyncId: "||1001") == nil)
        #expect(YouTubeAccountSelection(authUser: 0, datasyncId: "1001||")?.pageID == nil)
    }

    private func client(_ scenario: String, selection: YouTubeAccountSelection) async -> YouTubeMusic {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AccountSelectionProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": scenario]
        let accounts = AccountSessions()
        await accounts.signIn(AccountSession(profileID: UUID(), cookies: YouTubeCookies(header: "SID=fixture; SAPISID=fixture"), selection: selection))
        return YouTubeMusic(session: URLSession(configuration: config), defaultsSuite: "account-choice-\(UUID())", accounts: accounts)
    }

    @Test func accountWritesCarryTheSelectedGoogleAccountAndChannel() async throws {
        let selection = try #require(YouTubeAccountSelection(authUser: 1, datasyncId: "2002||1001"))
        let api = await client("routing", selection: selection)
        try await api.setLiked(videoId: "fixture", liked: true)
        try await api.setLiked(videoId: "fixture", liked: false)
    }

    @Test func ignoredChannelSelectionMustFailValidation() async throws {
        let selection = try #require(YouTubeAccountSelection(authUser: 0, datasyncId: "2002||1001"))
        let correct = await client("correct", selection: selection)
        #expect(try await correct.validateAccountSelection(selection).name == "channel")
        let wrong = await client("wrong", selection: selection)
        await #expect(throws: MusicError.badResponse(200)) { _ = try await wrong.validateAccountSelection(selection) }
    }

    @Test func responseIdentityMustMatchEvenWhenACheckmarkDoes() async throws {
        let selection = try #require(YouTubeAccountSelection(authUser: 0, datasyncId: "2002||1001"))
        let api = await client("misleading-checkmark", selection: selection)
        await #expect(throws: MusicError.badResponse(200)) { _ = try await api.validateAccountSelection(selection) }
    }

    @Test func malformedPlaylistReadsAreNotEmptyLibraries() async throws {
        let selection = try #require(YouTubeAccountSelection(authUser: 0, datasyncId: "1001||"))
        let empty = await client("empty", selection: selection)
        #expect(try await empty.libraryPlaylists().isEmpty)
        let broken = await client("broken", selection: selection)
        await #expect(throws: MusicError.badResponse(200)) { _ = try await broken.libraryPlaylists() }
    }

    @Test func switchingRoutingInvalidatesOldResponsesAndPageCaches() async throws {
        let accounts = AccountSessions(), profile = UUID()
        let primary = try #require(YouTubeAccountSelection(authUser: 0, datasyncId: "1001||"))
        let channel = try #require(YouTubeAccountSelection(authUser: 0, datasyncId: "2002||1001"))
        let cookies = YouTubeCookies(header: "SID=fixture; SAPISID=fixture")
        await accounts.activate(AccountSession(profileID: profile, cookies: cookies, selection: primary))
        let ticket = try #require(await accounts.ticket()), scope = await accounts.cacheScope
        await accounts.activate(AccountSession(profileID: profile, cookies: cookies, selection: channel))
        await accounts.received(setCookie: ["SID=stale; Path=/"], for: ticket)
        #expect(await accounts.ticket()?.selection == channel)
        #expect(await accounts.cookies(for: profile)?["SID"] == "fixture")
        #expect(await accounts.cacheScope != scope)
    }

    @Test @MainActor func differentChannelsKeepTheirProfilesAndSavedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let roster = ProfileRoster(root: root)
        let original = roster.activeID
        let primary = try #require(YouTubeAccountSelection(authUser: 0, datasyncId: "1001||"))
        let channel = try #require(YouTubeAccountSelection(authUser: 0, datasyncId: "2002||1001"))
        _ = roster.addAccount(name: "Personal", handle: "@personal", photo: nil, datasyncId: primary.datasyncId, into: original, selection: primary)
        let saved = roster.folder(for: original).appending(path: "account.json")
        try Data("saved-outbox".utf8).write(to: saved)
        let destination = roster.accountDestination(selection: channel, handle: "@channel", into: original)
        #expect(destination == nil)
        let next = roster.addAccount(name: "Channel", handle: "@channel", photo: nil, datasyncId: channel.datasyncId, into: destination, selection: channel)
        #expect(next.id != original)
        #expect(try String(contentsOf: saved, encoding: .utf8) == "saved-outbox")
        let reopened = ProfileRoster(root: root)
        #expect(reopened.profile(next.id)?.youtubeAccount == channel)
        #expect(reopened.accountDestination(selection: primary, handle: "@personal", into: next.id) == original)
    }

    @Test func olderProfilesDecodeWithoutASelection() throws {
        let value = "{\"id\":\"\(UUID())\",\"kind\":\"youtube\",\"name\":\"Existing\"}"
        let profile = try JSONDecoder().decode(KodaProfile.self, from: Data(value.utf8))
        #expect(profile.isSignedIn && profile.youtubeAccount == nil)
    }
}
