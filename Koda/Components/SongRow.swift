import KodaCore
import SwiftUI

/// One song in a list: cover (or track number), title, byline, and its menu.
struct SongRow: View {
    let song: Song
    var number: Int?
    var showsArtwork = true
    var subtitle: String?
    var swipeRemoval: SongSwipeActions.Removal?
    var swipesEnabled = true
    let action: () -> Void

    @Environment(Player.self) private var player
    @Environment(\.navigationPageActivity) private var pageActivity

    private var isCurrent: Bool { player.current?.id == song.id }

    var body: some View {
        Button {
            guard pageActivity?.acceptsTouches != false else { return }
            action()
        } label: {
            HStack(spacing: 12) {
                leading
                VStack(alignment: .leading, spacing: 2) {
                    ExplicitTitle(song)
                        .font(.scaled(.body))
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                        .lineLimit(1)
                    Text(subtitle ?? song.artistLine)
                        .font(.scaled(.subheadline))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                DownloadIndicator(song: song)
                if song.isVideo {
                    Image(systemName: "play.rectangle")
                        .font(.scaled(.caption))
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("Music video")
                }
            }
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        // The row's tap target stops short of the menu button, which sits in the space kept for it.
        .padding(.trailing, 32)
        .overlay(alignment: .trailing) { SongMenuButton(song: song).offset(x: 6) }
        .songMenu(song)
        .songSwipeActions(song, removal: swipeRemoval, enabled: swipesEnabled)
    }

    @ViewBuilder
    private var leading: some View {
        if let number, !showsArtwork {
            ZStack {
                if isCurrent {
                    NowPlayingBars(isPlaying: player.wantsToPlay)
                } else {
                    Text("\(number)")
                        .font(.scaled(.body).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 28)
        } else {
            ArtworkView(artwork: song.artwork, size: 48, cornerRadius: 6)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.black.opacity(0.45))
                        NowPlayingBars(isPlaying: player.wantsToPlay).foregroundStyle(.white)
                    }
                }
        }
    }
}

/// The animated bars on the song that is playing.
struct NowPlayingBars: View {
    var isPlaying: Bool

    var body: some View {
        Image(systemName: "waveform")
            .font(.scaled(.body).weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .symbolEffect(.variableColor.iterative.reversing, options: .repeat(.continuous), isActive: isPlaying)
            .accessibilityLabel(isPlaying ? "Playing" : "Paused")
    }
}

/// Dims a row while pressed, like a list cell.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.primary.opacity(configuration.isPressed ? 0.08 : 0))
                    .padding(.horizontal, -8)
            }
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

extension View {
    /// The song's menu at a long press, with its card over it.
    func songMenu(_ song: Song) -> some View { modifier(SongMenu(song: song)) }
}

private struct SongMenu: ViewModifier {
    let song: Song
    @Environment(ExplicitMarks.self) private var marks: ExplicitMarks?

    func body(content: Content) -> some View {
        content.contextMenu {
            SongMenuItems(song: song)
        } preview: {
            // Drawn apart from the page, it doesn't have what the page's views share.
            SongPreview(song: song).environment(marks)
        }
    }
}

/// What a long press lifts over the menu of a song.
struct SongPreview: View {
    let song: Song
    var opens = false

    var body: some View {
        MenuCard(title: ExplicitTitle(song), subtitle: song.artistLine, artwork: song.artwork, opens: opens)
    }
}

/// The card over a menu, as in Music: a small cover, the name and who it is by, as wide as the menu.
/// With the cover large instead, the menu under it had no room and had to be scrolled. A long name
/// goes on over more lines: this is where to read what the row or the mini-player cut short.
struct MenuCard: View {
    let title: ExplicitTitle
    let subtitle: String?
    let artwork: Artwork?
    var isArtist = false
    /// A tap on the card opens it. A menu of SwiftUI's own only closes at that, and has no arrow.
    var opens = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(artwork: artwork, size: 72, cornerRadius: 10, circle: isArtist)
            VStack(alignment: .leading, spacing: 1) {
                title.wrapped(badge: .scaled(.caption)).font(.scaled(.subheadline).weight(.semibold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.scaled(.footnote)).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if opens {
                Image(systemName: "chevron.right").font(.scaled(.footnote).weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(width: 290)
    }
}
