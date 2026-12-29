import KodaCore
import SwiftUI

/// What can be done with a song, shared by its long-press menu and its ellipsis button.
struct SongMenuItems: View {
    let song: Song
    /// Under the player's ellipsis there is only so much room above it or below it, and a longer menu
    /// scrolls: there what is used most is side by side at the top. Like is the heart beside it.
    var isInPlayer = false
    /// The menu of whatever is playing: it is on already, so there is no putting it next or last, nor pinning it.
    var isNowPlaying = false
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library

    /// Says so when another version of the playing song is heard, as YouTube holds the song back.
    private var standInNote: String? { player.current?.id == song.id ? player.currentStandIn?.note : nil }

    private var isPlaying: Bool { isNowPlaying || isInPlayer }

    @ViewBuilder private var queueItems: some View {
        if !isPlaying {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([song]) }
            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue([song]) }
        }
        radioItem
    }

    @ViewBuilder private var radioItem: some View {
        if !song.isSoundCloud {
            Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") { player.startRadio(from: song) }
        }
    }

    private var isShort: Bool { isInPlayer && !Platform.isMac }

    @ViewBuilder private var shareItem: some View {
        if song.isSoundCloud {
            if let link = song.shareURL {
                ShareLink(item: link) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        } else {
            Button(isShort ? "Share" : "Share Song…", systemImage: "square.and.arrow.up") { model.share(song) }
        }
    }

    var body: some View {
        if let standInNote {
            Section(standInNote) { firstItems }
        } else {
            Section { firstItems }
        }
        if isShort {
            shortRest
        } else {
            rest
        }
    }

    @ViewBuilder private var firstItems: some View {
        if isShort {
            ControlGroup {
                Button("Playlist", systemImage: "text.badge.plus") { model.addToPlaylist([song]) }
                    .accessibilityLabel("Add to Playlist")
                if !song.isSoundCloud { DownloadMenuItem(song: song) }
                shareItem
            }
        } else {
            queueItems
        }
    }

    @ViewBuilder private var shortRest: some View {
        Section {
            radioItem
            goToItems
            if !song.isSoundCloud { SendToDeviceMenu(item: CloudSendItem(song: song)) }
            NotInterestedMenu(song: song)
        }
    }

    @ViewBuilder private var goToItems: some View {
        if let album = song.album {
            Button("Go to Album", systemImage: "square.stack") {
                model.open(.album(AlbumSummary(id: album.id, title: album.title, artistLine: song.artistLine, artists: song.artists, artwork: song.artwork)))
            }
        }
        GoToArtistItems(song: song) { model.open(.artist($0)) }
    }

    @ViewBuilder private var rest: some View {
        Section {
            let liked = library.isLiked(song)
            Button(liked ? "Remove from Liked" : "Like", systemImage: liked ? "heart.slash" : "heart") { library.toggleLike(song) }
            AddToPlaylistMenu(songs: [song])
            if !song.isSoundCloud { DownloadMenuItem(song: song) }
            if !isPlaying { PinMenuItem(pin: .song(song)) }
            goToItems
            shareItem
            if !song.isSoundCloud {
                SendToDeviceMenu(item: CloudSendItem(song: song))
            }
        }
        Section {
            NotInterestedMenu(song: song)
        }
    }
}

/// Pins to the top of Library, or unpins, as Music's Pin.
struct PinMenuItem: View {
    let pin: Pin
    @Environment(Library.self) private var library

    var body: some View {
        let pinned = library.isPinned(pin)
        Button(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") {
            withAnimation(.smooth) { library.togglePin(pin) }
        }
    }
}

/// Keeps a playlist out of Library's lists, or brings it back. Nothing is removed, here or on the
/// account, so it is offered for the account's own playlists too. Shows only for one in the library.
struct HidePlaylistMenuItem: View {
    let playlist: Pin
    @Environment(Library.self) private var library

    var body: some View {
        if library.canHide(playlist) {
            let hidden = library.isHidden(playlist)
            Button(hidden ? "Show in Library" : "Hide from Library", systemImage: hidden ? "eye" : "eye.slash") {
                withAnimation(.smooth) { library.setHidden(playlist, !hidden) }
            }
        }
    }
}

/// The + of an album, playlist or artist page: adds it to the Library, the plus turning into
/// a tick in place to say so.
struct LibraryToggleButton: View {
    let isSaved: Bool
    let toggle: () -> Void

    var body: some View {
        Button(isSaved ? "Remove from Library" : "Add to Library", systemImage: isSaved ? "checkmark" : "plus", action: toggle)
            .contentTransition(.symbolEffect(.replace))
            .sensoryFeedback(trigger: isSaved) { _, saved in saved ? .success : .impact(weight: .light) }
            .help(isSaved ? "Remove from Library" : "Add to Library")
    }
}

/// "Suggest less" for a song or the artists on it: kept out of Home, mixes, radio and autoplay
/// from then on. The playing song, turned down, is skipped at once.
struct NotInterestedMenu: View {
    let song: Song
    /// Asked for less of the song, or of one of its artists.
    var onHide: () -> Void = {}
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library

    var body: some View {
        let artists = song.artists.filter { $0.id != nil }
        if library.notInterested.songs.contains(where: { $0.id == song.id }) {
            Button("Suggest This Song Again", systemImage: "hand.thumbsup") { library.unhide(song) }
        } else if artists.isEmpty {
            Button("Suggest Less of This Song", systemImage: "hand.thumbsdown") { hide { library.hide(song) } }
        } else {
            Menu("Suggest Less", systemImage: "hand.thumbsdown") {
                Button("This Song", systemImage: "music.note") { hide { library.hide(song) } }
                ForEach(artists, id: \.self) { artist in
                    if library.isHidden(artist: artist) {
                        Button("Suggest \(artist.name) Again", systemImage: "hand.thumbsup") { library.unhide(artist: artist) }
                    } else {
                        Button("Songs by \(artist.name)", systemImage: "music.mic") { hide { library.hide(artist: artist) } }
                    }
                }
            }
        }
    }

    private func hide(_ change: () -> Void) {
        change()
        onHide()
        if player.current?.id == song.id, library.isHidden(song) { player.next() }
    }
}

/// The ellipsis button at the end of a song row.
struct SongMenuButton: View {
    let song: Song

    var body: some View {
        if Platform.isMac {
            MacMoreMenu(size: 28, isGlass: false) { SongMenuItems(song: song) }
        } else {
            phoneMenu
        }
    }

    private var phoneMenu: some View {
        Menu {
            SongMenuItems(song: song)
        } label: {
            Image(systemName: "ellipsis")
                .font(.scaled(.body).weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel("More")
    }
}
