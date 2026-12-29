import Foundation
import Testing
@testable import KodaCore

/// The explicit mark: read from every kind of row, kept through old files, and never the
/// reason a library or a sync thinks something changed.
@Suite struct ExplicitTests {
    private let badges: [Any] = [["musicInlineBadgeRenderer": ["icon": ["iconType": "MUSIC_EXPLICIT_BADGE"]]]]

    private func album(_ extra: [String: Any]) -> JSON {
        var row: [String: Any] = [
            "title": ["runs": [["text": "Some Album"]]],
            "subtitle": ["runs": [["text": "Album"], ["text": " • "], ["text": "Some Artist"]]],
            "navigationEndpoint": ["browseEndpoint": ["browseId": "MPREb_some"]],
        ]
        row.merge(extra) { $1 }
        return JSON(row)
    }

    // MARK: Real responses

    @Test func albumPageAndItsTracks() throws {
        let page = try #require(Pages.album(try fixture("album"), id: "MPREb_TH6Wut5eTMQ"))
        #expect(page.album.isExplicit == true)
        #expect(page.songs.filter { $0.isExplicit == true }.count == 10)
        #expect(page.songs.filter { $0.isExplicit == nil }.count == 4)
        #expect(page.otherVersions.contains { $0.isExplicit == true })
        // The song that stands in for a video keeps the mark.
        let songs = Pages.withSongVersions(page.songs, audio: Pages.playlistSongs(try fixture("album-audio")))
        #expect(songs.map(\.isExplicit) == page.songs.map(\.isExplicit))
    }

    @Test func artistPageRowsAndCards() throws {
        let page = try #require(Pages.artist(try fixture("artist"), id: "UClYV6hHlupm_S_ObS1W-DYw"))
        #expect(page.topSongs.filter { $0.isExplicit == true }.count == 1)
        #expect((page.albums + page.singles).contains { $0.isExplicit == true })
        #expect((page.albums + page.singles).contains { $0.isExplicit == nil })
    }

    @Test func searchRows() throws {
        let results = Pages.search(try fixture("search-all"))
        let marked = (results.topSongs + results.songs + results.videos).filter { $0.isExplicit == true }.count
            + results.albums.filter { $0.isExplicit == true }.count
        #expect(marked > 0)
    }

    @Test func queueRows() throws {
        let songs = Pages.queue(try fixture("next-song")).songs
        #expect(songs.filter { $0.isExplicit == true }.count == 10)
        #expect(songs.contains { $0.isExplicit == nil })
    }

    // MARK: Shapes

    @Test func onlyTheCardsOwnExplicitBadgeCounts() {
        func mark(_ row: JSON) -> Bool? {
            guard case .album(let album)? = Rows.item(twoRow: row) else { return false }
            return album.isExplicit
        }
        #expect(mark(album(["subtitleBadges": badges])) == true)
        #expect(mark(album([:])) == nil)
        #expect(mark(album(["subtitleBadges": [["musicInlineBadgeRenderer": ["icon": ["iconType": "SOME_OTHER_BADGE"]]]]])) == nil)
        #expect(mark(album(["menu": ["badges": badges]])) == nil)
    }

    @Test func aSongCardAndTheTopResult() throws {
        let card = JSON([
            "title": ["runs": [["text": "Some Song"]]],
            "subtitle": ["runs": [["text": "Some Artist"]]],
            "navigationEndpoint": ["watchEndpoint": ["videoId": "someSong"]],
            "subtitleBadges": badges,
        ] as [String: Any])
        guard case .song(let song)? = Rows.item(twoRow: card) else { Issue.record("expected a song"); return }
        #expect(song.isExplicit == true)

        func top(_ endpoint: [String: Any]) -> MusicItem? {
            Pages.search(JSON(["musicCardShelfRenderer": [
                "title": ["runs": [["text": "Some Title", "navigationEndpoint": endpoint]]],
                "subtitle": ["runs": [["text": "Some Artist"]]],
                "subtitleBadges": badges,
            ]] as [String: Any])).top
        }
        guard case .album(let album)? = top(["browseEndpoint": ["browseId": "MPREb_some"]]) else { Issue.record("expected an album"); return }
        #expect(album.isExplicit == true)
        guard case .song(let topSong)? = top(["watchEndpoint": ["videoId": "someSong"]]) else { Issue.record("expected a song"); return }
        #expect(topSong.isExplicit == true)
    }

    @Test func soundCloudSaysSoOnlyWhenTrue() {
        func mark(_ publisher: [String: Any]?) -> Bool? {
            var track: [String: Any] = ["id": 1, "title": "Some Upload", "user": ["username": "Someone"]]
            if let publisher { track["publisher_metadata"] = publisher }
            return SoundCloudRules.song(JSON(track))?.isExplicit
        }
        #expect(mark(["explicit": true]) == true)
        #expect(mark(["explicit": false]) == nil)
        #expect(mark(["artist": "Someone"]) == nil)
        #expect(mark(nil) == nil)
    }

    // MARK: Saved files

    @Test func oldFilesReadAndUnmarkedItemsAreWrittenAsBefore() throws {
        let decoder = JSONDecoder()
        let song = try decoder.decode(Song.self, from: Data(#"{"id":"a","title":"Song","artistLine":"Artist","artists":[],"isVideo":false}"#.utf8))
        #expect(song == Song(id: "a", title: "Song", artistLine: "Artist"))
        let album = try decoder.decode(AlbumSummary.self, from: Data(#"{"id":"MPRE1","title":"Album","artistLine":"Artist","artists":[]}"#.utf8))
        #expect(album == AlbumSummary(id: "MPRE1", title: "Album", artistLine: "Artist"))
        #expect(!String(decoding: try JSONEncoder().encode(song), as: UTF8.self).contains("isExplicit"))
        #expect(!String(decoding: try JSONEncoder().encode(album), as: UTF8.self).contains("isExplicit"))

        let marked = Song(id: "a", title: "Song", artistLine: "Artist", isExplicit: true)
        #expect(try decoder.decode(Song.self, from: JSONEncoder().encode(marked)).isExplicit == true)
    }
}

@MainActor
@Suite struct ExplicitLibraryTests {
    private let song = Song(id: "s1", title: "Song", artistLine: "Artist")
    private let album = AlbumSummary(id: "MPRE1", title: "Album", artistLine: "Artist")
    private var markedSong: Song { Song(id: "s1", title: "Song", artistLine: "Artist", isExplicit: true) }
    private var markedAlbum: AlbumSummary { AlbumSummary(id: "MPRE1", title: "Album", artistLine: "Artist", isExplicit: true) }

    private func library() -> Library {
        let library = Library(directory: nil)
        library.recordPlay(song)
        library.setLiked(song, true)
        library.toggleSave(album)
        library.pin(.album(album))
        library.createPlaylist(named: "Mine", songs: [song])
        return library
    }

    @Test func savedItemsPickUpTheMark() {
        let library = library()
        var told = 0
        library.onChange = { _ in told += 1 }
        let modified = library.userPlaylists[0].modified
        library.learnExplicit(songs: [markedSong], albums: [markedAlbum])
        #expect(library.liked == [markedSong])
        #expect(library.recent == [markedSong])
        #expect(library.albums == [markedAlbum])
        #expect(library.userPlaylists[0].songs == [markedSong])
        #expect(library.songStats["s1"]?.song == markedSong)
        guard case .album(let pinned)? = library.pins.first else { Issue.record("expected an album"); return }
        #expect(pinned.isExplicit == true)
        #expect(library.userPlaylists[0].modified == modified, "not an edit")
        #expect(told == 0)

        // Fresh data without the mark, such as another row's, doesn't take it away.
        library.learnExplicit(songs: [song], albums: [album])
        library.recordPlay(song)
        #expect(library.liked == [markedSong] && library.recent == [markedSong] && library.albums == [markedAlbum])
    }

    @Test func anAccountSyncMarksWhatIsAlreadyLiked() {
        let library = library()
        var mirror = AccountMirror()
        library.reconcile(with: AccountLibrary(liked: [markedSong], albums: [markedAlbum]), mirror: &mirror)
        #expect(library.liked == [markedSong])
        #expect(library.albums == [markedAlbum])
    }

    @Test func theMarkIsNeverAChangeToSync() throws {
        let library = library()
        var mirror = CloudMirror()
        let before = CloudLibrary.state(of: library)
        for change in CloudLibrary.changes(in: library, since: mirror) {
            mirror.set(change.collection, change.key, version: .init(ms: 1, count: 0, device: "phone"), value: change.value)
        }
        library.learnExplicit(songs: [markedSong], albums: [markedAlbum])
        #expect(CloudLibrary.state(of: library) == before)
        #expect(CloudLibrary.changes(in: library, since: mirror).isEmpty)
        let draft = CloudPlaylists.draft(of: library.userPlaylists[0], current: nil, offline: false)
        #expect((draft["songs"] as? [[String: Any]])?.first?["isExplicit"] == nil)
        let plays = CloudHistory().unsent(in: library, heard: [:], now: Date().addingTimeInterval(3600))
        #expect(plays.count == 1)
        #expect(plays.allSatisfy { !String(decoding: $0.value, as: UTF8.self).contains("isExplicit") })
    }

    @Test func aCopyFromAnotherDeviceKeepsTheMarkHere() {
        let library = library()
        library.learnExplicit(songs: [markedSong], albums: [markedAlbum])
        library.applySynced(liked: song, true)
        library.applySynced(album: album, saved: true)
        let playlist = library.userPlaylists[0]
        library.applySynced(userPlaylist: playlist.id, name: "Renamed", summary: nil, songs: [song], created: playlist.created)
        #expect(library.liked == [markedSong])
        #expect(library.albums == [markedAlbum])
        #expect(library.userPlaylists[0].songs == [markedSong])
    }
}
