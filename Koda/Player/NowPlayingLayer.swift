#if os(iOS)
import SwiftUI

/// Now Playing on the phone: a layer over the tabs that grows out of the mini-player and folds
/// back into it, as Music's player does. A cover presented with the system zoom shrank the tabs
/// behind it instead, which showed black round them and moved Home's layout (#77); here the tabs
/// stay exactly where they are. Swiping down anywhere the player itself doesn't use the drag
/// carries it back down, and letting go early springs it back up.
struct NowPlayingLayer<Player: View>: ViewModifier {
    @Binding var isPresented: Bool
    /// The mini-player's frame in the window, where the player grows from and returns to.
    let source: CGRect?
    @ViewBuilder var player: () -> Player

    /// 0 folded into the mini-player, 1 filling the screen.
    @State private var openness: CGFloat = 0
    /// In the hierarchy: from the tap until the player has folded away again.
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

    private static var opening: Animation { .spring(duration: 0.5, bounce: 0.12) }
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
                }
            }
            .onChange(of: isPresented, initial: true) { _, shown in
                if shown { open() } else { close() }
            }
    }

    private func layer(in screen: CGRect) -> some View {
        let size = screen.size
        let start = startFrame(in: screen)
        let card = CGRect(x: start.minX * (1 - openness),
                          y: start.minY * (1 - openness),
                          width: start.width + (size.width - start.width) * openness,
                          height: start.height + (size.height - start.height) * openness)
        // The player keeps its full-screen layout, drawn smaller: scaled to cover the card,
        // centred on it, and cut to its shape.
        let scale = max(card.width / max(size.width, 1), card.height / max(size.height, 1), 0.01)
        let pulled = min(max(drag, 0) / max(size.height, 1), 1)
        let radius = start.height / 2 * (1 - openness) + min(max(drag, 0) / 3, 44)
        return ZStack {
            Color.black
                .opacity(0.3 * openness * (1 - pulled))
            player()
                .environment(\.closeNowPlaying) { isPresented = false }
                .safeAreaPadding(insets)
                .frame(width: size.width, height: size.height)
                .mask {
                    RoundedRectangle(cornerRadius: radius / scale, style: .continuous)
                        .frame(width: card.width / scale, height: card.height / scale)
                }
                .scaleEffect(scale)
                .offset(x: card.midX - size.width / 2, y: card.midY - size.height / 2)
                // It comes in over the first part of the growth, so the bar it leaves is
                // still the mini-player's own.
                .opacity(min(openness / 0.3, 1))
                .scaleEffect(1 - 0.18 * pulled, anchor: .top)
                .offset(y: max(drag, 0) * 0.85)
                .gesture(pullDown(height: size.height))
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { isPresented = false }
        }
        .allowsHitTesting(isPresented)
    }

    /// Where the player grows from: the mini-player, or a bar's place above the tabs when there
    /// is none to see (opened from a widget, a link, or Siri).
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
        if !isShown {
            openness = 0
            drag = 0
            isShown = true
        }
        // Inserted folded, then grown on the next pass, so the growth has a start to run from.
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

/// A frame with the safe area around it, measured together.
private nonisolated struct LayerBounds: Equatable, Sendable {
    var frame: CGRect
    var insets: EdgeInsets
}
#endif
