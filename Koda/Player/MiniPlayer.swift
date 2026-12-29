import KodaCore
import SwiftUI

#if os(iOS)
/// The bar above the tabs: what is playing, play/pause and skip. A tap opens Now Playing.
///
/// When the tab bar shrinks on scroll the system moves the accessory inline
/// beside it, where there is room for less, so skip goes. Nothing else changes: the pill is as tall
/// there, and an artist's line that came and went moved the title up and down each time (#77).
struct MiniPlayer: View {
    /// Where Now Playing's zoom source is, on the thumbnail.
    let zoom: Namespace.ID
    let flight: PlayerArtworkFlight
    let open: () -> Void
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.displayScale) private var scale

    private var isInline: Bool { placement == .inline }

    static let coverSize: CGFloat = 30

    @State private var slide = MiniPlayerSlide()

    private var songs: MiniPlayerTitles.Songs {
        .init(before: player.itemBefore?.song, current: player.current, after: player.itemAfter?.song)
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                // The place of the cover, for the zoom.
                Color.clear
                    .frame(width: Self.coverSize, height: Self.coverSize)
                    .playerZoomThumbnail(in: zoom)
                    .overlay { cover }
                MiniPlayerTitles(songs: songs, slide: slide, isCovered: model.isNowPlayingPresented)
                    .padding(.horizontal, -MiniPlayerTitles.fade)
                    // VoiceOver finds nothing in the views UIKit hosts there.
                    .accessibilityRepresentation { MiniPlayerTitle(song: player.current) }
            }
            // Touches go to the layer behind, which the menu belongs to.
            .allowsHitTesting(false)

            PlayPauseButton(size: 20)
            if !isInline {
                SkipButton(isBack: false, size: 18, width: 36, height: 36)
            }
        }
        // Music's inset: the artwork sits as far in from the pill's rounded end as the controls
        // at the other, never against the curve.
        .padding(.leading, 14)
        .padding(.trailing, 8)
        // Now Playing's card brings its own copy down with it as it closes (#77).
        .opacity(flight.isLanding ? 0 : 1)
        .animation(nil, value: flight.isLanding)
        // The tab bar draws its glass a little outside the player's own content, so the snow
        // settles on that, the container it sits in.
        .snowLedge(capsule: true, fillsContainer: true, lights: true)
        .background { MiniPlayerHold(song: player.current, isInline: isInline, slide: slide, open: open) }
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
        ZStack {
            ArtworkView(artwork: player.current?.artwork, size: Self.coverSize, cornerRadius: 7)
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
                _ = await ImagePipeline.shared.image(url, pixels: Int((Self.coverSize * scale).rounded(.up)))
            }
        }
    }
}

struct MiniPlayerTitle: View {
    let song: Song?
    /// In the mini-player itself, whose long lines scroll, and in the menu's copy of it.
    var pace: TitlePace?

    static var titleFont: Font { Font.scaled(.subheadline).weight(.semibold) }

    /// As plain texts, for the mini-player's own lines too (`TitleView`).
    static func title(of song: Song?) -> some View {
        Text(song?.title ?? "Not Playing").font(titleFont)
    }

    static func artist(of song: Song) -> some View {
        Text(song.artistLine).font(.scaled(.caption)).foregroundStyle(.secondary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FadingLine(badge: song?.isExplicit == true, part: .title, pace: pace) { Self.title(of: song) }
                .font(Self.titleFont)
            if let song { FadingLine(part: .artist, pace: pace) { Self.artist(of: song) } }
        }
    }
}

nonisolated enum FadingLineMetrics {
    static let fade: CGFloat = 12
    /// Before the badge.
    static let gap: CGFloat = 4
}

/// One line that fades out at the end of its space, with the badge after it always in sight.
///
/// The mini-player's width changes with the tab bar's. Text cut short with dots is set anew for
/// each width, so the end of every long title jumped as the bar shrank and grew. This is drawn
/// once, whole, and only covered (#77). One too long for its space scrolls to show the rest (`Ticker`).
private struct FadingLine<Line: View>: View {
    let badge: Bool
    let part: TitlePace.Part
    let pace: TitlePace?
    let line: Line
    @State private var width: CGFloat = 0
    @State private var overflows = false
    /// Stays once it has been needed: the pill grows back while the line may be on its way.
    @State private var hasTicker: Bool

    init(badge: Bool = false, part: TitlePace.Part, pace: TitlePace?, @ViewBuilder line: () -> Line) {
        self.badge = badge
        self.part = part
        self.pace = pace
        self.line = line()
        // A copy of a line on its way is there from its first frame, not from its second.
        _hasTicker = State(initialValue: pace?.followsTicker(part) == true)
    }

    fileprivate static var fade: CGFloat { FadingLineMetrics.fade }

    var body: some View {
        Row {
            line
                .lineLimit(1)
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .opacity(hasTicker ? 0 : 1)
                .overlay {
                    if let pace, hasTicker {
                        Ticker(line: line.lineLimit(1).fixedSize(), part: part, pace: pace, overflows: overflows)
                    }
                }
                // Nothing to fade while it fits.
                .padding(.trailing, Self.fade)
                .frame(minWidth: 0, alignment: .leading)
                .onGeometryChange(for: Bool.self) { [width] in width > 0 && $0.size.width < width + Self.fade - 1 } action: {
                    overflows = $0
                    if $0 { hasTicker = pace != nil }
                }
                .mask {
                    HStack(spacing: 0) {
                        // Letters reach out past their line, and those that scroll away fade out
                        // there, as under the soft edge of the titles in the pill itself.
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: MiniPlayerTitles.fade)
                            .padding(.vertical, -4)
                            .padding(.leading, -MiniPlayerTitles.fade)
                        Color.black.padding(.vertical, -4)
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: Self.fade)
                            .padding(.vertical, -4)
                    }
                }
            if badge { ExplicitBadge() }
        }
    }

    private struct Row: Layout {
        private let gap = FadingLineMetrics.gap

        private func widths(_ room: CGFloat?, _ parts: Subviews) -> (line: CGFloat, badge: CGFloat) {
            let badge = parts.count > 1 ? parts[1].sizeThatFits(.unspecified).width + gap : 0
            // With its padding, which may run out under the badge as nothing is drawn there.
            let whole = parts[0].sizeThatFits(.unspecified).width
            guard let room, room.isFinite else { return (whole, badge) }
            let fits = whole - FadingLine.fade + badge <= room
            return (fits ? whole : max(room - badge, 0), badge)
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let widths = widths(proposal.width, subviews)
            let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
            return CGSize(width: min(widths.line + widths.badge, proposal.width ?? .infinity), height: height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let widths = widths(bounds.width, subviews)
            let line = subviews[0].dimensions(in: .init(width: widths.line, height: nil))
            subviews[0].place(at: bounds.origin, proposal: .init(width: widths.line, height: nil))
            guard subviews.count > 1 else { return }
            let whole = subviews[0].sizeThatFits(.unspecified).width - FadingLine.fade
            let badge = subviews[1].dimensions(in: .unspecified)
            subviews[1].place(at: CGPoint(x: bounds.minX + min(whole + gap, bounds.width - badge.width),
                                          y: bounds.minY + line[.lastTextBaseline] - badge[.lastTextBaseline]), proposal: .unspecified)
        }
    }
}

/// The mini-player's title and buttons without its glass, and without its cover unless asked for, laid out as they are there:
/// Now Playing's card brings them down with it as it closes (#77). iOS hides the bar itself for
/// as long as the player is open, so it can't be pictured then.
struct MiniPlayerLine: View {
    let isInline: Bool
    /// The menu's copy of the pill has the cover in it. The closing card brings its own.
    var showsCover = false
    var pace: TitlePace?
    @Environment(Player.self) private var player

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Color.clear.frame(width: MiniPlayer.coverSize, height: MiniPlayer.coverSize)
                    .overlay {
                        if showsCover { ArtworkView(artwork: player.current?.artwork, size: MiniPlayer.coverSize, cornerRadius: 7) }
                    }
                MiniPlayerTitle(song: player.current, pace: pace)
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
        .padding(.leading, 14)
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
                // While it runs through the song it isn't playing it, as in Music.
                PlayPauseSymbol(isPlaying: player.wantsToPlay && !player.isScanning, size: size)
                    .scaleEffect(showRing ? 0.72 : 1)
                    .opacity(showRing ? 0.75 : 1)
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
        .buttonStyle(TransportButtonStyle(diameter: size > 30 ? 60 : size * 1.9))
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
