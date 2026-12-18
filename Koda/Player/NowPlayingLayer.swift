#if os(iOS)
import SwiftUI

/// Now Playing on the phone: a layer over the tabs that rises out of the mini-player and drops
/// back into it, as Music's player does. A cover presented with the system zoom shrank the tabs
/// behind it instead, which showed black round them and moved Home's layout (#77); here the tabs
/// stay exactly where they are. The player is drawn at its real size inside a card that grows
/// from the mini-player's bar to the screen, and its cover flies up from the bar's thumbnail
/// (`CoverFlight`). Swiping down anywhere the player itself doesn't use the drag carries it down
/// with the finger, and letting go early springs it back up.
struct NowPlayingLayer<Player: View>: ViewModifier {
    @Binding var isPresented: Bool
    /// The mini-player's frame in the window, where the card rises from and returns to.
    let source: CGRect?
    /// The mini-player's thumbnail in the window, where the cover flies from and returns to.
    let thumbnail: CGRect?
    @ViewBuilder var player: () -> Player

    /// 0 in the mini-player, 1 filling the screen.
    @State private var openness: CGFloat = 0
    /// In the hierarchy: from the tap until the player has dropped away again.
    @State private var isShown = false
    /// How far the open player has been pulled down.
    @State private var drag: CGFloat = 0
    /// The whole screen, in the window.
    @State private var screen: CGRect = .zero
    /// The tabs' frame: the screen less the status bar and home indicator.
    @State private var safe: CGRect = .zero
    /// The status bar's and home indicator's room, given back to the player as its safe area.
    @State private var insets = EdgeInsets()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var opening: Animation { .spring(duration: 0.5, bounce: 0) }
    private static var closing: Animation { .spring(duration: 0.42, bounce: 0) }

    func body(content: Content) -> some View {
        content
            // Under the open player the tabs are out of reach, as they were under the cover.
            .accessibilityHidden(isShown)
            // The screen, found from the tabs' frame and the status bar's and home indicator's
            // room around it: a clear view told to ignore the safe area here still measures
            // only the tabs' frame.
            .background {
                Color.clear.onGeometryChange(for: LayerBounds.self) { LayerBounds(frame: $0.frame(in: .global), insets: $0.safeAreaInsets) } action: {
                    safe = $0.frame
                    insets = $0.insets
                    screen = CGRect(x: $0.frame.minX - $0.insets.leading, y: $0.frame.minY - $0.insets.top,
                                    width: $0.frame.width + $0.insets.leading + $0.insets.trailing,
                                    height: $0.frame.height + $0.insets.top + $0.insets.bottom)
                }
            }
            .overlay {
                if isShown {
                    // Placed over the whole screen, with the status bar's and home indicator's
                    // room as its safe area, as it had when presented.
                    layer(in: screen)
                        .frame(width: screen.width, height: screen.height)
                        .position(x: screen.midX - safe.minX, y: screen.midY - safe.minY)
                        // Raised only once the player has been built and laid out in the
                        // mini-player: building it takes long enough the first time to swallow
                        // the start of a rise already under way.
                        .onAppear { rise() }
                }
            }
            .onChange(of: isPresented, initial: true) { _, shown in
                if shown { open() } else { close() }
            }
    }

    private func layer(in screen: CGRect) -> some View {
        let size = screen.size
        let start = startFrame(in: screen)
        let pulled = min(max(drag, 0) / max(size.height, 1), 1)
        let flight = NowPlayingFlight(start: start,
                                      thumbnail: reduceMotion ? nil : thumbnail?.offsetBy(dx: -screen.minX, dy: -screen.minY),
                                      size: size, openness: openness)
        return ZStack {
            Color.black
                .opacity(0.25 * openness * (1 - pulled))
            player()
                .environment(\.closeNowPlaying) { isPresented = false }
                .environment(\.nowPlayingFlight, flight)
                .safeAreaPadding(insets)
                .frame(width: size.width, height: size.height)
                // What the cover measures its place in: the player before the card moves it.
                .coordinateSpace(.named(NowPlayingFlight.space))
                .modifier(RisingCard(openness: openness, drag: drag, start: start, size: size,
                                     fade: reduceMotion ? 1 : 0.12))
                .gesture(pullDown(height: size.height))
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { isPresented = false }
        }
        // The whole screen is the player's from the tap, so a touch above the rising card
        // doesn't reach the tabs behind it.
        .contentShape(.rect)
        .allowsHitTesting(isPresented)
    }

    /// Where the card rises from: the mini-player, or a bar's place above the tabs when there
    /// is none to see (opened from a widget, a link, or Siri). With Reduce Motion it is the
    /// whole screen, so the player only fades.
    private func startFrame(in screen: CGRect) -> CGRect {
        if reduceMotion { return CGRect(origin: .zero, size: screen.size) }
        if let source, source.width > 1, source.height > 1 {
            return source.offsetBy(dx: -screen.minX, dy: -screen.minY)
        }
        return CGRect(x: 16, y: screen.height - 140, width: screen.width - 32, height: 56)
    }

    private func pullDown(height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { value in
                guard openness == 1 || drag > 0 else { return }
                let down = value.translation.height
                // Only a pull that is mostly downward; sideways drags belong to the player.
                guard drag > 0 || (down > 0 && down > abs(value.translation.width)) else { return }
                drag = max(down, 0)
            }
            .onEnded { value in
                guard drag > 0 else { return }
                let predicted = value.predictedEndTranslation.height
                if drag > height * 0.18 || predicted > height * 0.45 {
                    isPresented = false
                } else {
                    withAnimation(Self.opening) { drag = 0 }
                }
            }
    }

    private func open() {
        guard openness < 1 || !isShown else { return }
        if isShown {
            // Still dropping away from the last time: turn it round.
            rise()
        } else {
            // Inserted in the mini-player; `rise` follows once it is there.
            openness = 0
            drag = 0
            isShown = true
        }
    }

    private func rise() {
        // On the next pass, so the rise has the mini-player's frame on screen to start from.
        DispatchQueue.main.async {
            guard isPresented else { return }
            withAnimation(reduceMotion ? .easeInOut(duration: 0.25) : Self.opening) { openness = 1 }
        }
    }

    private func close() {
        guard isShown else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : Self.closing) {
            openness = 0
            drag = 0
        } completion: {
            if !isPresented { isShown = false }
        }
    }
}

/// Draws the player, laid out for the whole screen, in the card it has risen to: moved so its
/// top is the card's top, and cut to the card's shape. Animatable, so the card's shape and the
/// short fade at the mini-player are worked out every frame rather than only at the ends, which
/// would spread the fade over the whole rise and show the player see-through over the tabs.
private struct RisingCard: AnimatableModifier {
    var openness: CGFloat
    var drag: CGFloat
    let start: CGRect
    let size: CGSize
    /// The part of the rise over which the player fades in over the mini-player.
    let fade: CGFloat

    /// The card's corners once it has left the mini-player's pill shape, seen again under a pull.
    private static let cornerRadius: CGFloat = 42

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(openness, drag) }
        set {
            openness = newValue.first
            drag = newValue.second
        }
    }

    func body(content: Content) -> some View {
        let open = min(max(openness, 0), 1)
        let pull = max(drag, 0)
        let card = NowPlayingFlight.card(from: start, in: size, openness: open)
        let shift = NowPlayingFlight.shift(from: start, in: size, openness: open)
        // The pill's ends open out to a card's corners early in the rise, and square off into
        // the screen's own corners as it arrives; a pull brings them back.
        let rising = start.height / 2 + (Self.cornerRadius - start.height / 2) * min(open / 0.3, 1)
        let settling = open > 0.85 ? (1 - open) / 0.15 : 1
        let radius = max(rising * settling, min(pull / 2, Self.cornerRadius))
        content
            .mask(alignment: .top) {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .frame(width: card.width, height: card.height)
            }
            .offset(x: shift.width, y: shift.height + pull)
            .opacity(min(open / max(fade, 0.01), 1))
    }
}

/// A frame with the safe area around it, measured together.
private nonisolated struct LayerBounds: Equatable, Sendable {
    var frame: CGRect
    var insets: EdgeInsets
}
#endif
