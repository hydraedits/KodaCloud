import Foundation
import os
import Testing
@testable import KodaCore

private func song(_ id: String, _ title: String = "Song", _ artist: String = "Some Artist", video: Bool = false,
                  length: TimeInterval? = 200, explicit: Bool? = nil, by artistID: String? = nil, on album: String? = nil) -> Song {
    Song(id: id, title: title, artistLine: artist, artists: artistID.map { [ArtistRef(id: $0, name: artist)] } ?? [],
         album: album.map { AlbumRef(id: "MPRE" + id, title: $0) }, duration: length, isVideo: video, isExplicit: explicit)
}

@Suite struct ExplicitRulesTests {
    typealias Rules = ExplicitRules

    @Test func theSongsOwnEntry() {
        #expect(Rules.answer(for: "a", in: [song("a", explicit: true)]) == .explicit)
        #expect(Rules.answer(for: "a", in: [song("a")]) == .clean)
        // A video without a badge says nothing by itself; its song does.
        #expect(Rules.answer(for: "v", in: [song("v", video: true)]) == .unknown)
        #expect(Rules.answer(for: "v", in: [song("v", video: true), song("a", explicit: true)]) == .explicit)
        #expect(Rules.answer(for: "v", in: [song("v", video: true), song("a")]) == .clean)
        #expect(Rules.answer(for: "v", in: [song("v", "Song (Clean)", video: true), song("a", explicit: true)]) == .clean)
        // On an album page a video carries its song's badge.
        #expect(Rules.answer(for: "v", in: [song("v", video: true, explicit: true)]) == .explicit)
        #expect(Rules.answer(for: "gone", in: []) == .unknown)
        // Swearing in its title without a badge, it may only be missing one.
        #expect(Rules.answer(for: "a", in: [song("a", "Fuck This")]) == .unknown)
        #expect(Rules.answer(for: "a", in: [song("a", "Fuck This (Clean)")]) == .clean)
    }

    @Test func theArtistsOwnVideoCanRunLonger() {
        let video = song("v", "Loud Song (Official Video)", video: true, length: 320, by: "UC1")
        #expect(Rules.answer(for: video, among: [song("a", "Loud Song", explicit: true, by: "UC1")]) == .explicit)
        #expect(Rules.answer(for: video, among: [song("a", "Loud Song", by: "UC1")]) == .clean)
        #expect(Rules.answer(for: video, among: [song("a", "Loud Song", explicit: true, by: "UC2")]) == .unknown)
        #expect(Rules.answer(for: video, among: [song("a", "Loud Song (Live)", explicit: true, by: "UC1")]) == .unknown)
        #expect(Rules.answer(for: video, among: [song("a", "Loud Song", length: 500, explicit: true, by: "UC1")]) == .unknown)
    }

    @Test func songsOfJustTheVideosLengthDecide() {
        let video = song("v", "Loud Song", video: true, length: 180)
        let edit = song("b", "Loud Song", length: 181), full = song("a", "Loud Song", length: 215, explicit: true)
        #expect(Rules.answer(for: video, among: [full, edit]) == .clean)
        #expect(Rules.answer(for: video, among: [full]) == .explicit)
    }

    @Test func aCleanEditionIsToldFromAMissingBadge() {
        let unmarked = song("a", "Fuck This", on: "The Album")
        // The same release is listed with the badge too: this one is its clean edition.
        #expect(Rules.answer(for: unmarked, among: [unmarked, song("b", "Fuck This", explicit: true, on: "The Album")]) == .clean)
        // Another pressing has the badge: the label left it out on this one.
        #expect(Rules.answer(for: unmarked, among: [unmarked, song("b", "Fuck This", explicit: true, on: "The Album (2014 Remaster)")]) == .explicit)
        // Nothing but the title says so: it stays as YouTube lists it.
        #expect(Rules.answer(for: unmarked, among: [unmarked]) == .clean)
        #expect(Rules.answer(for: unmarked, among: [song("b", "Fuck This", "Somebody Else", explicit: true, on: "Elsewhere")]) == .clean)
    }

    @Test func aVideoTakesItsSongsBadge() {
        let video = song("v", "Some Artist - Loud Song (Official Video)", video: true, length: 215)
        #expect(Rules.answer(for: video, among: [song("a", "Loud Song", explicit: true)]) == .explicit)
        #expect(Rules.answer(for: video, among: [song("a", "Loud Song")]) == .clean)
        // The label lists it twice under one title, as made and edited for radio.
        #expect(Rules.answer(for: video, among: [song("b", "Loud Song"), song("a", "Loud Song", explicit: true)]) == .explicit)
        // Another recording, artist or length isn't the song.
        #expect(Rules.answer(for: video, among: [song("a", "Loud Song (Remix)", explicit: true)]) == .unknown)
        #expect(Rules.answer(for: video, among: [song("a", "Loud Song", "Somebody Else", explicit: true)]) == .unknown)
        #expect(Rules.answer(for: video, among: [song("a", "Loud Song", length: 400, explicit: true)]) == .unknown)
        #expect(Rules.answer(for: video, among: [song("a", "Louder Song", explicit: true)]) == .unknown)
        #expect(Rules.answer(for: video, among: [song("a", "Loud Song", video: true, explicit: true)]) == .unknown)
    }

    @Test func anUploadThatNamesTheArtistInItsTitle() {
        let upload = song("v", "Some Artist - Loud Song (Lyrics)", "Lyrics Channel", video: true)
        #expect(Rules.answer(for: upload, among: [song("a", "Loud Song", explicit: true)]) == .explicit)
        #expect(Rules.searchText(for: upload)?.contains("Lyrics Channel") == false)
        let turned = song("v", "Loud Song - Some Artist (Lyrics)", "Lyrics Channel", video: true)
        #expect(Rules.answer(for: turned, among: [song("a", "Loud Song", explicit: true)]) == .explicit)
        #expect(Rules.readings(of: song("v", "Loud Song (Official Video - Clean Version)", video: true)).count == 1)
        let fan = song("v", "Loud Song", "Lyrics Channel", video: true)
        #expect(Rules.answer(for: fan, among: [song("a", "Loud Song", explicit: true)]) == .unknown)
    }

    @Test func aCleanVersionIsNeverMarked() {
        let explicit = [song("a", "Loud Song", explicit: true)]
        for title in ["Loud Song (Clean)", "Loud Song [Clean Version]", "Loud Song (Radio Edit)", "Loud Song - Edited", "Loud Song (Super Clean)"] {
            #expect(Rules.isMarkedClean(title), "\(title)")
            #expect(Rules.answer(for: song("v", title, video: true), among: explicit) == .clean, "\(title)")
        }
        for title in ["Clean", "Clean Up Woman", "Loud Song (Uncensored)", "Loud Song (Explicit)", "Radio", "Loud Song (Extended Edit)"] {
            #expect(!Rules.isMarkedClean(title), "\(title)")
        }
    }

    @Test func titlesAreTheLastResort() {
        for title in ["Fuck My Computer", "Holy Shit", "Loud Song (Explicit)", "Loud Song [Explicit Version]"] {
            #expect(Rules.titleSaysExplicit(title), "\(title)")
        }
        for title in ["Fuck It (Clean)", "Scunthorpe", "Shitake", "F**k You", "Explicit", "Niggle", "Hell", "Damn", "The Bitch Is Back"] {
            #expect(!Rules.titleSaysExplicit(title), "\(title)")
        }
    }
}

/// What the fake YouTube was asked, and what it knows.
private final class FakeCatalogue: Sendable {
    struct State {
        var batches: [[String]] = []
        var searches: [String] = []
        var entries: [String: [Song]] = [:]
        var found: [Song] = []
        var error: MusicError?
        /// Deleted videos: YouTube answers for nothing asked about together with one.
        var gone: Set<String> = []
    }

    let state = OSAllocatedUnfairLock(initialState: State())

    func versions(_ ids: [String]) throws -> [[Song]] {
        try state.withLock {
            $0.batches.append(ids)
            if let error = $0.error { throw error }
            if !$0.gone.isDisjoint(with: ids) { throw MusicError.badResponse(ids == ["gone1"] ? 500 : 404) }
            return ids.compactMap { [entries = $0.entries] in entries[$0] }
        }
    }

    func search(_ text: String) throws -> [Song] {
        try state.withLock {
            $0.searches.append(text)
            if let error = $0.error { throw error }
            return $0.found
        }
    }

    func know(_ entries: [[Song]], found: [Song] = [], error: MusicError? = nil) {
        state.withLock {
            for entry in entries { $0.entries[entry[0].id] = entry }
            $0.found = found
            $0.error = error
        }
    }
}

@MainActor
@Suite struct ExplicitMarksTests {
    private let catalogue = FakeCatalogue()
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    private func marks(file: URL? = nil, at date: Date = Date(timeIntervalSince1970: 1_800_000_000), batch: Int = 50, searches: Int = 250) -> ExplicitMarks {
        let pace = ExplicitMarks.Pace(gather: .zero, betweenVisible: .zero, inBurst: .zero, betweenLater: .zero, batch: batch, searches: searches, rest: 60)
        let marks = ExplicitMarks(file: file, pace: pace, today: { date },
                                  versions: { [catalogue] in try catalogue.versions($0) }, search: { [catalogue] in try catalogue.search($0) })
        marks.isLowData = { false }
        marks.isMetered = { false }
        return marks
    }

    @Test func aDeletedVideoKeepsNoOtherSongsBadgeAway() async {
        let songs = (0..<20).map { song("s\($0)") } + [song("gone1"), song("gone2", "Gone Video", video: true)]
        catalogue.know(songs.prefix(20).map { [song($0.id, explicit: true)] }, found: [song("a", "Gone Video", explicit: true)])
        catalogue.state.withLock { $0.gone = ["gone1", "gone2"] }
        let marks = marks()
        for song in songs { marks.want(song) }
        await marks.finish()
        #expect(songs.prefix(20).allSatisfy(marks.isExplicit))
        #expect(!marks.isExplicit(songs[20]))
        #expect(marks.isExplicit(songs[21]), "its song is still there to say")
        // The same from the library, and nothing is asked again.
        let asked = catalogue.state.withLock { $0.batches.count }
        marks.fill(songs)
        await marks.finish()
        #expect(catalogue.state.withLock { $0.batches.count } == asked)
        #expect(asked < 20)
    }

    /// A screenful of videos gets its badges at once; many of them keep to the steady pace.
    @Test func theFirstSearchesFollowEachOtherQuickly() {
        final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }
        let clock = Clock(), pace = ExplicitMarks.Pace()
        let marks = ExplicitMarks(file: nil, pace: pace, today: { clock.now }, versions: { _ in [] }, search: { _ in [] })
        #expect((0..<pace.burst).allSatisfy { _ in marks.gapAfterSearch() == pace.inBurst })
        #expect(marks.gapAfterSearch() == pace.betweenVisible)
        // Three more after three gaps' worth of waiting, and never more than a burst saved up.
        clock.now += 4.6
        #expect((0..<3).allSatisfy { _ in marks.gapAfterSearch() == pace.inBurst })
        #expect(marks.gapAfterSearch() == pace.betweenVisible)
        clock.now += 3600
        #expect((0..<pace.burst).allSatisfy { _ in marks.gapAfterSearch() == pace.inBurst })
        #expect(marks.gapAfterSearch() == pace.betweenVisible)
    }

    @Test func savedSongsAreAskedAboutTogetherAndOnce() async {
        let songs = (0..<30).map { song("s\($0)") }
        catalogue.know(songs.enumerated().map { index, song in
            var listed = song
            listed.isExplicit = index.isMultiple(of: 3) ? true : nil
            return [listed]
        })
        let marks = marks()
        var told = 0
        marks.onFound = { told += 1 }
        for song in songs { marks.want(song) }
        await marks.finish()
        #expect(songs.filter(marks.isExplicit).count == 10)
        #expect(catalogue.state.withLock { $0.batches.count } == 1)
        #expect(told == 1)
        for song in songs { marks.want(song) }
        marks.fill(songs)
        await marks.finish()
        #expect(catalogue.state.withLock { $0.batches.count } == 1, "clean ones are remembered too")
        #expect(catalogue.state.withLock { $0.searches.isEmpty })
    }

    @Test func songsOnScreenGoFirstNewestFirst() async {
        let marks = marks(batch: 2)
        marks.fill([song("l1"), song("l2"), song("l3")])
        for id in ["v1", "v2", "v3"] { marks.want(song(id)) }
        await marks.finish()
        let batches = catalogue.state.withLock { $0.batches }
        #expect(batches.prefix(2).map(Set.init) == [["v3", "v2"], ["v1"]])
        #expect(batches.dropFirst(2).joined().elementsEqual(["l1", "l2", "l3"]))
    }

    @Test func aVideoIsSearchedForAndAMarkedOrPlaceholderSongIsNot() async {
        let video = song("v", "Loud Song", video: true)
        catalogue.know([[video]], found: [song("a", "Loud Song", explicit: true)])
        let marks = marks()
        marks.want(video)
        marks.want(song("known", explicit: true))
        marks.want(.placeholder(1))
        await marks.finish()
        #expect(marks.isExplicit(video))
        #expect(catalogue.state.withLock { $0.batches } == [["v"]])
        #expect(catalogue.state.withLock { $0.searches.count } == 1)
    }

    @Test func aTitleDecidesOnlyWhenNothingElseDoes() async {
        let lone = song("lone", "Fuck Everything", "Nobody Known", video: true)
        let unmarked = song("unmarked", "Fuck Everything", on: "Demos")
        let pressing = song("pressing", "Fuck Something", on: "The First Album")
        let edition = song("edition", "Fuck Something", on: "The Album")
        let listed = song("listed", "Quiet Song")
        catalogue.know([[lone], [unmarked], [pressing], [edition], [listed]],
                       found: [song("a", "Fuck Something", explicit: true, on: "The Album")])
        let marks = marks()
        for song in [lone, unmarked, pressing, edition, listed] { marks.want(song) }
        await marks.finish()
        #expect(marks.isExplicit(lone))
        #expect(!marks.isExplicit(unmarked), "YouTube lists it without the badge, and so does everything else")
        #expect(marks.isExplicit(pressing), "another release of it has the badge")
        #expect(!marks.isExplicit(edition), "the same release has the badge elsewhere")
        #expect(!marks.isExplicit(listed))
        #expect(catalogue.state.withLock { $0.searches.count } == 4, "a clean song costs no search")
    }

    @Test func anAnswerTheTitleContradictsIsCheckedAgainSoon() async {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let doubted = song("d", "Fuck Everything", on: "Demos"), listed = song("l", "Quiet Song")
        catalogue.know([[doubted], [listed]])
        let first = marks(file: file, at: now)
        for song in [doubted, listed] { first.want(song) }
        await first.finish()
        try? await Task.sleep(for: .seconds(1))
        let later = marks(file: file, at: now.addingTimeInterval(Double(ExplicitMarks.daysDoubted) * 86_400))
        for song in [doubted, listed] { later.want(song) }
        await later.finish()
        #expect(catalogue.state.withLock { $0.batches.last } == ["d"])
    }

    @Test func aRefusalStandsDown() async {
        catalogue.know([], error: .badResponse(403))
        let marks = marks()
        marks.fill([song("x")])
        for id in ["a", "b", "c"] { marks.want(song(id)) }
        await marks.finish()
        marks.want(song("a"))
        await marks.finish()
        #expect(catalogue.state.withLock { $0.batches.count } == 1)
    }

    @Test func nothingIsAskedInLowDataModeNorTheLibraryOnMobileData() async {
        let marks = marks()
        marks.isLowData = { true }
        marks.want(song("a"))
        await marks.finish()
        #expect(catalogue.state.withLock { $0.batches.isEmpty })
        marks.isLowData = { false }
        marks.isMetered = { true }
        marks.fill([song("l")])
        marks.want(song("b"))
        await marks.finish()
        #expect(catalogue.state.withLock { Set($0.batches.joined()) } == ["a", "b"])
    }

    @Test func searchesInOneRunAreLimited() async {
        let videos = (0..<5).map { song("v\($0)", "Loud Song \($0)", video: true) }
        catalogue.know(videos.map { [$0] })
        let marks = marks(searches: 2)
        marks.fill(videos)
        await marks.finish()
        #expect(catalogue.state.withLock { $0.searches.count } == 2)
    }

    @Test func answersOutliveTheAppAndCleanOnesAreAskedAgainInTime() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "explicit-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        catalogue.know([[song("a", explicit: true)], [song("b")]])
        let first = marks(file: file)
        first.want(song("a"))
        first.want(song("b"))
        await first.finish()
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(100)) }

        let second = marks(file: file)
        #expect(second.isExplicit(song("a")))
        second.want(song("a"))
        second.want(song("b"))
        await second.finish()
        #expect(catalogue.state.withLock { $0.batches.count } == 1)

        let later = marks(file: file, at: now.addingTimeInterval(Double(ExplicitMarks.daysKept + 1) * 86_400))
        later.want(song("b"))
        await later.finish()
        #expect(catalogue.state.withLock { $0.batches.last } == ["b"])
        #expect(catalogue.state.withLock { $0.batches.count } == 2)
    }

    @Test func theQueueShowsWhatIsKnownAndKeepsItsSongs() {
        let player = Player(music: YouTubeMusic(defaultsSuite: "koda.tests"), storageDirectory: nil)
        var queue = PlayQueue()
        queue.replace(with: [song("a"), song("b"), song("c")])
        player.take(queue, at: 0, playing: false)
        var known: Set<String> = []
        player.knownExplicit = { known.contains($0.id) }
        #expect(player.current?.isExplicit == nil)
        known = ["a", "c"]
        player.explicitMarksChanged()
        #expect(player.current?.isExplicit == true)
        #expect(player.upcoming.map(\.song.isExplicit) == [nil, true])
        #expect(player.queue.current?.song.isExplicit == nil)
        #expect(player.upcoming.map(\.id) == Array(player.queue.upcoming.map(\.id)))
    }
}
