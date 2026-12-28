import KodaCore
import SwiftUI

/// A soft circle behind the symbol while it is held, as Music's transport buttons show, in Now
/// Playing and in the mini-player. Sizes and times are taken from a recording of Music.
struct TransportButtonStyle: ButtonStyle {
    var diameter: CGFloat = 60
    var pressed: (Bool) -> Void = { _ in }

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        configuration.label
            .scaleEffect(isPressed ? 0.8 : 1)
            .background {
                // There with the finger and slow to go, or a tap would hardly show it. It closes in
                // on the symbol while held, and is let go wider than it came.
                Circle()
                    .fill(.primary)
                    .frame(width: diameter, height: diameter)
                    .scaleEffect(isPressed ? 0.9 : 1.03)
                    .animation(isPressed ? .smooth(duration: 0.2) : .smooth(duration: 0.3), value: isPressed)
                    .opacity(isPressed ? 0.1 : 0)
                    .animation(isPressed ? .easeOut(duration: 0.05) : .easeOut(duration: 0.3), value: isPressed)
            }
            .contentShape(.rect)
            .animation(.smooth(duration: isPressed ? 0.2 : 0.35), value: isPressed)
            .onChange(of: isPressed) { _, isPressed in pressed(isPressed) }
    }
}

/// Play and pause, one in the other's place: the old one shrinks away in a tenth of a second, and
/// the new one springs up from the middle, a little too large at first.
struct PlayPauseSymbol: View {
    let isPlaying: Bool
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            symbol("pause.fill", isShown: isPlaying)
            symbol("play.fill", isShown: !isPlaying)
        }
    }

    private func symbol(_ name: String, isShown: Bool) -> some View {
        Image(systemName: name)
            .font(.scaledSystem(size: size))
            .scaleEffect(isShown || reduceMotion ? 1 : 0.1)
            .animation(isShown ? .spring(response: 0.53, dampingFraction: 0.62) : .linear(duration: 0.1), value: isShown)
            .opacity(isShown ? 1 : 0)
            .animation(isShown ? .easeOut(duration: 0.25) : .linear(duration: 0.1), value: isShown)
            .accessibilityHidden(!isShown)
    }
}

/// Next, or previous. Held, it runs through the song instead, until it is let go.
struct SkipButton: View {
    let isBack: Bool
    let size: CGFloat
    let width: CGFloat
    let height: CGFloat
    @Environment(Player.self) private var player
    @State private var taps = 0
    /// The wait for a tap to have become a hold.
    @State private var hold: Task<Void, Never>?
    @State private var wasHeld = false
    /// The steps the triangles have made while it is held.
    @State private var steps = 0

    var body: some View {
        Button {
            // Letting go of a hold is no tap.
            guard !wasHeld else { return }
            taps += 1
            if isBack { player.previous() } else { player.next() }
        } label: {
            SkipSymbol(isBack: isBack, size: size, taps: taps + steps)
                .frame(maxWidth: width, minHeight: height)
        }
        .buttonStyle(TransportButtonStyle(diameter: size > 30 ? 60 : size * 2, pressed: press))
        .disabled(player.current == nil)
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        .sensoryFeedback(.impact(weight: .light), trigger: wasHeld) { _, held in held }
        // Gone with the finger still down, it would run on.
        .onDisappear { press(false) }
        .accessibilityLabel(isBack ? "Previous" : "Next")
    }

    private func press(_ isPressed: Bool) {
        hold?.cancel()
        hold = Task {
            if isPressed {
                wasHeld = false
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                player.beginScan(forward: !isBack)
                wasHeld = player.isScanning
                // On and on, for as long as it runs through the song.
                while !Task.isCancelled, player.isScanning {
                    steps += 1
                    try? await Task.sleep(for: .milliseconds(500))
                }
            } else {
                if wasHeld { player.endScan() }
                // The button's own action comes with the same release.
                try? await Task.sleep(for: .milliseconds(100))
                if !Task.isCancelled { wasHeld = false }
            }
        }
    }
}

/// The two triangles of `forward.fill`, or the other way round of `backward.fill`. With each tap
/// they move on by one, as Music's do: the first takes the second's place, which shrinks away
/// ahead of it, and another grows where the first was.
struct SkipSymbol: View {
    var isBack = false
    let size: CGFloat
    let taps: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if os(iOS)
        // For its size and its place in the row.
        Image(systemName: "forward.fill")
            .font(.scaledSystem(size: size))
            .hidden()
            .overlay { SkipTriangles(size: size, taps: taps, isStill: reduceMotion) }
            .scaleEffect(x: isBack ? -1 : 1)
        #else
        Triangles(size: size, taps: taps, moved: CGFloat(taps))
            .scaleEffect(x: isBack ? -1 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.6), value: taps)
        #endif
    }

    #if !os(iOS)
    private struct Triangles: View, Animatable {
        let size: CGFloat
        /// Where it is going: the step into place springs a little past it.
        let taps: Int
        var moved: CGFloat

        var animatableData: CGFloat {
            get { moved }
            set { moved = newValue }
        }

        var body: some View {
            // Tapped again on the way, it does the rest of the steps one after another.
            let last = CGFloat(taps) - 1
            let gone = moved < last ? moved - moved.rounded(.down) : moved - last
            let left = max(1 - gone, 0)
            ZStack {
                triangle(at: -0.83 * (1 - gone)).scaleEffect(gone, anchor: Self.center(-0.83 * (1 - gone))).opacity(min(gone * 2.5, 1))
                triangle(at: gone)
                if left > 0 {
                    let place = 1 + 0.6 * gone
                    triangle(at: place).scaleEffect(pow(left, 2.5), anchor: Self.center(place)).opacity(pow(left, 3))
                }
            }
            // Each frame is worked out here. SwiftUI would animate from one to the next as well, and
            // the triangles hardly moved.
            .transaction { $0.animation = nil }
        }

        /// The symbol's second triangle, whose point nothing is joined to, `place` steps from the first's.
        private func triangle(at place: CGFloat) -> some View {
            Image(systemName: "forward.fill")
                .font(.scaledSystem(size: size))
                .clipShape(Second())
                .visualEffect { [place] content, geometry in
                    content.offset(x: (place - 1) * Self.step * geometry.size.width)
                }
        }

        /// Of the symbol's width: where its second triangle begins, and how far that is from the first.
        nonisolated private static let second: CGFloat = 0.538
        nonisolated private static let step: CGFloat = 0.46

        private static func center(_ place: CGFloat) -> UnitPoint { UnitPoint(x: 0.75 + (place - 1) * step, y: 0.5) }

        private struct Second: Shape {
            nonisolated func path(in rect: CGRect) -> Path {
                Path(CGRect(x: rect.minX + rect.width * Triangles.second, y: rect.minY - rect.height,
                            width: rect.width, height: rect.height * 3))
            }
        }
    }
    #endif
}

#if os(iOS)
/// The triangles, moved by Core Animation. SwiftUI worked out each frame on the main thread, which
/// is busy with the new song at every tap: in the mini-player, whose title and bar change as well,
/// a few quick taps lost so many frames that the triangles jumped about and never arrived.
private struct SkipTriangles: UIViewRepresentable {
    let size: CGFloat
    let taps: Int
    let isStill: Bool

    func makeUIView(context: Context) -> Steps { Steps() }

    func updateUIView(_ view: Steps, context: Context) {
        view.show(size: size)
        view.go(to: taps, isStill: isStill)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Steps, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    final class Steps: UIView {
        /// The one that grows, the one that steps across and the one that shrinks away.
        private let triangles = (0..<3).map { _ in UIImageView() }
        private var size: CGFloat = 0
        private var width: CGFloat = 0
        private var target: Int?
        /// The way to `target`, `rate` times a second from `start`.
        private var path: [(place: CGFloat, speed: CGFloat)] = []
        private var start: CFTimeInterval = 0

        private static let rate = 120.0
        /// Of the symbol's width: where its second triangle, whose point nothing is joined to,
        /// begins, and how far that is from the first.
        private static let second: CGFloat = 0.538
        private static let step: CGFloat = 0.46
        /// Where each is at rest, in steps from the first triangle's place.
        private static let homes: [CGFloat] = [0, 1, 1]

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            tintColor = .label
            for triangle in triangles {
                // It grows and shrinks about its middle, which is a little left of its picture's.
                triangle.layer.anchorPoint = CGPoint(x: 0.46, y: 0.5)
                addSubview(triangle)
            }
        }

        required init?(coder: NSCoder) { nil }

        func show(size: CGFloat) {
            guard size != self.size,
                  let symbol = UIImage(systemName: "forward.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: size)) else { return }
            self.size = size
            width = symbol.size.width
            let left = width * Self.second
            let picture = UIGraphicsImageRenderer(size: CGSize(width: width - left, height: symbol.size.height)).image { _ in
                symbol.draw(at: CGPoint(x: -left, y: 0))
            }.withRenderingMode(.alwaysTemplate)
            for triangle in triangles {
                triangle.image = picture
                triangle.bounds.size = picture.size
            }
            rest()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            for (triangle, home) in zip(triangles, Self.homes) {
                triangle.center = CGPoint(x: bounds.midX + ((Self.second - 0.5) + (home - 1) * Self.step) * width + triangle.bounds.width * 0.46,
                                          y: bounds.midY)
            }
        }

        func go(to taps: Int, isStill: Bool) {
            guard let target, target != taps, !isStill, window != nil else {
                if self.target != taps {
                    self.target = taps
                    rest()
                }
                return
            }
            var (place, speed) = now(from: target)
            // Tapped again while it springs past its place: from the place, or the triangle there
            // would be half gone at once.
            if place > CGFloat(target) { (place, speed) = (CGFloat(target), max(speed, 0)) }
            self.target = taps
            path = Self.spring(from: place, speed: speed, to: CGFloat(taps))
            start = CACurrentMediaTime()

            let frames = path.map { Self.frame($0.place, target: taps) }
            for (index, triangle) in triangles.enumerated() {
                let move = CAKeyframeAnimation(keyPath: "transform")
                move.values = frames.map { look -> CATransform3D in
                    let look = look[index]
                    let moved = CATransform3DMakeTranslation((look.place - Self.homes[index]) * Self.step * width, 0, 0)
                    return CATransform3DScale(moved, look.scale, look.scale, 1)
                }
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = frames.map { $0[index].opacity }
                let both = CAAnimationGroup()
                both.animations = [move, fade]
                both.duration = Double(path.count) / Self.rate
                for animation in [move, fade] {
                    // From the end of one step to the start of the next there is nothing between.
                    animation.calculationMode = .discrete
                    animation.duration = both.duration
                }
                // The one that has gone stays gone.
                both.isRemovedOnCompletion = false
                both.fillMode = .forwards
                both.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
                triangle.isHidden = false
                triangle.layer.add(both, forKey: "step")
            }
        }

        private func now(from target: Int) -> (place: CGFloat, speed: CGFloat) {
            let frame = Int((CACurrentMediaTime() - start) * Self.rate)
            return path.indices.contains(frame) ? path[frame] : (CGFloat(target), 0)
        }

        /// Two triangles side by side, as the symbol has them.
        private func rest() {
            path = []
            for (index, triangle) in triangles.enumerated() {
                triangle.layer.removeAnimation(forKey: "step")
                triangle.isHidden = index == 2
            }
            setNeedsLayout()
        }

        private struct Look {
            /// In steps from the first triangle's place.
            var place: CGFloat
            var scale: CGFloat = 1
            var opacity: Float = 1
        }

        private static func frame(_ moved: CGFloat, target: Int) -> [Look] {
            // Tapped again on the way, it does the rest of the steps one after another.
            let last = CGFloat(target) - 1
            let gone = moved < last ? moved - moved.rounded(.down) : moved - last
            let left = max(1 - gone, 0)
            return [Look(place: -0.83 * (1 - gone), scale: max(gone, 0.001), opacity: Float(min(max(gone, 0) * 2.5, 1))),
                    Look(place: gone),
                    Look(place: 1 + 0.6 * gone, scale: max(pow(left, 2.5), 0.001), opacity: Float(pow(left, 3)))]
        }

        /// SwiftUI's `.spring(response: 0.48, dampingFraction: 0.6)`.
        private static func spring(from place: CGFloat, speed: CGFloat, to target: CGFloat) -> [(place: CGFloat, speed: CGFloat)] {
            let pull = 2 * CGFloat.pi / 0.48, drag = 2 * 0.6 * pull
            let fine: CGFloat = 1 / (rate * 8)
            var (place, speed) = (place, speed)
            var path = [(place: place, speed: speed)]
            for _ in 0..<Int(rate * 1.1) {
                for _ in 0..<8 {
                    speed += (pull * pull * (target - place) - drag * speed) * fine
                    place += speed * fine
                }
                path.append((place, speed))
            }
            return path
        }
    }
}
#endif
