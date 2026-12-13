import KodaCore
import SwiftUI

/// Lyrics for the playing song: synced ones follow the song (word by word when the
/// provider has word timing) and a tap on a line seeks to it.
struct LyricsPanel: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @State private var state: LoadState<LyricsDocument?> = .loading
    /// The last lyrics shown, kept past the panel: Queue takes Lyrics' place, so opening Lyrics
    /// again builds a new panel, and one that started out loading slid up empty, its words fading
    /// in where they belong after it stopped.
    @MainActor private static var shownLast: (request: LyricsRequest, lyrics: LyricsDocument?)?

    private var request: LyricsRequest {
        LyricsRequest(songId: player.current?.id, sources: app.settings.lyricsSources)
    }

    /// What is on screen: while this panel looks lyrics up, the ones it showed last time, if they
    /// are this song's.
    private var shown: LoadState<LyricsDocument?> {
        if case .loading = state, let last = Self.shownLast, last.request == request { return .loaded(last.lyrics) }
        return state
    }

    var body: some View {
        Group {
            switch shown {
            case .loading:
                LyricsLoading()
            case .failed, .loaded(nil):
                ContentUnavailableView("No Lyrics", systemImage: "quote.bubble", description: Text("Lyrics for this song aren't available."))
                    .foregroundStyle(Color.primary)
            case .loaded(let document?):
                Group {
                    switch document.lyrics {
                    case .plain(let text): PlainLyrics(text: text, languageHint: document.languageHint)
                    case .synced(let lines): SyncedLyrics(lines: lines, languageHint: document.languageHint)
                    }
                }
                .id(request)
            }
        }
        .frame(maxHeight: .infinity)
        .task(id: request) {
            guard let song = player.current else { return }
            let asked = request
            state = .loading
            let found = await app.lyrics.document(for: song, sources: app.settings.lyricsSources)
            guard !Task.isCancelled, request == asked else { return }
            state = .loaded(found)
            Self.shownLast = (asked, found)
        }
    }
}

/// What the panel looks lyrics up for; a change of song or of sources looks again.
private struct LyricsRequest: Hashable {
    var songId: String?
    var sources: [LyricsSource]
}
