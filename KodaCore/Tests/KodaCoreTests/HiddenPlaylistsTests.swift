import Foundation
import Testing
@testable import KodaCore

@Suite @MainActor struct HiddenPlaylistsTests {
    private let video = PlaylistSummary(id: "PLvideo", title: "Video playlist")
    private let music = PlaylistSummary(id: "PLmusic", title: "Music playlist")
    private let song = Song(id: "s", title: "Song", artistLine: "Artist")

    @Test func aHiddenPlaylistLeavesEveryLibraryListAndComesBackAsItWas() {
        let library = Library(directory: nil)
        library.mergeAccount(liked: [], albums: [], playlists: [video, music], artists: [])
        library.setOwnedPlaylists([video.id])
        let local = library.createPlaylist(named: "Local playlist", songs: [song])
        library.pin(.playlist(video))
        library.pin(.userPlaylist(local.id))
        var changes: [LibraryChange] = []
        library.onChange = { changes.append($0) }

        library.setHidden(.playlist(video), true)
        library.setHidden(.userPlaylist(local.id), true)
        #expect(library.visiblePlaylists == [music])
        #expect(library.visibleUserPlaylists.isEmpty)
        #expect(library.accountPlaylists.isEmpty)
        #expect(library.savedPlaylists == [music])
        #expect(library.recentAdditions.map(\.id) == ["playlist:PLmusic"])
        #expect(library.pins.isEmpty)
        let found = library.search("playlist")
        #expect(found.playlists == [music] && found.userPlaylists.isEmpty)
        #expect(library.hiddenAdditions.map(\.id) == ["local:" + local.id.uuidString, "playlist:PLvideo"])

        // Nothing was removed, here or anywhere else.
        #expect(changes.isEmpty)
        #expect(library.playlists == [video, music])
        #expect(library.isOwned(playlist: video.id))
        #expect(library.userPlaylist(local.id)?.songs == [song])
        #expect(library.search("song").songs == [song])

        library.setHidden(.playlist(video), false)
        library.setHidden(.userPlaylist(local.id), false)
        #expect(library.visiblePlaylists == [video, music])
        #expect(library.visibleUserPlaylists.map(\.id) == [local.id])
        #expect(library.accountPlaylists == [video])
        #expect(library.hiddenAdditions.isEmpty)
        #expect(changes.isEmpty)
    }

    @Test func aHiddenPlaylistStaysHiddenThroughSyncs() {
        let library = Library(directory: nil)
        var mirror = AccountMirror()
        let account = AccountLibrary(playlists: [video, music])
        library.reconcile(with: account, mirror: &mirror)
        library.setHidden(.playlist(video), true)
        library.reconcile(with: account, mirror: &mirror)
        #expect(library.visiblePlaylists == [music])
        // A read that missed it, then one that has it again.
        library.reconcile(with: AccountLibrary(playlists: [music]), mirror: &mirror)
        library.reconcile(with: account, mirror: &mirror)
        #expect(library.visiblePlaylists == [music])
        // Another device's copy, through Koda Cloud.
        library.applySynced(playlist: video, saved: true)
        #expect(library.visiblePlaylists == [music])
        #expect(mirror.pending.isEmpty)
    }

    @Test func hiddenPlaylistsSurviveRelaunchAndBackupAndAreTheProfilesOwn() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "koda-hidden-\(UUID().uuidString)")
        let first = root.appending(path: "first"), second = root.appending(path: "second")
        for folder in [first, second] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(directory: first)
        library.toggleSave(video)
        library.setHidden(.playlist(video), true)
        library.flush()
        #expect(Library(directory: first).visiblePlaylists.isEmpty)
        let restored = Library(directory: nil)
        try restored.restore(from: try #require(library.backupData()))
        #expect(restored.isHidden(.playlist(video)))
        library.open(directory: second)
        library.toggleSave(video)
        #expect(library.visiblePlaylists == [video])
        library.open(directory: first)
        #expect(library.visiblePlaylists.isEmpty)
    }

    @Test func addingPinningOrDeletingAPlaylistForgetsThatItWasHidden() {
        let library = Library(directory: nil)
        library.toggleSave(video)
        library.setHidden(.playlist(video), true)
        library.toggleSave(video)
        library.toggleSave(video)
        #expect(library.visiblePlaylists == [video])
        library.setHidden(.playlist(video), true)
        library.pin(.playlist(video))
        #expect(library.visiblePlaylists == [video])
        library.setHidden(.playlist(video), true)
        library.removeAccountPlaylist(video.id)
        let local = library.createPlaylist(named: "Local")
        library.setHidden(.userPlaylist(local.id), true)
        library.deletePlaylist(local.id)
        #expect(library.hiddenPlaylists.isEmpty)
    }

    @Test func onlyPlaylistsInTheLibraryCanBeHidden() throws {
        let library = Library(directory: nil)
        library.setHidden(.playlist(video), true)
        library.setHidden(.liked, true)
        library.setHidden(.userPlaylist(UUID()), true)
        #expect(library.hiddenPlaylists.isEmpty)
        // A library from before there were hidden playlists.
        #expect(try JSONDecoder().decode(Library.Snapshot.self, from: Data("{}".utf8)).hiddenPlaylists.isEmpty)
    }
}
