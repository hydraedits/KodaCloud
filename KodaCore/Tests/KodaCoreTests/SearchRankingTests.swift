import Foundation
import Testing
@testable import KodaCore

struct SearchRankingTests {
    private let clarity = Song(id: "clarity", title: "Clarity (feat. Foxes)", artistLine: "Zedd", artists: [ArtistRef(id: "zedd", name: "Zedd")])
    private let remix = Song(id: "remix", title: "Clarity (Remix)", artistLine: "Zedd")

    @Test func zeddClarityPromotesTheExactRecordingAndRetainsTheArtist() {
        var base = SearchResults.empty
        base.top = .artist(ArtistSummary(id: "zedd", name: "Zedd"))
        base.songs = [remix, Song(id: "other", title: "Clarity", artistLine: "Another Artist")]
        var supplemental = SearchResults.empty
        supplemental.songs = [clarity]
        let combined = SearchRanking.combining(base, songs: supplemental)
        let result = SearchRanking.results(combined, query: "ZEDD clarity", filter: .all,
                                           personal: .init(liked: [remix], history: [remix], playCounts: [remix.id: 1000]))
        guard case .song(let top) = result.top else { Issue.record("Expected the exact song"); return }
        #expect(top.id == clarity.id)
        #expect(result.artists.first?.id == "zedd")
        #expect(!result.songs.contains(where: { $0.id == clarity.id }))
    }

    @Test func likesAndHistoryResolveRelevantTiesWithinOneProfile() {
        let other = Song(id: "other", title: "Clarity", artistLine: "Another Artist")
        let first = SearchRanking.songs([other, clarity], query: "clarity", personal: .init(liked: [clarity]), source: .youtube)
        let second = SearchRanking.songs([clarity, other], query: "clarity", personal: .init(history: [other], playCounts: [other.id: 20]), source: .youtube)
        #expect(first.first?.id == clarity.id)
        #expect(second.first?.id == other.id)
    }

    @Test func savedRecordingsCanFillAProviderOmissionButUnrelatedLikesStayOut() {
        let unrelated = Song(id: "unrelated", title: "Different Song", artistLine: "Zedd")
        let result = SearchRanking.results(.empty, query: "zedd clarity", filter: .all, personal: .init(liked: [unrelated, clarity]))
        guard case .song(let top) = result.top else { Issue.record("Expected the saved matching song"); return }
        #expect(top.id == clarity.id)
        #expect(!result.songs.contains(where: { $0.id == unrelated.id }))
    }

    @Test func sourcesStayIsolatedAndSoundCloudUploadIdentityIsRetained() {
        let upload = Song(id: "sc:fixture", title: "Clarity", artistLine: "Zedd")
        let personal = SearchPersonalization(liked: [upload, clarity])
        let youtube = SearchRanking.songs([], query: "zedd clarity", personal: personal, source: .youtube)
        let soundcloud = SearchRanking.songs([], query: "zedd clarity", personal: personal, source: .soundcloud)
        #expect(youtube.map(\.id) == [clarity.id])
        #expect(soundcloud.map(\.id) == [upload.id])
        #expect(soundcloud.first?.title == upload.title)
    }

    @Test func artistQueriesKeepTheirArtistCardAndExplicitRemixQueriesKeepTheRemix() {
        var base = SearchResults.empty
        base.top = .artist(ArtistSummary(id: "zedd", name: "Zedd"))
        base.songs = [clarity, remix]
        let artist = SearchRanking.results(base, query: "zedd", filter: .all)
        guard case .artist(let top) = artist.top else { Issue.record("Artist query lost its artist card"); return }
        #expect(top.id == "zedd")
        let songs = SearchRanking.results(base, query: "zedd clarity remix", filter: .songs, personal: .init(liked: [clarity]))
        #expect(songs.songs.first?.id == remix.id)
    }

    @Test func likedMusicVideoKeepsItsIdentityAndPositionInSongs() {
        let video = Song(id: "video", title: "Clarity (Official Music Video)", artistLine: "Zedd", isVideo: true)
        var base = SearchResults.empty
        base.songs = [clarity]
        base.videos = [video]
        let result = SearchRanking.results(base, query: "zedd clarity", filter: .songs, personal: .init(liked: [video]))
        #expect(result.songs.first?.id == video.id)
        #expect(result.songs.first?.isVideo == true)
        #expect(result.videos.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KODA_SEARCH_LIVE"] == "1"))
    func livePublicZeddClaritySearchFindsTheCorrectTopSong() async throws {
        let suite = "koda.search-ranking-live-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let music = YouTubeMusic(defaultsSuite: suite)
        async let all = music.search("zedd clarity")
        async let songs = music.search("zedd clarity", filter: .songs)
        let result = SearchRanking.results(try await SearchRanking.combining(all, songs: songs), query: "zedd clarity", filter: .all)
        guard case .song(let song) = result.top else { Issue.record("No exact song found by public search"); return }
        #expect(song.title.localizedCaseInsensitiveContains("clarity"))
        #expect(song.artistLine.localizedCaseInsensitiveContains("zedd"))
        print("SEARCH_LIVE_TOP title=\(song.title) artist=\(song.artistLine)")
    }
}
