import KodaCore
import SwiftUI

#if os(iOS)
/// The bar above the tabs: what is playing, play/pause and skip. A tap opens Now Playing.
///
/// When the tab bar shrinks on scroll the system moves the accessory inline
/// beside it, where there is room for less, so the subtitle and skip go.
struct MiniPlayer: View {
    /// Where Now Playing's zoom source is, on the thumbnail.
    let zoom: Namespace.ID
    let flight: PlayerArtworkFlight
    let open: () -> Void
    @Environment(Player.self) private var player
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.displayScale) private var scale

    private var isInline: Bool { placement == .inline }

    @State private var slide = MiniPlayerSlide()

    private var songs: MiniPlayerTitles.Songs {
        .init(before: player.itemBefore?.song, current: player.current, after: player.itemAfter?.song)
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                // The place of the cover, for the zoom.
                Color.clear
                    .frame(width: isInline ? 26 : 30, height: isInline ? 26 : 30)
                    .playerZoomThumbnail(in: zoom)
                    .overlay { cover }
                MiniPlayerTitles(songs: songs, isInline: isInline, slide: slide)
                    .padding(.horizontal, -MiniPlayerTitles.fade)
                    // VoiceOver finds nothing in the views UIKit hosts there.
                    .accessibilityRepresentation { MiniPlayerTitle(song: player.current, isInline: isInline) }
            }
            // Touches go to the layer behind, which the menu belongs to.
            .allowsHitTesting(false)

            PlayPauseButton(size: 20)
            if !isInline {
                Button {
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.scaledSystem(size: 18))
                        .frame(width: 36, height: 36)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(player.current == nil)
                .accessibilityLabel("Next")
            }
        }
        // Music's inset: the artwork sits as far in from the pill's rounded end as the controls
        // at the other, never against the curve.
        .padding(.leading, isInline ? 10 : 14)
        .padding(.trailing, 8)
        // Now Playing's card brings its own copy down with it as it closes (#77).
        .opacity(flight.isLanding ? 0 : 1)
        .animation(nil, value: flight.isLanding)
        // The tab bar draws its glass a little outside the player's own content, so the snow
        // settles on that, the container it sits in.
        .snowLedge(capsule: true, fillsContainer: true, lights: true)
        // On an empty layer of its own: iOS lifts whatever the menu is on, and the title, cover
        // and buttons came loose from the pill, which stayed where it was (#77).
        .background {
            Color.clear.contentShape(.rect).modifier(MiniPlayerMenu(song: player.current))
        }
        .onTapGesture {
            guard player.current != nil else { return }
            open()
        }
        .gesture(MiniPlayerSwipe(slide: slide, open: open) { isBack, hadNeighbour in
            if isBack { player.previous(orRestart: !hadNeighbour) } else { player.next() }
        })
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Open Now Playing") { open() }
        .accessibilityAction(named: "Previous Song") { player.previous() }
        .accessibilityAction(named: "Next Song") { player.next() }
    }

    /// Stays put while the titles slide, and fades over to the next song's.
    private var cover: some View {
        let size: CGFloat = isInline ? 26 : 30
        return ZStack {
            ArtworkView(artwork: player.current?.artwork, size: size, cornerRadius: isInline ? 6 : 7)
                .id(player.current?.id)
                .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.25), value: player.current?.id)
        // Keep the source in the layout, but let the traveling cover be the only
        // visible copy while UIKit brings the whole accessory back into view.
        .opacity(flight.isMoving ? 0 : 1)
        .animation(nil, value: flight.isMoving)
        // In memory before they are swiped to, or the fade would be to a grey square.
        .task(id: [songs.after?.artwork, songs.before?.artwork]) {
            for artwork in [songs.after?.artwork, songs.before?.artwork] {
                guard !Task.isCancelled, let url = artwork?.url(pixels: 120) else { continue }
                _ = await ImagePipeline.shared.image(url, pixels: Int((size * scale).rounded(.up)))
            }
        }
    }
}

/// Hold the bar for the song's menu, as in Music.
private struct MiniPlayerMenu: ViewModifier {
    let song: Song?

    func body(content: Content) -> some View {
        content.contextMenu {
            if let song { SongMenuItems(song: song) }
        } preview: {
            // It goes as the menu begins to close.
            if let song { MiniPlayerPreview(song: song).onDisappear { PlayerCoverZoom.bounceBar() } }
        }
    }
}

/// The song over its menu. A small cover: the big one of `SongPreview` left the menu so little
/// room that its last row had to be scrolled to.
private struct MiniPlayerPreview: View {
    let song: Song

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(artwork: song.artwork, size: 52, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.scaled(.headline)).lineLimit(1)
                Text(song.artistLine).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(width: 320)
    }
}

struct MiniPlayerTitle: View {
    let song: Song?
    let isInline: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(song?.title ?? "Not Playing")
                .font(.scaled(.subheadline).weight(.semibold))
                .lineLimit(1)
            if !isInline, let artist = song?.artistLine {
                Text(artist)
                    .font(.scaled(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

/// The mini-player's title and buttons without its cover or glass, laid out as they are there:
/// Now Playing's card brings them down with it as it closes (#77). iOS hides the bar itself for
/// as long as the player is open, so it can't be pictured then.
struct MiniPlayerLine: View {
    let isInline: Bool
    @Environment(Player.self) private var player

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Color.clear.frame(width: isInline ? 26 : 30, height: isInline ? 26 : 30)
                MiniPlayerTitle(song: player.current, isInline: isInline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Image(systemName: player.wantsToPlay ? "pause.fill" : "play.fill")
                .font(.scaledSystem(size: 20))
                .frame(width: 36, height: 36)
            if !isInline {
                Image(systemName: "forward.fill")
                    .font(.scaledSystem(size: 18))
                    .frame(width: 36, height: 36)
            }
        }
        .padding(.leading, isInline ? 10 : 14)
        .padding(.trailing, 8)
        .frame(maxHeight: .infinity)
    }
}

#endif

/// Play/pause; while the song loads a ring circles it and the glyph dims, so the
/// button still says what a tap will do.
struct PlayPauseButton: View {
    var size: CGFloat
    @Environment(Player.self) private var player
    @State private var taps = 0
    @State private var showRing = false

    var body: some View {
        Button {
            taps += 1
            player.togglePlayPause(from: "the play button")
        } label: {
            ZStack {
                Image(systemName: player.wantsToPlay ? "pause.fill" : "play.fill")
                    .font(.scaledSystem(size: showRing ? size * 0.72 : size))
                    .opacity(showRing ? 0.75 : 1)
                    .contentTransition(.symbolEffect(.replace.downUp))
                if showRing {
                    BufferingRing(lineWidth: size > 30 ? 3 : 2)
                        .padding(size > 30 ? 4 : 3)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .frame(width: size * 1.8, height: size * 1.8)
            .animation(.spring(response: 0.35, dampingFraction: 0.75), value: showRing)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(player.current == nil)
        .sensoryFeedback(.impact(weight: .medium), trigger: taps)
        // A prepared handoff may buffer for just a few frames. Avoid resizing
        // the button twice while its play symbol is changing to pause.
        .task(id: player.isBuffering) {
            guard player.isBuffering else { showRing = false; return }
            do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
            if !Task.isCancelled && player.isBuffering { showRing = true }
        }
        .accessibilityLabel(player.wantsToPlay ? "Pause" : "Play")
        .accessibilityValue(player.isBuffering ? "Loading" : "")
    }
}
