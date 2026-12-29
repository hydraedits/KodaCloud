import Foundation
import Testing
@testable import KodaCore

@Suite struct HomePicksTests {
    private let now = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 6))!

    private func release(_ id: String, _ year: Int?) -> AlbumSummary {
        AlbumSummary(id: id, title: id, artistLine: "A", year: year)
    }

    private func page(_ name: String, singles: [AlbumSummary] = [], albums: [AlbumSummary] = [], similar: [ArtistSummary] = []) -> ArtistPage {
        ArtistPage(artist: ArtistSummary(id: "UC\(name)", name: name), description: nil, banner: nil, topSongs: [],
                   allSongsPlaylistId: nil, albums: albums, singles: singles, featuredOn: [], similar: similar)
    }

    @Test func latestReleasesTakeTurnsAndLeadWithThisYear() {
        let top = page("Top", singles: [release("t1", 2026), release("t2", 2026), release("t3", 2025), release("old", 2019)],
                       albums: [release("tAlbum", 2025)])
        let second = page("Second", singles: [release("s1", 2025)], albums: [release("s2", nil)])
        let releases = HomePicks.latestReleases([top, second], now: now)
        // Older than last year, or with no year, are left out; turns are taken, then this year leads.
        #expect(releases.map(\.id) == ["t1", "t2", "s1", "t3", "tAlbum"])
    }

    @Test func latestReleasesStopAtTheLimitAndNeverRepeat() {
        let one = page("One", singles: (0..<10).map { release("x\($0)", 2026) })
        let two = page("Two", singles: [release("x0", 2026)] + (0..<10).map { release("y\($0)", 2026) })
        let releases = HomePicks.latestReleases([one, two], now: now, limit: 6)
        #expect(releases.count == 6)
        #expect(Set(releases.map(\.id)).count == 6)
    }

    private func stats(_ id: String, artist: String = "A", plays: Int, daysAgo: Double) -> SongStats {
        var stats = SongStats(song: Song(id: id, title: id, artistLine: artist), firstPlayed: now - 400 * 86400)
        stats.plays = plays
        stats.lastPlayed = now - daysAgo * 86400
        return stats
    }

    @Test func forgottenFavouritesArePlayedOftenButNotLately() {
        var hidden = NotInterested()
        hidden.songs = [Song(id: "hidden", title: "h", artistLine: "A")]
        let all = [
            stats("often", plays: 20, daysAgo: 90),
            stats("recent", plays: 50, daysAgo: 2),
            stats("rare", plays: 1, daysAgo: 200),
            stats("some", plays: 5, daysAgo: 45),
            stats("hidden", plays: 30, daysAgo: 60),
        ]
        #expect(HomePicks.forgottenFavourites(all, hidden: hidden, now: now).map(\.id) == ["often", "some"])
    }

    @Test func similarArtistsLeaveOutTheOnesAlreadyPlayed() {
        let similar = [ArtistSummary(id: "UC1", name: "Known"), ArtistSummary(id: "UC2", name: "New"), ArtistSummary(id: "UC3", name: "Hidden")]
        var hidden = NotInterested()
        hidden.artists = [ArtistRef(id: "UC3", name: "Hidden")]
        let found = HomePicks.similar(to: page("Top", similar: similar), excluding: ["UC1"], hidden: hidden)
        #expect(found.map(\.name) == ["New"])
    }

    private func song(_ id: String, _ artist: String, title: String? = nil) -> Song {
        Song(id: id, title: title ?? id, artistLine: artist)
    }

    @Test func songsForYouGiveEveryArtistATurnAndNoneAThird() {
        let one = [song("a1", "A"), song("a2", "A"), song("a3", "A"), song("b1", "B")]
        let two = [song("c1", "C"), song("a1", "A"), song("b2", "B")]
        let picks = HomePicks.songsForYou([one, two], stats: [:], showing: [], hidden: NotInterested(), now: now)
        #expect(picks.map(\.id) == ["a1", "c1", "b2", "a2", "b1"])
        #expect(HomePicks.songsForYou([one, two], stats: [:], showing: [], hidden: NotInterested(), now: now, limit: 2).map(\.id) == ["a1", "c1"])
        #expect(HomePicks.songsForYou([], stats: [:], showing: [], hidden: NotInterested(), now: now).isEmpty)
    }

    @Test func songsForYouLeaveOutWhatIsPlayedLatelyShownOrUnwanted() {
        var hidden = NotInterested()
        hidden.songs = [song("unwanted", "U")]
        hidden.artists = [ArtistRef(id: nil, name: "Less")]
        let radio = [song("longAgo", "L"), song("lately", "P"), song("shown", "S"), song("unwanted", "U"), song("less", "Less"), song("new", "N")]
        let played = [stats("longAgo", artist: "L", plays: 9, daysAgo: 60), stats("lately", artist: "P", plays: 1, daysAgo: 3)]
        let picks = HomePicks.songsForYou([radio], stats: Dictionary(uniqueKeysWithValues: played.map { ($0.song.id, $0) }),
                                          showing: [song("shown", "S")], hidden: hidden, now: now)
        // Never heard before heard long ago.
        #expect(picks.map(\.id) == ["new", "longAgo"])
    }

    @Test func songsForYouPutYesterdaysLast() {
        let radio = [song("a", "A"), song("b", "B"), song("c", "C")]
        let picks = HomePicks.songsForYou([radio], stats: [:], showing: [], previous: [radio[0]], hidden: NotInterested(), now: now)
        #expect(picks.map(\.id) == ["b", "c", "a"])
    }

    @Test func songsForYouKnowAnotherUploadOfTheSameSong() {
        let radio = [song("video1", "Artist", title: "Song"), song("video2", "Other", title: "Tune"), song("video3", "other", title: "TUNE")]
        var heard = SongStats(song: song("audio1", "Artist", title: "song"), firstPlayed: now)
        heard.plays = 1
        let picks = HomePicks.songsForYou([radio], stats: ["audio1": heard], showing: [], hidden: NotInterested(), now: now)
        #expect(picks.map(\.id) == ["video2"])
    }
}
