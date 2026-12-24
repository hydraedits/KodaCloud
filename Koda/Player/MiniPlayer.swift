import KodaCore
import SwiftUI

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

    private var isInline: Bool { placement == .inline }

    /// How far the songs have been dragged sideways.
    @State private var dragX: CGFloat = 0
    /// How wide the part that slides is: one song's worth.
    @State private var width: CGFloat = 0
    /// Which way the finger set off, for as long as it is down.
    @State private var axis: Axis?
    @State private var skips = 0

    /// A song in the strip, by its place in the queue: the one that slides in stays the same view
    /// when it becomes the current one, so nothing about it is loaded or drawn anew.
    private struct Entry: Identifiable {
        let id: UUID
        let song: Song
        /// −1 for the song before, 0 for this one, 1 for the next.
        let place: CGFloat
    }

    private var entries: [Entry] {
        guard let current = player.current else { return [] }
        let id = player.queue.current?.id ?? UUID()
        let before = player.itemBefore, after = player.itemAfter
        var all = [Entry(id: id, song: current, place: 0)]
        if let after, after.id != id { all.append(Entry(id: after.id, song: after.song, place: 1)) }
        if let before, before.id != id, before.id != after?.id || dragX > 0 {
            // Two songs on repeat are each other's neighbour on both sides.
            all.removeAll { $0.id == before.id }
            all.insert(Entry(id: before.id, song: before.song, place: -1), at: 0)
        }
        return all
    }

    var body: some View {
        HStack(spacing: 12) {
            // The place of the cover, for the zoom: it stays put while the songs slide.
            Color.clear
                .frame(width: isInline ? 26 : 30, height: isInline ? 26 : 30)
                .playerZoomThumbnail(in: zoom)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(maxHeight: .infinity)
                .overlay { strip }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }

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
        .contentShape(.rect)
        .onTapGesture {
            guard player.current != nil else { return }
            open()
        }
        .simultaneousGesture(swipe)
        .modifier(MiniPlayerMenu(song: player.current))
        .sensoryFeedback(.impact(weight: .light), trigger: skips)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Open Now Playing") { open() }
        .accessibilityAction(named: "Previous Song") { player.previous() }
        .accessibilityAction(named: "Next Song") { player.next() }
    }

    /// This song with the ones either side of it, a width apart, as in Music's mini player.
    private var strip: some View {
        ZStack(alignment: .leading) {
            if entries.isEmpty { cell(nil) }
            ForEach(entries) { entry in
                cell(entry.song, isCurrent: entry.place == 0)
                    .offset(x: entry.place * (width + Self.gap) + dragX)
                    .accessibilityHidden(entry.place != 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // The songs leave and arrive through a soft edge, not a cut one. The cover's own place
        // is inside it.
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: Self.fade)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: dragX == 0 ? 0 : Self.fade)
            }
            .padding(.leading, -Self.fade)
        }
    }

    private func cell(_ song: Song?, isCurrent: Bool = true) -> some View {
        HStack(spacing: 8) {
            ArtworkView(artwork: song?.artwork, size: isInline ? 26 : 30, cornerRadius: isInline ? 6 : 7)
                // Keep the source in the layout, but let the traveling cover be the only
                // visible copy while UIKit brings the whole accessory back into view.
                .opacity(flight.isMoving && isCurrent ? 0 : 1)
                .animation(nil, value: flight.isMoving)
            MiniPlayerTitle(song: song, isInline: isInline)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static let gap: CGFloat = 12
    private static let fade: CGFloat = 8

    /// Swipe the song left for the next one, right for the one before, or the bar up for Now
    /// Playing, as with Music's mini player.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard player.current != nil else { return }
                let move = value.translation
                if axis == nil { axis = abs(move.width) > abs(move.height) ? .horizontal : .vertical }
                guard axis == .horizontal else {
                    // Once, and then not again until the finger is lifted.
                    if move.height < -Self.lift, abs(move.width) < -move.height { axis = nil; open() }
                    return
                }
                // From the song: the buttons are only to be pressed.
                guard value.startLocation.x < width + 20 else { return }
                let isBack = move.width > 0
                let hasNeighbour = isBack ? player.itemBefore != nil : player.itemAfter != nil
                // With nothing to show on that side it gives a little and holds.
                dragX = hasNeighbour ? min(max(move.width, -width - Self.gap), width + Self.gap) : move.width * 0.3
            }
            .onEnded { value in
                defer { axis = nil }
                guard axis == .horizontal, dragX != 0 else { return }
                let isBack = dragX > 0
                let far = value.predictedEndTranslation.width
                let goes = isBack ? far > width * 0.5 : far < -width * 0.5
                let speed = value.velocity.width
                let hasNeighbour = isBack ? player.itemBefore != nil : player.itemAfter != nil
                if goes {
                    skips += 1
                    // The song coming in is the current one now, and stays where the finger left it.
                    // One update for both: the strip was seen moved over with the old songs still in it.
                    var still = Transaction()
                    still.disablesAnimations = true
                    withTransaction(still) {
                        if isBack { player.previous(orRestart: !hasNeighbour) } else { player.next() }
                        if hasNeighbour { dragX += (isBack ? -1 : 1) * (width + Self.gap) }
                    }
                }
                let push = dragX == 0 ? 0 : min(max(speed / -dragX, 0), 20)
                withAnimation(.interpolatingSpring(duration: 0.35, bounce: 0, initialVelocity: push)) { dragX = 0 }
            }
    }

    /// How far up a finger goes to open Now Playing.
    private static let lift: CGFloat = 18
}

/// Hold the bar for the song's menu, as in Music.
private struct MiniPlayerMenu: ViewModifier {
    let song: Song?

    func body(content: Content) -> some View {
        content.contextMenu {
            if let song { SongMenuItems(song: song) }
        } preview: {
            if let song { SongPreview(song: song) }
        }
    }
}

private struct MiniPlayerTitle: View {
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
