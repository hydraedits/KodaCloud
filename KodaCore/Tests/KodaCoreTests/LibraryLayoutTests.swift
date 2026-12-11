import Foundation
import Testing
@testable import KodaCore

@Suite @MainActor struct LibraryLayoutTests {
    @Test func sectionPreferencesSurviveBackupAndRemainProfileLocal() throws {
        let library = Library(directory: nil)
        let song = Song(id: "sc:123", title: "Upload", artistLine: "Artist")
        library.setLiked(song, true)
        var changes = 0
        library.onChange = { _ in changes += 1 }
        library.setLibrarySections([.liked, .history])
        let restored = Library(directory: nil)
        try restored.restore(from: #require(library.backupData()))
        #expect(restored.librarySections == [.liked, .history])
        #expect(restored.liked == [song])
        #expect(changes == 0)
        library.setLibrarySections([])
        try restored.restore(from: #require(library.backupData()))
        #expect(restored.librarySections.isEmpty)
    }

    @Test func eachProfileRetainsItsOwnSectionsAfterRelaunch() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "koda-layout-\(UUID().uuidString)")
        let first = root.appending(path: "first"), second = root.appending(path: "second")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(directory: first)
        library.setLibrarySections([.liked, .history])
        library.open(directory: second)
        #expect(library.librarySections == LibrarySection.defaults)
        library.setLibrarySections([.playlists])
        library.open(directory: first)
        #expect(library.librarySections == [.liked, .history])
        #expect(Library(directory: second).librarySections == [.playlists])
        #expect(Library(directory: first).librarySections == [.liked, .history])
    }

    @Test func olderLibrariesUseDefaultSectionsAndUnknownSectionsDoNotLoseContent() throws {
        let old = Library(directory: nil)
        let song = Song(id: "old", title: "Older song", artistLine: "Artist")
        old.setLiked(song, true)
        let data = try #require(old.backupData())
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var snapshot = try #require(json["library"] as? [String: Any])
        snapshot.removeValue(forKey: "librarySections"); json["library"] = snapshot
        let restored = Library(directory: nil)
        try restored.restore(from: JSONSerialization.data(withJSONObject: json))
        #expect(restored.librarySections == LibrarySection.defaults)
        snapshot["librarySections"] = ["liked", "future-section", "liked"]; json["library"] = snapshot
        try restored.restore(from: JSONSerialization.data(withJSONObject: json))
        #expect(restored.librarySections == [.liked])
        #expect(restored.liked == [song])
    }

    @Test func sectionOrderIsSavedAndHiddenSectionsKeepTheirPlace() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "koda-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(directory: root)
        library.setLibrarySections([.playlists, .liked, .history], order: [.history, .playlists, .stats, .liked, .playlists])
        #expect(library.librarySections == [.history, .playlists, .liked])
        #expect(Array(library.librarySectionOrder.prefix(4)) == [.history, .playlists, .stats, .liked])
        #expect(Set(library.librarySectionOrder) == Set(LibrarySection.allCases))
        #expect(library.librarySectionOrder.count == LibrarySection.allCases.count)
        // Showing a hidden section again puts it back where Edit listed it.
        library.setLibrarySections([.playlists, .liked, .history, .stats])
        #expect(library.librarySections == [.history, .playlists, .stats, .liked])
        library.flush(force: true)
        let reopened = Library(directory: root)
        #expect(reopened.librarySections == [.history, .playlists, .stats, .liked])
        #expect(reopened.librarySectionOrder == library.librarySectionOrder)
        let restored = Library(directory: nil)
        try restored.restore(from: #require(library.backupData()))
        #expect(restored.librarySections == [.history, .playlists, .stats, .liked])
    }

    @Test func recentAdditionsIncludeLocalPlaylistsByCreationAndKeepProviderIDs() throws {
        let library = Library(directory: nil)
        library.toggleSave(AlbumSummary(id: "album", title: "Old album", artistLine: "Artist"), at: Date(timeIntervalSince1970: 100))
        let local = library.createPlaylist(named: "Local", at: Date(timeIntervalSince1970: 200))
        library.toggleSave(PlaylistSummary(id: "remote", title: "Saved"), at: Date(timeIntervalSince1970: 300))
        #expect(library.recentAdditions.map(\.id) == ["playlist:remote", "local:" + local.id.uuidString, "album:album"])
        library.renamePlaylist(local.id, to: "Renamed")
        #expect(library.recentAdditions.map(\.id) == ["playlist:remote", "local:" + local.id.uuidString, "album:album"])
        let restored = Library(directory: nil)
        try restored.restore(from: #require(library.backupData()))
        #expect(restored.recentAdditions.map(\.id) == library.recentAdditions.map(\.id))
    }

    @Test func genresUseVerifiedArtistIDsDeduplicateAndNeverInferFromTitle() {
        let a = Song(id: "sc:9", title: "Rock", artistLine: "Pop", artists: [ArtistRef(id: "one", name: "A"), ArtistRef(id: "two", name: "B")])
        let b = Song(id: "youtube", title: "Song", artistLine: "B", artists: [ArtistRef(id: "two", name: "B")])
        let groups = LibraryGenre.groups(songs: [a, a, b], artistGenres: ["one": "Alternative", "two": "alternative"])
        #expect(groups.count == 1)
        #expect(groups.first?.songs.map(\.id) == ["sc:9", "youtube"])
        #expect(LibraryGenre.groups(songs: [a, b], artistGenres: [:]).isEmpty)
    }
}
