import SwiftUI

/// Now Playing's rise out of the mini-player, as Music's player rises: a card that grows from
/// the mini-player's bar to the whole screen while the cover flies up from the bar's thumbnail.
/// `NowPlayingLayer` moves the card; the cover inside the player moves itself with `CoverFlight`,
/// so both read the one geometry here and stay in step.
nonisolated struct NowPlayingFlight: Equatable, Sendable {
    /// The layer's coordinate space: the whole screen.
    static let space = "nowPlayingLayer"

    /// The mini-player's frame, where the card starts and ends.
    var start: CGRect
    /// The mini-player's thumbnail, where the cover starts and ends. Nil when there is no bar to
    /// fly from, or with Reduce Motion; the cover then stays in its place in the player.
    var thumbnail: CGRect?
    /// The screen's size.
    var size: CGSize
    /// 0 in the mini-player, 1 filling the screen.
    var openness: CGFloat

    /// The card `openness` of the way from the mini-player to the whole screen.
    static func card(from start: CGRect, in size: CGSize, openness: CGFloat) -> CGRect {
        let open = min(max(openness, 0), 1)
        return CGRect(x: start.minX * (1 - open),
                      y: start.minY * (1 - open),
                      width: start.width + (size.width - start.width) * open,
                      height: start.height + (size.height - start.height) * open)
    }

    /// How far the player, laid out for the whole screen, is moved to sit in that card: its top
    /// on the card's top, centred across it.
    static func shift(from start: CGRect, in size: CGSize, openness: CGFloat) -> CGSize {
        let card = card(from: start, in: size, openness: openness)
        return CGSize(width: card.midX - size.width / 2, height: card.minY)
    }
}

extension EnvironmentValues {
    /// Set by `NowPlayingLayer` while Now Playing rises out of the mini-player or returns to it.
    @Entry var nowPlayingFlight: NowPlayingFlight? = nil
}

/// Flies the player's cover between the mini-player's thumbnail and its own place. Animatable,
/// so the cover is placed afresh every frame against the card's position in that same frame.
struct CoverFlight: AnimatableModifier {
    var flight: NowPlayingFlight?
    /// The cover's place in the open player, in the layer's space.
    var rest: CGRect
    /// How much smaller than its place the cover is drawn (it shrinks while paused).
    var restScale: CGFloat
    private var openness: CGFloat

    init(flight: NowPlayingFlight?, rest: CGRect, restScale: CGFloat) {
        self.flight = flight
        self.rest = rest
        self.restScale = restScale
        openness = flight?.openness ?? 1
    }

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func body(content: Content) -> some View {
        let move = move
        content
            .scaleEffect(move.scale)
            .offset(move.offset)
    }

    private var move: (scale: CGFloat, offset: CGSize) {
        let open = min(max(openness, 0), 1)
        guard let flight, let thumbnail = flight.thumbnail, open < 1,
              rest.width > 1, thumbnail.width > 1, restScale > 0 else { return (1, .zero) }
        let shift = NowPlayingFlight.shift(from: flight.start, in: flight.size, openness: open)
        let shown = rest.width * restScale
        let side = thumbnail.width + (shown - thumbnail.width) * open
        let x = thumbnail.midX + (rest.midX - thumbnail.midX) * open
        let y = thumbnail.midY + (rest.midY - thumbnail.midY) * open
        // The player around the cover has itself moved by `shift`; take that back out.
        return (side / shown, CGSize(width: x - rest.midX - shift.width, height: y - rest.midY - shift.height))
    }
}
