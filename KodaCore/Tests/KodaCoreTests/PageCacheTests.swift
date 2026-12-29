import Foundation
import Testing
@testable import KodaCore

private actor Counter {
    private(set) var count = 0
    func next() -> Int { count += 1; return count }
}

/// Opens once, letting everything that waited through.
private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var arrivals = 0

    func pass() async {
        arrivals += 1
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func arrived(_ count: Int = 1) async throws {
        for _ in 0..<500 where arrivals < count { try await Task.sleep(for: .milliseconds(5)) }
        #expect(arrivals >= count)
    }
}

private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: "koda-pages-\(UUID())") }

@Suite struct PageCacheTests {
    @Test func aPageAskedForTwiceAtOnceIsOneRequest() async throws {
        let cache = PageCache(), counter = Counter(), gate = Gate()
        let load: @Sendable () async throws -> Int = { await gate.pass(); return await counter.next() }
        async let first = cache.value("album|1", load: load)
        try await gate.arrived()
        async let second = cache.value("album|1", load: load)
        try await Task.sleep(for: .milliseconds(20))
        await gate.open()
        #expect(try await first == 1)
        #expect(try await second == 1)
        #expect(await counter.count == 1)
    }

    @Test func aFailureIsNotKeptAndTheNextAskTriesAgain() async throws {
        let cache = PageCache()
        await #expect(throws: MusicError.network) { try await cache.value("a") { () -> Int in throw MusicError.network } }
        #expect(try await cache.value("a") { 2 } == 2)
    }

    @Test func requestsSentAsDifferentAccountsAreNotShared() async throws {
        let cache = PageCache(), counter = Counter(), gate = Gate()
        let load: @Sendable () async throws -> Int = { await gate.pass(); return await counter.next() }
        async let first = cache.value("a", epoch: 1, load: load)
        async let second = cache.value("a", epoch: 2, load: load)
        try await gate.arrived(2)
        await gate.open()
        #expect(try await Set([first, second]) == [1, 2])
    }

    @Test func aPageForgottenWhileItLoadedIsNotKept() async throws {
        let cache = PageCache(), gate = Gate()
        async let old = cache.value("p|playlist|PL1") { await gate.pass(); return 1 }
        try await gate.arrived()
        await cache.remove(endingWith: "|playlist|PL1")
        await gate.open()
        #expect(try await old == 1)
        #expect(try await cache.value("p|playlist|PL1") { 2 } == 2)
    }

    @Test func pullToRefreshAsksAgainButStillHasSomethingToShow() async throws {
        let cache = PageCache()
        _ = try await cache.value("a") { 1 }
        await cache.expireAll()
        let known: KnownPage<Int>? = await cache.known("a")
        #expect(known?.page == 1)
        #expect(known?.isFresh == false)
        #expect(try await cache.value("a") { 2 } == 2)
        #expect(await (cache.known("a") as KnownPage<Int>?)?.isFresh == true)
    }

    @Test func anOldPageIsKnownNotFreshAndNeverReplacesANewerOne() async throws {
        let cache = PageCache(lifetime: 600)
        await cache.keep(1, "a", date: Date(timeIntervalSinceNow: -3600))
        #expect(await (cache.known("a") as KnownPage<Int>?)?.isFresh == false)
        #expect(try await cache.value("a") { 2 } == 2)
        await cache.keep(1, "a", date: Date(timeIntervalSinceNow: -3600))
        #expect(await (cache.known("a") as KnownPage<Int>?)?.page == 2)
    }

    @Test func aDateAheadOfTheClockIsNotFresh() async {
        let cache = PageCache()
        await cache.keep(1, "a", date: Date(timeIntervalSinceNow: 86_400))
        #expect(await (cache.known("a") as KnownPage<Int>?)?.isFresh == false)
    }
}

@Suite struct PageStoreTests {
    private let song = Song(id: "s", title: "Song", artistLine: "Artist", artwork: Artwork(url: URL(string: "https://example.test/a")!, width: 10, height: 10))

    @Test func everyKindOfPageComesBackAsItWasSaved() async throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PageStore(directory: directory)
        let summary = AlbumSummary(id: "MPRE1", title: "Album", artistLine: "Artist")
        let album = AlbumPage(album: summary, description: "About", detailLine: "1 song", songs: [song], otherVersions: [summary], audioPlaylistId: "OLAK")
        let playlist = PlaylistPage(playlist: PlaylistSummary(id: "PL1", title: "Mix"), author: "Me", detailLine: nil, description: nil,
                                    songs: [song], continuation: "next", isEditable: true, setVideoIds: ["set", nil])
        let artist = ArtistPage(artist: ArtistSummary(id: "UC1", name: "Artist"), description: nil, banner: nil, topSongs: [song], allSongsPlaylistId: nil,
                                albums: [summary], singles: [], featuredOn: [], similar: [], subscribers: "1M")
        let shelves = ShelfPage(shelves: [Shelf(title: "Shelf", items: [.song(song), .album(summary)])], moods: [Mood(title: "Chill", browseId: "m", params: "p")])
        await store.save(album, "a", in: "one")
        await store.save(playlist, "b", in: "one")
        await store.save(artist, "c", in: "one")
        await store.save(shelves, "d", in: "one")
        // Read by another launch.
        let later = PageStore(directory: directory)
        #expect(later.load(AlbumPage.self, "a", in: "one")?.page == album)
        #expect(later.load(PlaylistPage.self, "b", in: "one")?.page == playlist)
        #expect(later.load(ArtistPage.self, "c", in: "one")?.page == artist)
        #expect(later.load(ShelfPage.self, "d", in: "one")?.page == shelves)
        #expect(await later.size() > 0)
        #expect(await later.size() == store.size())
    }

    @Test func pagesBelongToTheirFolder() async {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PageStore(directory: directory)
        await store.save(1, "a", in: "one-x")
        await store.save(2, "a", in: "two-x")
        #expect(store.load(Int.self, "a", in: "one-x")?.page == 1)
        #expect(store.load(Int.self, "a", in: "public") == nil)
        await store.remove(foldersStartingWith: "one")
        #expect(store.load(Int.self, "a", in: "one-x") == nil)
        #expect(store.load(Int.self, "a", in: "two-x")?.page == 2)
        await store.remove("a")
        #expect(store.load(Int.self, "a", in: "two-x") == nil)
    }

    @Test func aPageFetchedBeforeARemovalIsNotSavedAfterIt() async {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PageStore(directory: directory)
        let before = await store.removals
        await store.removeAll()
        await store.save(1, "a", in: "one", unlessRemovedSince: before)
        #expect(store.load(Int.self, "a", in: "one") == nil)
        #expect(await store.size() == 0)
        await store.save(1, "a", in: "one", unlessRemovedSince: await store.removals)
        #expect(store.load(Int.self, "a", in: "one")?.page == 1)
    }

    @Test func oldOrUnreadablePagesAreAsIfThereWereNone() async throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PageStore(directory: directory, lifetime: 60)
        await store.save(1, "old", in: "one", date: Date(timeIntervalSinceNow: -120))
        #expect(store.load(Int.self, "old", in: "one") == nil)
        await store.save("text", "changed", in: "one")
        #expect(store.load(Int.self, "changed", in: "one") == nil)
    }

    @Test func theLongestUnseenGoFirstWhenItIsFull() async throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PageStore(directory: directory, sizeLimit: 20_000)
        let page = String(repeating: "x", count: 4000)
        for index in 0..<8 {
            await store.save(page, "\(index)", in: "one")
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(await store.size() <= 20_000)
        #expect(store.load(String.self, "0", in: "one") == nil)
        #expect(store.load(String.self, "7", in: "one") != nil)
        #expect(await PageStore(directory: directory).size() == store.size())
    }
}

/// Answers every browse with an empty page, counting them. `X-Fixture` names the test, since the
/// protocol is shared by all of them.
private final class SavedPageProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var requests: [String: Int] = [:]
    static func count(_ fixture: String) -> Int { lock.withLock { requests[fixture] ?? 0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if request.url!.path.hasSuffix("/browse") {
            let fixture = request.value(forHTTPHeaderField: "X-Fixture") ?? ""
            Self.lock.withLock { Self.requests[fixture, default: 0] += 1 }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"contents":{}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct SavedPagesTests {
    private let mood = Mood(title: "Chill", browseId: "moods", params: "chill")
    private let cookies = YouTubeCookies(header: "SID=fixture; SAPISID=fixture")

    private func client(_ fixture: String, _ directory: URL, accounts: AccountSessions = AccountSessions()) -> YouTubeMusic {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SavedPageProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": fixture]
        return YouTubeMusic(session: URLSession(configuration: config), defaultsSuite: "saved-pages-\(UUID())", accounts: accounts, pagesDirectory: directory)
    }

    /// Saving happens behind the page, so it is waited for.
    private func saved(_ music: YouTubeMusic) async throws {
        for _ in 0..<400 where await music.savedPagesSize() == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await music.savedPagesSize() > 0)
    }

    @Test func aCategoryIsKnownAfterARelaunchWithoutAsking() async throws {
        let directory = folder(), fixture = UUID().uuidString
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = client(fixture, directory)
        #expect(await first.known(.mood(mood)) == nil)
        _ = try await first.mood(mood)
        try await saved(first)
        let second = client(fixture, directory)
        #expect(await second.known(.mood(mood))?.isFresh == true)
        _ = try await second.mood(mood)
        #expect(SavedPageProtocol.count(fixture) == 1)
        await second.clearPageCache()
        #expect(await second.known(.mood(mood))?.isFresh == false)
        _ = try await second.mood(mood)
        #expect(SavedPageProtocol.count(fixture) == 2)
        await second.clearSavedPages()
        #expect(await second.known(.mood(mood)) == nil)
        #expect(await second.savedPagesSize() == 0)
    }

    @Test func anAccountsPagesAreItsOwnAndLeaveWithIt() async throws {
        let directory = folder(), fixture = UUID().uuidString
        defer { try? FileManager.default.removeItem(at: directory) }
        let mine = UUID(), other = UUID(), accounts = AccountSessions()
        let music = client(fixture, directory, accounts: accounts)
        await accounts.activate(AccountSession(profileID: mine, cookies: cookies))
        _ = try await music.mood(mood)
        try await saved(music)
        await accounts.activate(AccountSession(profileID: other, cookies: cookies))
        #expect(await music.known(.mood(mood)) == nil, "another account")
        await accounts.deactivate()
        #expect(await music.known(.mood(mood)) == nil, "a profile without one")
        // The next launch, still signed in.
        let later = AccountSessions()
        let relaunched = client(fixture, directory, accounts: later)
        #expect(await relaunched.known(.mood(mood)) == nil, "before the session is read")
        await later.activate(AccountSession(profileID: mine, cookies: cookies))
        #expect(await relaunched.known(.mood(mood)) != nil)
        await later.forget(mine)
        await relaunched.forgetPages(of: mine)
        await later.signIn(AccountSession(profileID: mine, cookies: cookies))
        #expect(await relaunched.known(.mood(mood)) == nil, "signed out and in again")
        #expect(await relaunched.savedPagesSize() == 0)
    }

    @Test func eachChannelOfALoginHasItsOwnFolder() async throws {
        let accounts = AccountSessions(), profile = UUID()
        await accounts.activate(AccountSession(profileID: profile, cookies: cookies, selection: YouTubeAccountSelection(authUser: 0, datasyncId: "1001||")))
        let first = await accounts.pageScope
        await accounts.activate(AccountSession(profileID: profile, cookies: cookies, selection: YouTubeAccountSelection(authUser: 0, datasyncId: "2002||1001")))
        let second = await accounts.pageScope
        #expect(first.folder != second.folder)
        #expect(first.folder.hasPrefix(profile.uuidString) && second.folder.hasPrefix(profile.uuidString))
    }

    @Test func aSwitchAndBackIsStillNoticed() async {
        let accounts = AccountSessions(), profile = UUID()
        let session = AccountSession(profileID: profile, cookies: cookies)
        await accounts.activate(session)
        let before = await accounts.pageScope
        await accounts.activate(session)
        #expect(await accounts.pageScope == before, "the same session again changes nothing")
        await accounts.deactivate()
        await accounts.activate(session)
        let after = await accounts.pageScope
        #expect(after.key == before.key)
        #expect(after != before)
    }

    @Test func aPlaylistEditedOrDeletedIsForgottenEverywhere() async throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let music = client(UUID().uuidString, directory)
        let page = PlaylistPage(playlist: PlaylistSummary(id: "PL1", title: "Mix"), author: nil, detailLine: nil, description: nil, songs: [], continuation: nil)
        await music.savedPages?.save(page, PageKey.playlist("PL1").name, in: PageScope.publicFolder)
        #expect(await music.known(.playlist("PL1")) != nil)
        await music.forgetPlaylist("PL1")
        #expect(await music.known(.playlist("PL1")) == nil)
    }
}

@Suite struct CoverLoadingTests {
    @Test func nearbySizesShareOneDownload() {
        // A row and the colours; cards on Home and in shelves; a page's header and an artist's portrait.
        #expect(Artwork.step(for: 144) == Artwork.step(for: 200))
        #expect(Artwork.step(for: 420) == Artwork.step(for: 468))
        #expect(Artwork.step(for: 744) == Artwork.step(for: 792))
        #expect(Artwork.step(for: 320) == 320)
        #expect(Artwork.step(for: 4096) == 4096)
    }

    @Test func theSizeAnAddressAsksForIsReadBack() {
        func asked(_ string: String) -> Int? { Artwork(url: URL(string: string)!).askedPixels }
        #expect(asked("https://lh3.googleusercontent.com/abcs120xyz=w468-h468-l90-rj") == 468)
        #expect(asked("https://yt3.ggpht.com/tok=s300-c-k") == 300)
        #expect(asked("https://lh3.googleusercontent.com/abc=w720-l90-rj") == nil)
        #expect(asked("https://i.ytimg.com/vi/x/hqdefault.jpg?w=100") == nil)
    }

    @Test func whatScrollingDownShowsComesFirst() {
        func item(_ name: String) -> MusicItem {
            .album(AlbumSummary(id: name, title: name, artistLine: "", artwork: Artwork(url: URL(string: "https://example.test/\(name)")!)))
        }
        let shelves = [Shelf(title: "One", items: ["a", "b", "c"].map(item)), Shelf(title: "Two", items: ["d", "a", "e"].map(item))]
        #expect(ShelfPage.coversAhead(shelves, across: 2).map(\.url.lastPathComponent) == ["a", "b", "d", "c", "e"])
    }

    @Test func aSmallSoundCloudCoverTriesTheSmallCopyFirst() {
        let art = URL(string: "https://i1.sndcdn.com/artworks-abc-0-large.jpg")!
        let small = SoundCloudRules.artworkURLs(art, pixels: 200), large = SoundCloudRules.artworkURLs(art, pixels: 1200)
        #expect(small.first?.absoluteString.contains("t500x500") == true)
        #expect(large.first?.absoluteString.contains("original") == true)
        #expect(Set(small) == Set(large))
        let other = URL(string: "https://example.test/a.jpg")!
        #expect(SoundCloudRules.artworkURLs(other, pixels: 200) == [other])
    }

    @Test func fetchingAheadGivesWayToTheConnectionAndTheBattery() {
        func allowance(constrained: Bool = false, expensive: Bool = false, lowPower: Bool = false) -> PrefetchAllowance {
            PrefetchAllowance(isConstrained: constrained, isExpensive: expensive, isLowPower: lowPower)
        }
        #expect(allowance().pages)
        #expect(allowance(constrained: true).covers == 0)
        #expect(!allowance(expensive: true).pages && allowance(expensive: true).covers > 0)
        #expect(allowance(lowPower: true) == allowance(expensive: true))
        #expect(allowance(constrained: true, expensive: true, lowPower: true).covers == 0)
    }
}
