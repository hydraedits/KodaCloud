import Foundation
import Testing
@testable import KodaCore

/// Answers InnerTube calls from what a test says, and counts them.
private final class FakeYouTube: URLProtocol, @unchecked Sendable {
    struct Script: Sendable {
        var suggestions = "{}"
        var search = "{}"
        var searchStatus = 200
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var scripts: [String: Script] = [:]
    nonisolated(unsafe) private static var asked: [String: [String]] = [:]

    static func client(_ script: Script, pages: URL? = nil) -> (music: YouTubeMusic, id: String, suite: String) {
        let id = UUID().uuidString
        lock.withLock { scripts[id] = script }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeYouTube.self]
        config.httpAdditionalHeaders = ["X-Fake": id]
        let suite = "koda.faster-\(id)"
        return (YouTubeMusic(session: URLSession(configuration: config), defaultsSuite: suite, pagesDirectory: pages), id, suite)
    }

    /// The endpoints asked for, the identity's aside.
    static func calls(_ id: String) -> [String] { lock.withLock { asked[id] ?? [] }.filter { $0 != "visitor_id" } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Fake") ?? "", endpoint = request.url!.lastPathComponent
        let script = Self.lock.withLock { () -> Script in
            Self.asked[id, default: []].append(endpoint)
            return Self.scripts[id] ?? Script()
        }
        var status = 200, body = #"{"responseContext":{"visitorData":"fixture-visitor"}}"#
        if endpoint == "get_search_suggestions" { body = script.suggestions }
        if endpoint == "search" { (status, body) = (script.searchStatus, script.search) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func artistRow(_ name: String, id: String, label: String = "Artist") -> String {
    #"{"musicResponsiveListItemRenderer":{"thumbnail":{"thumbnails":[{"url":"https://example.test/\#(id).jpg","width":120,"height":120}]},"navigationEndpoint":{"browseEndpoint":{"browseId":"\#(id)","browseEndpointContextSupportedConfigs":{"browseEndpointContextMusicConfig":{"pageType":"MUSIC_PAGE_TYPE_ARTIST"}}}},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"\#(name)"}]}}},{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"\#(label)"}]}}}]}}"#
}

private func songRow(_ title: String, id: String, artist: String) -> String {
    #"{"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"\#(id)"},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"\#(title)"}]}}},{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Song"},{"text":" • "},{"text":"\#(artist)"}]}}}]}}"#
}

private func suggestionsAnswer(queries: [String], rows: [String]) -> String {
    let texts = queries.map { #"{"searchSuggestionRenderer":{"suggestion":{"runs":[{"text":"\#($0)"}]}}}"# }
    return #"{"contents":[{"searchSuggestionsSectionRenderer":{"contents":[\#(texts.joined(separator: ","))]}},{"searchSuggestionsSectionRenderer":{"contents":[\#(rows.joined(separator: ","))]}}]}"#
}

private func searchAnswer(_ rows: [String]) -> String { #"{"musicShelfRenderer":{"contents":[\#(rows.joined(separator: ","))]}}"# }

@Suite struct SearchSuggestionTests {
    @Test func suggestionsCarryTheSongsAndArtistsTheyMean() async throws {
        let answer = suggestionsAnswer(queries: ["made up band", "made up song"], rows: [
            artistRow("Made Up Band", id: "UCband"), songRow("Made Up Song", id: "video1", artist: "Made Up Band"),
            artistRow("Somebody", id: "UCuser", label: "Profile"), songRow("Made Up Song", id: "video1", artist: "Made Up Band"),
        ])
        let (music, id, suite) = FakeYouTube.client(.init(suggestions: answer))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let found = try await music.searchSuggestions("made up")
        #expect(found.queries == ["made up band", "made up song"])
        // A listener's profile isn't music, and nothing is said twice.
        #expect(found.items.map(\.id) == ["r:UCband", "s:video1"])
        #expect(FakeYouTube.calls(id) == ["get_search_suggestions"])
    }

    @Test func theFirstMatchIsTheCardOnTopAndNotRepeatedBelow() {
        let artist = ArtistSummary(id: "UC1", name: "A"), song = Song(id: "v", title: "T", artistLine: "B")
        let theirs = Song(id: "x", title: "X", artistLine: "A", artists: [ArtistRef(id: "UC1", name: "A")])
        let video = Song(id: "w", title: "V", artistLine: "A", isVideo: true), album = AlbumSummary(id: "M", title: "L", artistLine: "A")
        let found = SearchSuggestions(items: [.artist(artist), .song(song), .song(theirs), .song(video), .album(album)]).results
        #expect(found.top == .artist(artist))
        #expect(found.artists.isEmpty)
        #expect(found.songs == [song])
        #expect(found.topSongs == [theirs])
        #expect(found.videos == [video])
        #expect(found.albums == [album])
        #expect(SearchSuggestions(items: [.song(song)]).results.songs.isEmpty)
        #expect(SearchSuggestions().results.isEmpty)
    }

    @Test func aPortraitTakesOneLightRequestAndNoSearch() async throws {
        let answer = suggestionsAnswer(queries: [], rows: [artistRow("Somebody Else", id: "UCother"), artistRow("ROSALÍA", id: "UCright")])
        let (music, id, suite) = FakeYouTube.client(.init(suggestions: answer))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        #expect(try await music.categoryPortrait(for: "Rosalia")?.url.absoluteString == "https://example.test/UCright.jpg")
        #expect(FakeYouTube.calls(id) == ["get_search_suggestions"])
    }
}

@Suite struct KeptSearchTests {
    private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: "koda-searches-\(UUID())") }

    private func files(_ directory: URL) -> [String] {
        (FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .map(\.lastPathComponent).filter { $0.hasSuffix(".json") }
    }

    /// Pages are written behind the answer.
    private func written(_ directory: URL, _ count: Int) async throws {
        for _ in 0..<400 where files(directory).count < count { try await Task.sleep(for: .milliseconds(5)) }
        #expect(files(directory).count == count)
    }

    @Test func aSearchIsAskedOnceAndIsThereAfterARelaunch() async throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = FakeYouTube.Script(search: searchAnswer([songRow("Song", id: "v1", artist: "Band")]))
        let (music, id, suite) = FakeYouTube.client(script, pages: directory)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let first = try await music.results(for: "Some  Song ", saves: true)
        #expect(first.songs.map(\.id) == ["v1"])
        // However it is typed the second time.
        #expect(try await music.results(for: "some song", saves: true) == first)
        #expect(FakeYouTube.calls(id) == ["search"])
        #expect(await music.known(.search("some song", filter: .songs)) == nil)
        try await written(directory, 1)
        let (again, secondID, secondSuite) = FakeYouTube.client(.init(searchStatus: 403), pages: directory)
        defer { UserDefaults.standard.removePersistentDomain(forName: secondSuite) }
        #expect(await again.known(.search("some song"))?.page == first)
        #expect(FakeYouTube.calls(secondID).isEmpty)
    }

    @Test func withHistoryOffNothingIsWritten() async throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (music, _, suite) = FakeYouTube.client(.init(search: searchAnswer([songRow("Song", id: "v1", artist: "Band")])), pages: directory)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        _ = try await music.results(for: "secret", saves: false)
        #expect(await music.known(.search("secret"))?.isFresh == true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(files(directory).isEmpty)
    }

    @Test func clearingTheHistoryTakesTheResultsButNotThePages() async throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PageStore(directory: directory)
        await store.save(ShelfPage(shelves: [], moods: []), PageKey.mood(Mood(title: "m", browseId: "m", params: nil)).name, in: "one")
        for query in ["a", "b"] { await store.save(SearchResults.empty, PageKey.search(query).name, in: "one") }
        await store.save(SearchResults.empty, PageKey.search("a", filter: .songs).name, in: "two")
        #expect(files(directory).filter { $0.hasPrefix("search-") }.count == 3)
        await store.removeSearches()
        #expect(files(directory).count == 1)
        #expect(!files(directory)[0].hasPrefix("search-"))
        #expect(await store.size() > 0)
    }

    @Test func oneSearchIsForgottenHoweverItWasNarrowed() async throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (music, _, suite) = FakeYouTube.client(.init(search: searchAnswer([songRow("Song", id: "v1", artist: "Band")])), pages: directory)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        for filter in [SearchFilter.all, .songs] { _ = try await music.results(for: "gone", filter: filter, saves: true) }
        _ = try await music.results(for: "gone too", saves: true)
        try await written(directory, 3)
        await music.forgetSearch("Gone")
        #expect(await music.known(.search("gone")) == nil)
        #expect(await music.known(.search("gone", filter: .songs)) == nil)
        #expect(await music.known(.search("gone too")) != nil)
        await music.forgetSearches()
        #expect(await music.known(.search("gone too")) == nil)
        #expect(files(directory).isEmpty)
    }

    @Test @MainActor func theLibrarySaysWhichSearchesWereForgotten() {
        let library = Library(directory: nil)
        var forgotten: [String?] = []
        library.onSearchForgotten = { forgotten.append($0) }
        library.recordSearch("one")
        library.recordSearch("two")
        library.removeSearch("one")
        library.clearSearches()
        #expect(forgotten == ["one", nil])
    }
}

@Suite struct FirstFrameTests {
    @Test func everyCategoryHasItsPortraitWithoutAskingAnyone() {
        let titles = BrowseCategories.standard.map(\.title) + ["Christmas", "Hanukkah"]
        for title in titles {
            let artist = BrowseCategories.portraitArtist(for: title)
            #expect(artist.flatMap { CategoryPortraitTable.portraits[$0] } != nil, "\(title)")
        }
        for (name, portrait) in CategoryPortraitTable.portraits {
            #expect(portrait.artwork.url.scheme == "https", "\(name)")
            let large = CategoryPortraitLayout.imageURL(for: portrait.artwork, pixels: 720)
            #expect(large.absoluteString.hasSuffix("=w720-l90-rj"), "\(name)")
            #expect(CategoryPortraitTable.portrait(at: large)?.artwork == portrait.artwork, "\(name)")
            if let face = portrait.face { #expect(CGRect(x: 0, y: 0, width: 1.001, height: 1.001).contains(face) && !face.isEmpty, "\(name)") }
        }
        #expect(CategoryPortraitTable.portrait(at: URL(string: "https://example.test/x=w1")!) == nil)
    }

    @Test func theAppsOwnCategoriesAreOnesSearchShows() {
        let standard = BrowseCategories.standard
        #expect(BrowseCategories.visible(standard) == standard)
        #expect(standard.count == 40)
    }

    /// The addresses are read by hand now; they must come out as the expressions made them.
    @Test func sizesAreRewrittenAsBefore() {
        func before(_ directives: String, _ pixels: Int) -> String {
            directives.replacingOccurrences(of: #"w\d+-h\d+"#, with: "w\(pixels)-h\(pixels)", options: .regularExpression)
                .replacingOccurrences(of: #"(?<![a-z])s\d+"#, with: "s\(pixels)", options: .regularExpression)
        }
        for directives in ["=w120-h120-l90-rj", "=w120-h120-p-l90-rj", "=s88-c-k-c0x00ffffff-no-rj", "=w720-l90-rj", "=s0", "=", "=w-h120", "=w12-h",
                           "=rs12-s34-ws5", "=w1-h2-w3-h4", "=c-s120", "=ww10-h10", "=S12-s5"] {
            let artwork = Artwork(url: URL(string: "https://lh3.googleusercontent.com/s123w4-h5token" + directives)!)
            #expect(artwork.url(pixels: 320).absoluteString == "https://lh3.googleusercontent.com/s123w4-h5token" + before(directives, 320), "\(directives)")
            let asked = directives.firstMatch(of: /(?:w(\d+)-h\d+|=s(\d+))/).flatMap { ($0.1 ?? $0.2).flatMap { Int($0) } }
            #expect(artwork.askedPixels == asked, "\(directives)")
        }
    }

    @Test func aMosaicStopsLookingOnceItHasItsCovers() {
        var looked = 0
        let songs = (0..<1000).lazy.map { index -> Song in
            looked += 1
            // Every cover twice, at two sizes.
            let art = Artwork(url: URL(string: "https://lh3.googleusercontent.com/c\(index / 2)=w\(60 + index % 2)-h\(60 + index % 2)")!)
            return Song(id: "\(index)", title: "", artistLine: "", artwork: index == 0 ? nil : art)
        }
        #expect(Artwork.distinct(in: songs, limit: 4).map { $0.url(pixels: 1).absoluteString.dropFirst(34).prefix(2) } == ["c0", "c1", "c2", "c3"])
        #expect(looked < 12)
        #expect(Artwork.distinct(in: songs, limit: 0).isEmpty)
    }

    @Test @MainActor func tasteFromTheLibrarysPartsIsTheLibrarys() {
        let library = Library(directory: nil), now = Date()
        for index in 0..<60 {
            let artist = ArtistRef(id: "UC\(index % 9)", name: "Artist \(index % 9)")
            let song = Song(id: "s\(index)", title: "T\(index)", artistLine: artist.name, artists: [artist])
            for _ in 0...(index % 4) { library.recordPlay(song, at: now.addingTimeInterval(-Double(index) * 9000), heard: 100, id: UUID()) }
            if index % 5 == 0 { library.toggleLike(song) }
        }
        library.hide(artist: ArtistRef(id: "UC3", name: "Artist 3"))
        let parts = Taste(stats: library.songStats, liked: library.liked, kept: library.taste.songs, hidden: library.notInterested, now: now, maxSeeds: 8)
        #expect(parts == Taste(library: library, now: now, maxSeeds: 8))
        #expect(!parts.seeds.isEmpty && !parts.artists.contains("Artist 3"))
    }

    @Test func whatTheListenerLikedStillJoinsTheResults() {
        let liked = Song(id: "mine", title: "Paper Moon (feat. Someone)", artistLine: "Invented Band")
        let other = Song(id: "other", title: "Paper Lantern", artistLine: "Invented Band")
        let found = SearchRanking.songs([Song(id: "x", title: "Moon", artistLine: "Else")], query: "paper moon",
                                        personal: SearchPersonalization(liked: [liked, other]), source: .youtube)
        #expect(found.map(\.id) == ["mine", "x"])
    }
}
