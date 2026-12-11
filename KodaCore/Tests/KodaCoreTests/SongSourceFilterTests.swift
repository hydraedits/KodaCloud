import Foundation
import Testing
@testable import KodaCore

@Suite struct SongSourceFilterTests {
    private let youtube = Song(id: "youtube-song", title: "Shared title", artistLine: "Artist")
    // Old SoundCloud songs can lack optional metadata. Audio fallback never changes this ID.
    private let soundCloud = Song(id: "sc:123", title: "Shared title", artistLine: "Artist")
    private let other = Song(id: "other-youtube-song", title: "Other", artistLine: "Artist")

    @Test func sourceFiltersPartitionTheLibraryWithoutChangingOrderOrIdentity() {
        let original = [youtube, soundCloud, other]
        #expect(SongSourceFilter.all.apply(to: original) == original)
        #expect(SongSourceFilter.youtubeMusic.apply(to: original) == [youtube, other])
        #expect(SongSourceFilter.soundCloud.apply(to: original) == [soundCloud])
        #expect(SongSourceFilter.youtubeMusic.apply(to: original).count + SongSourceFilter.soundCloud.apply(to: original).count == original.count)
        #expect(original.map(\.id) == ["youtube-song", "sc:123", "other-youtube-song"])
    }

    @Test func searchingAFilteredListCannotBringAnotherProviderIntoTheQueue() {
        let original = [youtube, soundCloud, other]
        let youtubeMatches = LibrarySearch.songs(SongSourceFilter.youtubeMusic.apply(to: original), matching: "Shared")
        let soundCloudMatches = LibrarySearch.songs(SongSourceFilter.soundCloud.apply(to: original), matching: "Shared")
        #expect(youtubeMatches == [youtube])
        #expect(soundCloudMatches == [soundCloud])
    }

    @Test @MainActor func filteringDoesNotMutateSavedLikesOrQueueAccountChanges() throws {
        let library = Library(directory: nil)
        library.toggleLike(youtube); library.toggleLike(soundCloud)
        var changes = 0
        library.onChange = { _ in changes += 1 }
        let before = library.liked
        let backup = try #require(library.backupData())
        for filter in SongSourceFilter.allCases { _ = filter.apply(to: library.liked) }
        #expect(library.liked == before)
        #expect(changes == 0)
        let restored = Library(directory: nil)
        try restored.restore(from: backup)
        #expect(restored.liked == before)
        #expect(SongSourceFilter.soundCloud.apply(to: restored.liked).map(\.id) == ["sc:123"])
    }

    @Test func emptyProviderAndEmptyLibraryAreValidFilteredCollections() {
        #expect(SongSourceFilter.soundCloud.apply(to: [youtube, other]).isEmpty)
        #expect(SongSourceFilter.youtubeMusic.apply(to: [soundCloud]).isEmpty)
        for filter in SongSourceFilter.allCases { #expect(filter.apply(to: []).isEmpty) }
    }
}
