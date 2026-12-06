import Foundation
import Testing
@testable import KodaCore

@Suite struct SoundCloudRulesTests {
    @Test(arguments: ["soundcloud.com", ".soundcloud.com", "m.soundcloud.com", ".m.soundcloud.com", "secure.soundcloud.com"])
    func signInAcceptsDesktopAndMobileSoundCloudSessions(domain: String) throws {
        let cookie = try #require(HTTPCookie(properties: [
            .name: "oauth_token", .value: "test%2Dsession", .domain: domain, .path: "/"
        ]))
        #expect(SoundCloudRules.sessionTokens(from: [cookie, cookie]) == ["test-session"])
    }

    @Test func unrelatedOrExpiredCookiesCannotCompleteSignIn() throws {
        let impostor = try #require(HTTPCookie(properties: [
            .name: "oauth_token", .value: "test-session", .domain: "soundcloud.com.evil.test", .path: "/"
        ]))
        let unrelated = try #require(HTTPCookie(properties: [
            .name: "other_session", .value: "test-session", .domain: "soundcloud.com", .path: "/"
        ]))
        let expired = try #require(HTTPCookie(properties: [
            .name: "oauth_token", .value: "test-session", .domain: "m.soundcloud.com", .path: "/",
            .expires: Date(timeIntervalSince1970: 0)
        ]))
        #expect(SoundCloudRules.sessionTokens(from: [impostor, unrelated, expired]).isEmpty)
    }

    @Test func mobileSessionKeepsItsIssuingClientAndMalformedClaimsAreIgnored() throws {
        let identifier = "MobileClient0123456789ABCDEF"
        let payload = try JSONSerialization.data(withJSONObject: ["client_id": identifier])
            .base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        #expect(SoundCloudRules.sessionClientID("header.\(payload).signature") == identifier)
        #expect(SoundCloudRules.sessionClientID("legacy-session") == nil)
        #expect(SoundCloudRules.sessionClientID("header.invalid.signature") == nil)
        let invalid = Data(#"{"client_id":"https://evil.test"}"#.utf8).base64EncodedString()
        #expect(SoundCloudRules.sessionClientID("header.\(invalid).signature") == nil)
    }

    @Test func likeTimestampsUseTheServerDateAndNotTheTracksUploadDate() {
        #expect(SoundCloudRules.likeDate("2026/12/05 23:00:00 +0000") == SoundCloudRules.likeDate("2026-12-05T23:00:00Z"))
        #expect(SoundCloudRules.likeDate("2026-12-05T23:00:00.000Z") == SoundCloudRules.likeDate("2026-12-05T23:00:00Z"))
        #expect(SoundCloudRules.likeDate("not a date") == nil)
    }
    @Test func profileAndMediaHostsAreBounded() throws {
        #expect(try SoundCloudRules.profileURL("https://soundcloud.com/example/likes").absoluteString == "https://soundcloud.com/example")
        for input in ["http://soundcloud.com/example", "https://evil.test/example", "https://soundcloud.com@evil.test/example", "https://soundcloud.com/you/likes"] {
            #expect(throws: SoundCloudError.self) { try SoundCloudRules.profileURL(input) }
        }
        #expect(SoundCloudRules.mediaURL("https://playback.media-streaming.soundcloud.cloud/stream.m3u8") != nil)
        #expect(SoundCloudRules.mediaURL("https://cf-media.sndcdn.com/stream.mp3") != nil)
        #expect(SoundCloudRules.mediaURL("https://preview.sndcdn.com/preview/audio") == nil)
        #expect(SoundCloudRules.mediaURL("https://sndcdn.com.evil.test/audio") == nil)
    }

    @Test func theBestFullAudioWinsInsteadOfTheFirstProgressiveStream() throws {
        func rendition(_ preset: String, _ protocolName: String, _ mime: String, _ milliseconds: Int = 120000) -> JSON {
            JSON(["preset": preset, "format": ["protocol": protocolName, "mime_type": mime], "duration": milliseconds])
        }
        let aac = try #require(SoundCloudRules.renditionScore(rendition("aac_256k", "hls", "audio/mp4"), durationMS: 120000))
        let mp3 = try #require(SoundCloudRules.renditionScore(rendition("mp3_128k", "progressive", "audio/mpeg"), durationMS: 120000))
        #expect(aac > mp3)
        #expect(SoundCloudRules.renditionScore(rendition("aac_256k", "hls", "audio/mp4", 30000), durationMS: 120000) == nil)
        #expect(SoundCloudRules.renditionScore(rendition("aac_256k", "ctr-hls", "audio/mp4"), durationMS: 120000) == nil)
        #expect(SoundCloudRules.renditionScore(rendition("opus_160k", "hls", "audio/ogg"), durationMS: 120000) == nil)
    }

    @Test func originalArtworkAndSoundCloudIdentitySurvivePersistence() throws {
        let parsed = try #require(SoundCloudRules.song(JSON(["id": 123, "title": "Still Life", "user": ["username": "Kane Parsons"],
            "artwork_url": "https://i1.sndcdn.com/art-large.jpg", "permalink_url": "https://soundcloud.com/kane/still-life", "duration": 278000])))
        #expect(parsed.id == "sc:123")
        #expect(parsed.artwork?.url.absoluteString == "https://i1.sndcdn.com/art-original.jpg")
        #expect(SoundCloudRules.artworkURLs(parsed.artwork!.url).last?.absoluteString.contains("t500x500") == true)
        let restored = try JSONDecoder().decode(Song.self, from: JSONEncoder().encode(parsed))
        #expect(restored == parsed)
        #expect(restored.shareURL?.host == "soundcloud.com")
        let old = Data(#"{"id":"youtube-id","title":"Song","artistLine":"Artist","artists":[],"isVideo":false}"#.utf8)
        #expect(try JSONDecoder().decode(Song.self, from: old).soundCloud == nil)
    }

    @Test func fallbackRejectsWrongVersionsAndShortPreviews() {
        let original = Song(id: "sc:123", title: "Still Life", artistLine: "Kane Parsons", duration: 278)
        let exact = Song(id: "youtube", title: "Still Life (Official Audio)", artistLine: "Kane Parsons", duration: 278)
        let live = Song(id: "live", title: "Still Life Live", artistLine: "Kane Parsons", duration: 278)
        let preview = Song(id: "preview", title: "Still Life", artistLine: "Kane Parsons", duration: 30)
        #expect(SoundCloudRules.fallbackMatch(original: original, candidates: [live, preview, exact])?.id == exact.id)
        #expect(SoundCloudRules.fallbackMatch(original: original, candidates: [live, preview]) == nil)
        var prefixed = original
        prefixed.title = "Kane Parsons – Still Life"
        #expect(SoundCloudRules.fallbackMatch(original: prefixed, candidates: [exact])?.id == exact.id)
    }
}

@MainActor @Suite struct SoundCloudSyncTests {
    private let original = Song(id: "sc:1918400846", title: "Still Life", artistLine: "Kane Parsons")

    private func snapshot(_ songs: [Song]) -> SoundCloudSnapshot {
        SoundCloudSnapshot(profile: SoundCloudProfile(id: "7", name: "Fixture", url: URL(string: "https://soundcloud.com/fixture")!, reportedLikes: songs.count), songs: songs)
    }

    @Test func aNewerSoundCloudLikeSupersedesAnAlreadySentUnlike() {
        let library = Library(directory: nil)
        var mirror = AccountMirror()
        let start = Date(timeIntervalSince1970: 1_000_000)
        library.reconcile(with: AccountLibrary(liked: [original]), mirror: &mirror, at: start)
        library.setLiked(original, false)
        mirror.queue(.liked(original, false))
        mirror.sent(.liked(original, false), at: start)
        var stale = snapshot([original])
        stale.likeDates = [original.id: start - 60]
        stale.confirmPendingLikes(in: &mirror, captured: [])
        library.reconcile(with: AccountLibrary(liked: stale.songs), mirror: &mirror, at: start + 5)
        #expect(!library.isLiked(original))
        var newer = snapshot([original])
        newer.likeDates = [original.id: start + 10]
        newer.confirmPendingLikes(in: &mirror, captured: [])
        library.reconcile(with: AccountLibrary(liked: newer.songs), mirror: &mirror, at: start + 15)
        #expect(library.isLiked(original))
        #expect(mirror.settling.isEmpty)
    }

    @Test func aServerTimestampNeverCancelsANewerQueuedUnlike() {
        var mirror = AccountMirror()
        let start = Date(timeIntervalSince1970: 1_000_000)
        mirror.queue(.liked(original, false))
        mirror.sent(.liked(original, false), at: start)
        mirror.queue(.liked(original, false))
        var newer = snapshot([original])
        newer.likeDates = [original.id: start + 10]
        let captured = mirror.pending
        newer.confirmPendingLikes(in: &mirror, captured: captured)
        #expect(mirror.pending == captured)
    }

    @Test func aRemoteLikeConfirmsAnUnacknowledgedLocalLike() throws {
        let library = Library(directory: nil)
        var mirror = AccountMirror()
        library.setLiked(original, true)
        mirror.queue(.liked(original, true))
        // A request timed out, or the listener made the same Like on SoundCloud.
        mirror = try JSONDecoder().decode(AccountMirror.self, from: JSONEncoder().encode(mirror))
        let captured = mirror.pending, incoming = snapshot([original])
        incoming.confirmPendingLikes(in: &mirror, captured: captured)
        library.reconcile(with: AccountLibrary(liked: incoming.songs), mirror: &mirror)
        #expect(mirror.pending.isEmpty)
        #expect(mirror.settling.isEmpty)
        #expect(library.isLiked(original))
    }

    @Test func aRemoteUnlikeConfirmsAPendingUnlikeWithoutDroppingOtherWrites() {
        var mirror = AccountMirror()
        mirror.queue(.liked(original, false))
        let another = Song(id: "sc:42", title: "Another", artistLine: "Artist")
        mirror.queue(.liked(another, true))
        let captured = mirror.pending
        snapshot([]).confirmPendingLikes(in: &mirror, captured: captured)
        #expect(mirror.pending == [.liked(another, true)])
    }

    @Test func aStaleReadCannotConfirmANewerOppositeEditOrADifferentProvider() {
        var mirror = AccountMirror()
        mirror.queue(.liked(original, true))
        let captured = mirror.pending
        mirror.queue(.liked(original, false))
        snapshot([original]).confirmPendingLikes(in: &mirror, captured: captured)
        #expect(mirror.pending == [.liked(original, false)])
        let youtube = Song(id: "youtube", title: "Still Life", artistLine: "Kane Parsons")
        mirror.queue(.liked(youtube, true))
        let next = mirror.pending
        snapshot([original, youtube]).confirmPendingLikes(in: &mirror, captured: next)
        #expect(mirror.pending.contains(.liked(original, false)))
        #expect(mirror.pending.contains(.liked(youtube, true)))
    }

    @Test func omittedUploadsCannotFalselyConfirmAnUnlike() {
        var mirror = AccountMirror()
        mirror.queue(.liked(original, false))
        let captured = mirror.pending
        var omitted = snapshot([])
        omitted.profile.reportedLikes = 1
        omitted.confirmPendingLikes(in: &mirror, captured: captured)
        #expect(mirror.pending == captured)
        omitted.profile.reportedLikes = nil
        omitted.confirmPendingLikes(in: &mirror, captured: captured)
        #expect(mirror.pending == captured)
        mirror.queue(.liked(original, true))
        let like = mirror.pending
        var present = snapshot([original])
        present.profile.reportedLikes = 1443
        present.confirmPendingLikes(in: &mirror, captured: like)
        #expect(mirror.pending.isEmpty)
    }

    @Test func anUnconfirmedLikeSurvivesAnEmptyReadAndLaterUnlikeStillWins() {
        let library = Library(directory: nil)
        var mirror = AccountMirror()
        library.setLiked(original, true)
        mirror.queue(.liked(original, true))
        let captured = mirror.pending
        snapshot([]).confirmPendingLikes(in: &mirror, captured: captured)
        library.reconcile(with: AccountLibrary(), mirror: &mirror)
        #expect(mirror.pending == captured)
        #expect(library.isLiked(original))
        library.setLiked(original, false)
        mirror.queue(.liked(original, false))
        let next = mirror.pending
        snapshot([original]).confirmPendingLikes(in: &mirror, captured: next)
        library.reconcile(with: AccountLibrary(liked: [original]), mirror: &mirror)
        #expect(!library.isLiked(original))
        #expect(mirror.pending == next)
    }

    @Test func largeSoundCloudAndYouTubeLibrariesDoNotEraseEachOther() {
        let library = Library(directory: nil)
        let youtube = Song(id: "youtube", title: "YT", artistLine: "Artist")
        let uploads = (1...1443).map { Song(id: "sc:\($0)", title: "Upload \($0)", artistLine: "Artist") }
        var yt = AccountMirror(), sc = AccountMirror()
        library.reconcile(with: AccountLibrary(liked: [youtube]), mirror: &yt)
        library.reconcile(with: AccountLibrary(liked: uploads), mirror: &sc)
        library.reconcile(with: AccountLibrary(liked: [youtube]), mirror: &yt)
        #expect(library.liked.count == 1444)
        library.setLiked(uploads[0], false)
        sc.queue(.liked(uploads[0], false))
        library.reconcile(with: AccountLibrary(liked: uploads), mirror: &sc)
        #expect(!library.isLiked(uploads[0]))
        #expect(library.isLiked(youtube))
        #expect(library.liked.count == 1443)
    }
}
