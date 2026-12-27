import SwiftUI

#if os(iOS)
import UIKit

/// Says when the lines of one title in the mini-player scroll.
@MainActor
final class TitlePace {
    enum Part { case title, artist }

    /// How far each line has scrolled.
    struct Shifts {
        var title: CGFloat = 0
        var artist: CGFloat = 0
    }

    fileprivate var lines: [Part: TickerLine] = [:]

    var runs = false {
        didSet { if runs != oldValue { lines.values.forEach { $0.update() } } }
    }
    fileprivate private(set) var isFrozen = false

    func freeze() -> Shifts {
        isFrozen = true
        lines.values.forEach { $0.freeze() }
        return Shifts(title: lines[.title]?.shift ?? 0, artist: lines[.artist]?.shift ?? 0)
    }

    func resume() {
        guard isFrozen else { return }
        isFrozen = false
        lines.values.forEach { $0.update() }
    }

    func rewind() { lines.values.forEach { $0.stop() } }
}

/// A line of the mini-player that is too long for its space: it rests, scrolls away to the left with
/// a copy of itself behind it, slows down as that arrives, and rests again, as in Music.
///
/// Core Animation moves it rather than SwiftUI, which would have drawn the bar anew for every frame
/// for as long as the song plays, and would have stopped with every hitch of the page above.
struct Ticker<Line: View>: UIViewRepresentable {
    let line: Line
    let part: TitlePace.Part
    let pace: TitlePace
    let overflows: Bool

    nonisolated static func distance(_ width: CGFloat) -> CGFloat { (width + Marquee.gap).rounded() }

    func makeUIView(context: Context) -> TickerLine {
        let view = TickerLine()
        view.pace = pace
        pace.lines[part] = view
        return view
    }

    func updateUIView(_ view: TickerLine, context: Context) {
        let environment = context.environment
        view.content = { second in
            AnyView(ZStack(alignment: .leading) {
                line
                if let second { line.offset(x: second) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .environment(\.self, environment))
        }
        view.isAllowed = !environment.accessibilityReduceMotion
        view.overflows = overflows
        view.draw()
        view.update()
    }

    static func dismantleUIView(_ view: TickerLine, coordinator: ()) { view.stop() }
}

final class TickerLine: UIView {
    fileprivate weak var pace: TitlePace?
    fileprivate var content: (_ second: CGFloat?) -> AnyView = { _ in AnyView(EmptyView()) }
    fileprivate var overflows = false
    fileprivate var isAllowed = true
    private var host: (UIView & UIContentView)?
    private var isScrolling = false
    /// The pass it is on is its last.
    private var isFinishing = false
    private var passes = 0
    private var width: CGFloat = 0
    private static let key = "ticker"

    private var distance: CGFloat { Ticker<EmptyView>.distance(width) }

    /// Where the line is now, 0 at its start and below that on its way.
    fileprivate var shift: CGFloat {
        guard let host else { return 0 }
        return (isScrolling ? host.layer.presentation() : nil)?.affineTransform().tx ?? host.transform.tx
    }

    fileprivate func draw() {
        let configuration = UIHostingConfiguration { content(width > 0 && isScrolling ? distance : nil) }.margins(.all, 0)
        if let host {
            host.configuration = configuration
        } else {
            let view = configuration.makeContentView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            addSubview(view)
            host = view
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let host, bounds.width != width || host.bounds.height != bounds.height else { return }
        stop()
        width = bounds.width
        UIView.performWithoutAnimation {
            host.bounds = CGRect(x: 0, y: 0, width: width * 2 + Marquee.gap + 1, height: bounds.height)
            host.center = CGPoint(x: host.bounds.midX, y: bounds.midY)
            host.layoutIfNeeded()
        }
        update()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Out of the window its animations are gone.
        stop()
        if window != nil { update() }
    }

    fileprivate func update() {
        guard width > 0, window != nil, let pace, !pace.isFrozen else { return }
        guard pace.runs, isAllowed else { return stop() }
        if overflows, !isScrolling {
            scroll(repeats: true)
        } else if !overflows, isScrolling {
            // The pill grew. A line on its way goes on to the end, now that all of it can be seen.
            if shift == 0 { stop() } else if !isFinishing { scroll(repeats: false) }
        } else if !overflows {
            stop()
        }
    }

    fileprivate func stop() {
        host?.layer.removeAllAnimations()
        host?.transform = .identity
        passes += 1
        guard isScrolling else { return }
        isScrolling = false
        draw()
    }

    fileprivate func freeze() {
        let shift = shift
        host?.layer.removeAllAnimations()
        host?.transform = CGAffineTransform(translationX: shift, y: 0)
        isScrolling = false
        passes += 1
    }

    /// From where it is to its end, and from then on, if it `repeats`, from its start with a rest
    /// before each pass.
    private func scroll(repeats: Bool) {
        guard let host else { return }
        let from = -shift, wasMoving = isScrolling
        host.layer.removeAllAnimations()
        host.transform = .identity
        isScrolling = true
        isFinishing = !repeats
        passes += 1
        let id = passes
        draw()
        let now = host.layer.convertTime(CACurrentMediaTime(), from: nil)
        var rest = 0.0
        if from > 0 {
            let remainder = pass(from: from, rest: 0, isMoving: wasMoving)
            remainder.beginTime = now
            rest = remainder.duration
            host.layer.add(remainder, forKey: Self.key + ".rest")
        }
        guard repeats else {
            DispatchQueue.main.asyncAfter(deadline: .now() + rest) { [weak self] in
                guard let self, self.passes == id else { return }
                self.stop()
                self.update()
            }
            return
        }
        let loop = pass(from: 0, rest: Marquee.rest, isMoving: false)
        loop.beginTime = now + rest
        loop.repeatCount = .infinity
        // Kept while the app is in the background.
        loop.isRemovedOnCompletion = false
        host.layer.add(loop, forKey: Self.key)
    }

    /// The second copy ends where the first began, so nothing is seen of the way back.
    private func pass(from: CGFloat, rest: Double, isMoving: Bool) -> CAKeyframeAnimation {
        let speed = Marquee.speed, end = distance
        let braking = speed * Marquee.stop / 2
        // Places, the seconds it takes to reach each from the last, and how.
        var steps: [(place: CGFloat, time: Double, curve: CAMediaTimingFunction)] = []
        var place = from
        if rest > 0 { steps.append((place, rest, CAMediaTimingFunction(name: .linear))) }
        if end - place > braking + speed * Marquee.start / 2 {
            if !isMoving {
                place += speed * Marquee.start / 2
                steps.append((place, Marquee.start, CAMediaTimingFunction(controlPoints: 1 / 3, 0, 2 / 3, 1 / 3)))
            }
            steps.append((end - braking, Double((end - braking - place) / speed), CAMediaTimingFunction(name: .linear)))
            place = end - braking
        }
        // From its full speed, or from what it has left of that this near to the end.
        let left = end - place
        let pace = speed * min(1, (left / braking).squareRoot())
        steps.append((end, Double(2 * left / max(pace, 1)), CAMediaTimingFunction(controlPoints: 1 / 3, 2 / 3, 2 / 3, 1)))

        let whole = steps.reduce(0) { $0 + $1.time }
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [-from] + steps.map { -$0.place }
        var time = 0.0
        animation.keyTimes = [0] + steps.map { step in
            time += step.time
            return NSNumber(value: min(time / whole, 1))
        }
        animation.timingFunctions = steps.map(\.curve)
        animation.duration = whole
        return animation
    }
}
#endif
