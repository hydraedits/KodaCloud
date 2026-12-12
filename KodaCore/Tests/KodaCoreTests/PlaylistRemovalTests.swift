import Foundation
import Testing
@testable import KodaCore

@Suite @MainActor struct PlaylistRemovalTests {
    let removed = PlaylistSummary(id: "owned-video-list", title: "Video playlist")
    let kept = PlaylistSummary(id: "music-list", title: "Music playlist")

    @Test func aRemovedOwnedPlaylistStaysRemovedAfterTheSettlingWindow() {
        let library = Library(directory: nil)
        var mirror = AccountMirror()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let account = AccountLibrary(playlists: [removed, kept])
        library.reconcile(with: account, mirror: &mirror, at: start)
        library.toggleSave(removed)
        mirror.queue(.playlist(removed, false))
        mirror.sent(.playlist(removed, false), at: start)
        library.reconcile(with: account, mirror: &mirror, at: start + AccountMirror.settleTime + 1)
        #expect(!library.isSaved(playlist: removed.id))
        #expect(library.playlists == [kept])
    }

    @Test func anAcknowledgedRemovalIsNotReimportedFromALaterAccountSnapshot() {
        let library = Library(directory: nil)
        var mirror = AccountMirror()
        library.reconcile(with: AccountLibrary(playlists: [removed, kept]), mirror: &mirror)
        library.toggleSave(removed)
        mirror.queue(.playlist(removed, false))
        mirror.sent(.playlist(removed, false))
        library.reconcile(with: AccountLibrary(playlists: [kept]), mirror: &mirror)
        #expect(mirror.pending.isEmpty && mirror.settling.isEmpty)
        // Owned video playlists can be listed again even after a read omitted them.
        library.reconcile(with: AccountLibrary(playlists: [removed, kept]), mirror: &mirror)
        #expect(library.playlists == [kept])
        #expect(library.savedDates["playlist:" + removed.id] == nil)
    }

    @Test func explicitReadditionClearsTheExclusionWithoutRewritingOtherContent() {
        let library = Library(directory: nil)
        let song = Song(id: "sc:123", title: "Original upload", artistLine: "Artist")
        library.setLiked(song, true)
        let local = library.createPlaylist(named: "Local", songs: [song])
        library.mergeAccount(liked: [], albums: [], playlists: [removed, kept], artists: [])
        var changes: [LibraryChange] = []
        library.onChange = { changes.append($0) }
        library.toggleSave(removed)
        library.mergeAccount(liked: [], albums: [], playlists: [removed, kept], artists: [])
        #expect(!library.isSaved(playlist: removed.id))
        let added = Date(timeIntervalSince1970: 2_000_000)
        library.toggleSave(removed, at: added)
        library.mergeAccount(liked: [], albums: [], playlists: [removed, kept], artists: [])
        #expect(library.isSaved(playlist: removed.id))
        #expect(library.savedDates["playlist:" + removed.id] == added)
        #expect(changes == [.playlist(removed, false), .playlist(removed, true)])
        #expect(library.liked == [song])
        #expect(library.userPlaylist(local.id)?.songs == [song])
        #expect(library.isSaved(playlist: kept.id))
    }

    @Test func removalsSurviveDiskBackupProfileSwitchesAndAMirrorReset() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "koda-playlist-removal-\(UUID().uuidString)")
        let first = root.appending(path: "first"), second = root.appending(path: "second")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(directory: first)
        library.toggleSave(removed); library.toggleSave(removed)
        library.flush()
        let backup = try #require(library.backupData())
        let reopened = Library(directory: first)
        var mirror = AccountMirror()
        reopened.reconcile(with: AccountLibrary(playlists: [removed, kept]), mirror: &mirror)
        #expect(reopened.playlists == [kept])
        let restored = Library(directory: nil)
        try restored.restore(from: backup)
        restored.mergeAccount(liked: [], albums: [], playlists: [removed], artists: [])
        #expect(restored.playlists.isEmpty)
        library.open(directory: second)
        library.mergeAccount(liked: [], albums: [], playlists: [removed], artists: [])
        #expect(library.isSaved(playlist: removed.id))
        library.open(directory: first)
        library.mergeAccount(liked: [], albums: [], playlists: [removed], artists: [])
        #expect(!library.isSaved(playlist: removed.id))
    }

    @Test func anOlderPendingOrSettlingRemovalMigratesBeforeItExpires() throws {
        for sent in [false, true] {
            let library = Library(directory: nil)
            let start = Date(timeIntervalSince1970: 1_000_000)
            // An older library has no exclusion field but its outbox remembers the removal.
            var mirror = AccountMirror()
            mirror.playlists = [removed.id, kept.id]
            mirror.queue(.playlist(removed, false))
            if sent { mirror.sent(.playlist(removed, false), at: start) }
            mirror = try JSONDecoder().decode(AccountMirror.self, from: JSONEncoder().encode(mirror))
            let account = AccountLibrary(playlists: [removed, kept])
            library.reconcile(with: account, mirror: &mirror, at: start + AccountMirror.settleTime + 1)
            library.reconcile(with: account, mirror: &mirror, at: start + AccountMirror.settleTime * 2)
            #expect(library.playlists == [kept])
            if !sent { #expect(mirror.pending == [.playlist(removed, false)]) }
        }
    }

    @Test func anOlderRemovalCannotHideAPlaylistExplicitlyAddedAgain() {
        let library = Library(directory: nil)
        library.toggleSave(removed)
        var mirror = AccountMirror()
        mirror.queue(.playlist(removed, false))
        mirror.sent(.playlist(removed, false), at: .distantPast)
        library.reconcile(with: AccountLibrary(playlists: [removed]), mirror: &mirror)
        #expect(library.isSaved(playlist: removed.id))
    }

    @Test func oldLibrariesWithoutExclusionsStillImportPlaylists() throws {
        let snapshot = try JSONDecoder().decode(Library.Snapshot.self, from: Data("{}".utf8))
        #expect(snapshot.removedPlaylistIDs.isEmpty)
        let library = Library(directory: nil)
        library.mergeAccount(liked: [], albums: [], playlists: [removed, kept], artists: [])
        #expect(library.playlists == [removed, kept])
    }
}
