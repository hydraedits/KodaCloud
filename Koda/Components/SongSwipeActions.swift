import KodaCore
import SwiftUI

/// Actions shared by song lists. Full swipes wait for an explicit button tap, so browsing
/// cannot accidentally change a Like, remove a download, or enqueue a song twice.
struct SongSwipeActions: ViewModifier {
    let song: Song
    var removal: Removal?
    var enabled = true
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(Downloads.self) private var downloads

    enum Removal {
        case unlike, download, playlist(UUID), history(PlayRun)
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                if enabled { queueActions }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if enabled { libraryActions }
            }
            .accessibilityActions {
                if enabled {
                    queueActions
                    libraryActions
                }
            }
        #else
        content
        #endif
    }

    private var queueActions: some View {
        Group {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([song]) }
                .tint(.indigo)
            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue([song]) }
                .tint(.orange)
        }
    }

    @ViewBuilder private var libraryActions: some View {
        if let removal { removeButton(removal) }
        else {
            Button(library.isLiked(song) ? "Unlike" : "Like", systemImage: library.isLiked(song) ? "heart.slash" : "heart") {
                library.toggleLike(song)
            }
            .tint(.pink)
        }
        Button("Add to Playlist", systemImage: "text.badge.plus") { app.addToPlaylist([song]) }
            .tint(.blue)
    }

    @ViewBuilder private func removeButton(_ removal: Removal) -> some View {
        switch removal {
        case .unlike:
            Button("Unlike", systemImage: "heart.slash", role: .destructive) { library.setLiked(song, false) }
        case .download:
            Button("Remove Download", systemImage: "trash", role: .destructive) { downloads.remove([song]) }
        case .playlist(let id):
            Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) { library.remove([song], fromPlaylist: id) }
        case .history(let run):
            Button("Remove from History", systemImage: "trash", role: .destructive) { library.removeFromHistory(run) }
        }
    }
}

extension View {
    func songSwipeActions(_ song: Song, removal: SongSwipeActions.Removal? = nil, enabled: Bool = true) -> some View {
        modifier(SongSwipeActions(song: song, removal: removal, enabled: enabled))
    }
}
