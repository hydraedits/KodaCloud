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
        /// How long the pass has been going on already.
        var elapsed: Double = 0

        func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
            let time = time + elapsed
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

/// The pass a line is on, shared by two titles that are one to the eye: whichever takes over from the
/// other goes on from where that one was.
@MainActor
final class MarqueePass {
    fileprivate var text = ""
    fileprivate var distance: CGFloat = 0
    fileprivate var began: Date?

    /// Neither is in sight any more. The next pass begins at the start.
    func end() { began = nil }
}

/// One line of text that, when too long for its space, scrolls sideways to show the rest and
/// comes back round to its start, resting there between passes, as Music's player does with
/// long titles. With Reduce Motion on it is truncated instead. An explicit song's badge stays
/// put after the text while it scrolls.
struct MarqueeText: View {
    let text: String
    var font: Font
    var isExplicit = false
    /// On its way out of sight. It scrolls on until it is, and is at its start when it comes back.
    var isStill = false
    var pass: MarqueePass?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var fullWidth: CGFloat = 0
    @State private var badgeWidth: CGFloat = 0
    /// How far the line has gone in all, pass after pass. It is never set back at the end of one:
    /// the copy that has arrived is the line from there on.
    @State private var travel: CGFloat = 0
    /// A line sent back to its start is a new one. One that was still on its way kept what was
    /// left of its motion on top of the new place, and stood far out to the right (#77).
    @State private var line = 0
    /// When the pass this line is on began.
    @State private var joined: Date?
    @Environment(\.displayScale) private var scale

    private static let badgeGap: CGFloat = 5

    /// What the text may take. Worked out from the whole line, not read off the text, whose own
    /// width depends on the answer.
    private var boxWidth: CGFloat { max(0, fullWidth - (isExplicit ? badgeWidth + Self.badgeGap : 0)) }

    private var overflows: Bool { !reduceMotion && textWidth > boxWidth + 1 }

    /// From the line to its next copy, in whole pixels: the copy is drawn just as the line was.
    private var distance: CGFloat { ((textWidth + Marquee.gap) * scale).rounded(.up) / scale }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.badgeGap) {
            words
            if isExplicit {
                ExplicitBadge()
                    .font(font)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { badgeWidth = $0 }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fullWidth = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isExplicit ? "\(text), Explicit" : text)
        // At once: from the task it stood at its start for a moment before it went on.
        .onChange(of: isStill) { _, still in if !still { _ = join() } }
        .task(id: ScrollKey(text: text, overflows: overflows, distance: distance, isStill: isStill)) {
            await scroll()
        }
    }

    private var words: some View {
        // The truncated line sets the height and takes the width offered; it is what shows
        // when the text fits.
        Text(text)
            .font(font)
            .lineLimit(1)
            // Only as wide as its words when they fit, so the badge comes right after them.
            .frame(maxWidth: isExplicit && !overflows ? nil : .infinity, alignment: .leading)
            .opacity(overflows ? 0 : 1)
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
            joined = nil
        }
        let left = join()
        // At its start already, it is left alone: a new line made while the player's titles are on
        // their way stood where they were going, ahead of the heart beside it.
        if left == nil, travel != 0 {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                travel = 0
                line += 1
            }
        }
        guard overflows, !isStill else { return }
        let distance = distance
        if let left { try? await Task.sleep(for: .seconds(left)) }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Marquee.rest))
            guard !Task.isCancelled else { return }
            let now = Date()
            joined = now
            if let pass { (pass.text, pass.distance, pass.began) = (text, distance, now) }
            withAnimation(Animation(Marquee.Glide(distance: distance))) { travel += distance }
            try? await Task.sleep(for: .seconds(Marquee.duration(distance)))
        }
    }
}

extension MarqueeText {
    /// Goes on with the pass its other half is on, if it is on one. How much of it is left, in seconds.
    private func join() -> Double? {
        guard let pass, overflows, !isStill, pass.text == text, abs(pass.distance - distance) < 1, let began = pass.began else { return nil }
        let elapsed = Date().timeIntervalSince(began), left = Marquee.duration(distance) - elapsed
        guard elapsed >= 0, left > 0 else { return nil }
        guard joined != began else { return left }
        joined = began
        withAnimation(Animation(Marquee.Glide(distance: distance, elapsed: elapsed))) { travel += distance }
        return left
    }
}

private struct ScrollKey: Equatable {
    var text: String
    var overflows: Bool
    var distance: CGFloat
    var isStill: Bool
}
