import SwiftUI

/// How a line too long for its space goes round, in Now Playing and in the mini-player: it rests at
/// its start, sets off, and slows down softly as its next copy arrives where it began.
nonisolated enum Marquee {
    /// Space between the end of the text and its next copy.
    static let gap: CGFloat = 36
    /// Points per second; slow enough to read while it moves.
    static let speed: CGFloat = 36
    static let rest: Double = 2
    /// Seconds it takes to get to its speed, and to come to a stop from it.
    static let start: Double = 0.5
    static let stop: Double = 1.6

    static func duration(_ distance: CGFloat) -> Double { Double(distance / speed) + (start + stop) / 2 }

    /// One pass over `distance`, a line's width and the gap, always longer than the start and the stop.
    struct Glide: CustomAnimation {
        let distance: CGFloat

        func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
            let whole = Marquee.duration(distance), speed = Double(Marquee.speed)
            guard time < whole else { return nil }
            let left = whole - time
            let gone = if time < Marquee.start {
                speed * time * time / (2 * Marquee.start)
            } else if left < Marquee.stop {
                Double(distance) - speed * left * left / (2 * Marquee.stop)
            } else {
                speed * (time - Marquee.start / 2)
            }
            return value.scaled(by: gone / Double(distance))
        }
    }
}

/// One line of text that, when too long for its space, scrolls sideways to show the rest and
/// comes back round to its start, resting there between passes, as Music's player does with
/// long titles. With Reduce Motion on it is truncated instead.
struct MarqueeText: View {
    let text: String
    var font: Font
    /// On its way out of sight. It scrolls on until it is, and is at its start when it comes back.
    var isStill = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    /// How far the line has gone in all, pass after pass. It is never set back at the end of one:
    /// the copy that has arrived is the line from there on.
    @State private var travel: CGFloat = 0
    /// A line sent back to its start is a new one. One that was still on its way kept what was
    /// left of its motion on top of the new place, and stood far out to the right (#77).
    @State private var line = 0
    @Environment(\.displayScale) private var scale

    private var overflows: Bool { !reduceMotion && textWidth > boxWidth + 1 }

    /// From the line to its next copy, in whole pixels: the copy is drawn just as the line was.
    private var distance: CGFloat { ((textWidth + Marquee.gap) * scale).rounded(.up) / scale }

    var body: some View {
        // The truncated line sets the height and takes the width offered; it is what shows
        // when the text fits.
        Text(text)
            .font(font)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(overflows ? 0 : 1)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .background {
                Text(text)
                    .font(font)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
            .overlay(alignment: .leading) {
                if overflows {
                    ZStack(alignment: .leading) {
                        Text(text)
                        Text(text).offset(x: distance)
                    }
                    .font(font)
                    .fixedSize()
                    .modifier(Travel(travel: travel, distance: distance, width: boxWidth))
                    .id(line)
                    .accessibilityHidden(true)
                    // Clipped to its space, the line can still be touched where it has gone: over
                    // the queue's small cover, which then took no taps.
                    .allowsHitTesting(false)
                }
            }
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .task(id: ScrollKey(text: text, overflows: overflows, distance: distance, isStill: isStill)) {
                await scroll()
            }
    }

    /// The line `travel` on its way, fading out at the ends of its space. At the near end only as far
    /// as it has left its start, or its next copy has yet to come: a fade that went away once the
    /// line had stopped lit up the first letters after the rest.
    private struct Travel: ViewModifier, Animatable {
        var travel: CGFloat
        let distance: CGFloat
        let width: CGFloat

        private static var fade: CGFloat { 14 }

        var animatableData: CGFloat {
            get { travel }
            set { travel = newValue }
        }

        func body(content: Content) -> some View {
            let gone = travel.truncatingRemainder(dividingBy: distance)
            let faded = min(1, gone / Self.fade, (distance - gone) / Self.fade)
            content
                .offset(x: -gone)
                .frame(width: width, alignment: .leading)
                .clipped()
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.black.opacity(1 - faded), .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: Self.fade)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: Self.fade)
                    }
                }
        }
    }

    private func scroll() async {
        if isStill {
            // Until it has faded out.
            try? await Task.sleep(for: .seconds(0.3))
            guard !Task.isCancelled else { return }
        }
        // At its start already, it is left alone: a new line made while the player's titles are on
        // their way stood where they were going, ahead of the heart beside it.
        if travel != 0 {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                travel = 0
                line += 1
            }
        }
        guard overflows, !isStill else { return }
        let distance = distance
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Marquee.rest))
            guard !Task.isCancelled else { return }
            withAnimation(Animation(Marquee.Glide(distance: distance))) { travel += distance }
            try? await Task.sleep(for: .seconds(Marquee.duration(distance)))
        }
    }
}

private struct ScrollKey: Equatable {
    var text: String
    var overflows: Bool
    var distance: CGFloat
    var isStill: Bool
}
