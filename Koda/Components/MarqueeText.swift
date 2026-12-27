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
    @State private var offset: CGFloat = 0
    @State private var isScrolling = false
    /// Every return to the start is a line of its own. One that was still on its way kept what was
    /// left of its motion on top of the new place, and stood far out to the right (#77).
    @State private var pass = 0

    private static let fade: CGFloat = 14

    private var overflows: Bool { !reduceMotion && textWidth > boxWidth + 1 }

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
                    HStack(spacing: Marquee.gap) {
                        Text(text)
                        Text(text)
                    }
                    .font(font)
                    .fixedSize()
                    .offset(x: offset)
                    .id(pass)
                    .frame(width: boxWidth, alignment: .leading)
                    .clipped()
                    .mask { edgeFade }
                    .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .task(id: ScrollKey(text: text, overflows: overflows, distance: textWidth + Marquee.gap, isStill: isStill)) {
                await scroll()
            }
    }

    /// The text fades out at the far edge, and at the near edge only while it moves, so at
    /// rest its first letter sits sharp at the start of the line.
    private var edgeFade: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: Self.fade)
                .opacity(isScrolling ? 1 : 0)
                .background(Color.black.opacity(isScrolling ? 0 : 1))
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: Self.fade)
        }
    }

    private func scroll() async {
        if isStill {
            // Until it has faded out.
            try? await Task.sleep(for: .seconds(0.3))
            guard !Task.isCancelled else { return }
        }
        var still = Transaction()
        still.disablesAnimations = true
        // At its start already, it is left alone: a new line made while the player's titles are on
        // their way stood where they were going, ahead of the heart beside it.
        if offset != 0 || isScrolling {
            withTransaction(still) {
                offset = 0
                pass += 1
                isScrolling = false
            }
        }
        guard overflows, !isStill else { return }
        let distance = textWidth + Marquee.gap
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Marquee.rest))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { isScrolling = true }
            withAnimation(Animation(Marquee.Glide(distance: distance))) { offset = -distance }
            try? await Task.sleep(for: .seconds(Marquee.duration(distance)))
            guard !Task.isCancelled else { return }
            // The second copy now sits where the first began, so jumping back is invisible.
            withTransaction(still) {
                offset = 0
                pass += 1
            }
            withAnimation(.easeInOut(duration: 0.2)) { isScrolling = false }
        }
    }
}

private struct ScrollKey: Equatable {
    var text: String
    var overflows: Bool
    var distance: CGFloat
    var isStill: Bool
}
