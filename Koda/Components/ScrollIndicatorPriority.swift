import KodaCore
import SwiftUI
#if os(iOS)
import UIKit

private struct ScrollEdgeScrubber: UIViewRepresentable {
    let revision: Int
    func makeUIView(context: Context) -> EdgeScrollHandle { EdgeScrollHandle() }
    func updateUIView(_ uiView: EdgeScrollHandle, context: Context) {
        uiView.refreshBinding()
        uiView.refreshAfterNavigation(revision: revision)
    }
    static func dismantleUIView(_ uiView: EdgeScrollHandle, coordinator: ()) { uiView.detach() }
}

/// A fading scroll thumb; holding the trailing edge engages fast scrolling.
private final class EdgeScrollHandle: UIView, UIGestureRecognizerDelegate {
    private let thumb = UIView()
    private weak var scrollView: UIScrollView?
    private var findingScrollCandidate = false
    private var observations: [NSKeyValueObservation] = []
    private var originalIndicatorVisibility = true
    private var isPressed = false
    private var hideTask: DispatchWorkItem?
    private let feedback = UIImpactFeedbackGenerator(style: .medium)
    private var navigationRevision: Int?
    private var startY: CGFloat = 0
    private var startOffset: CGFloat = 0
    private var pointsPerPoint: CGFloat = 1
    private var panGesture: UIPanGestureRecognizer!
    private var panIsScrubbing = false
    private var fingerVelocity: CGFloat = 0
    private var momentum: ScrollMomentum?
    private var displayLink: CADisplayLink?
    private var previousFrame: CFTimeInterval = 0
    private var stopTouch: UILongPressGestureRecognizer?
    // While held, the page eases after the finger rather than tracking it rigidly, which gives
    // the scrollbar some weight and a real speed to carry into the glide when let go.
    private var followLink: CADisplayLink?
    private var followFrame: CFTimeInterval = 0
    private var scrubTarget: CGFloat = 0
    private var contentVelocity: CGFloat = 0
    private static let scrubLag: CFTimeInterval = 0.06
    // A list only learns its full height as its rows are measured, and the tab bar shrinking or
    // growing back changes the track, both with the thumb in sight. It eases to its new length and
    // track together: with only the length eased, the thumb jumped up as the bar grew back and
    // then crept down again.
    private var shownLength: CGFloat?
    private var shownBottom: CGFloat = 0
    private var bottomTarget: CGFloat = 0
    private var shownInset: CGFloat = 0
    private var insetTarget: CGFloat = 0
    private var lengthTarget: CGFloat = 0
    private var lengthLink: CADisplayLink?
    private var lengthFrame: CFTimeInterval = 0

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isAccessibilityElement = false
        thumb.backgroundColor = UIColor.label.withAlphaComponent(0.65)
        thumb.layer.cornerRadius = 1.5
        thumb.isUserInteractionEnabled = false
        thumb.isHidden = true
        thumb.alpha = 0
        addSubview(thumb)
        let drag = UILongPressGestureRecognizer(target: self, action: #selector(scrub(_:)))
        drag.minimumPressDuration = 0.3
        drag.allowableMovement = 10
        drag.cancelsTouchesInView = true
        drag.delegate = self
        addGestureRecognizer(drag)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panNormally(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        panGesture = pan
        addGestureRecognizer(pan)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { detach() }
        else { DispatchQueue.main.async { [weak self] in self?.refreshBinding() } }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        refreshBinding()
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !findingScrollCandidate, bounds.contains(point), let scroll = candidate(at: point) else { return false }
        guard thumb.alpha > 0.05, !thumb.isHidden else { return false }
        return scroll.contentSize.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom > scroll.bounds.height + 1
    }

    func detach() {
        stopMomentum()
        stopFollowing()
        stopEasingLength()
        if let scroll = scrollView {
            let (lower, upper) = limits(of: scroll)
            let y = min(upper, max(lower, scroll.contentOffset.y))
            if y != scroll.contentOffset.y { scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false) }
        }
        if let stopTouch { stopTouch.view?.removeGestureRecognizer(stopTouch) }
        stopTouch = nil
        hideTask?.cancel()
        hideTask = nil
        observations.forEach { $0.invalidate() }
        observations = []
        scrollView?.showsVerticalScrollIndicator = originalIndicatorVisibility
        scrollView = nil
        isPressed = false
        thumb.alpha = 0
        thumb.isHidden = true
    }

    func refreshAfterNavigation(revision: Int) {
        guard navigationRevision != revision else { return }
        navigationRevision = revision
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.refreshBinding() }
    }

    func refreshBinding() {
        guard let window, bounds.height > 0 else { detach(); return }
        var ancestor: UIView? = self
        while let view = ancestor {
            if view.isHidden || view.alpha < 0.01 { detach(); return }
            ancestor = view.superview
        }
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        guard window.bounds.contains(convert(point, to: window)), let target = candidate(at: point) else { detach(); return }
        if target !== scrollView {
            detach()
            scrollView = target
            shownLength = nil
            originalIndicatorVisibility = target.showsVerticalScrollIndicator
            observations = Self.observers(for: target, handle: self)
            // A touch interrupts the glide before it can select a song underneath. It may
            // still become a normal scroll drag, just as touching a decelerating list does.
            let stop = UILongPressGestureRecognizer(target: self, action: #selector(interruptMomentum(_:)))
            stop.minimumPressDuration = 0
            stop.delaysTouchesBegan = true
            stop.cancelsTouchesInView = true
            stop.delegate = self
            target.addGestureRecognizer(stop)
            stopTouch = stop
        }
        target.showsVerticalScrollIndicator = false
        shrinkTabBar(with: target)
        updateThumb()
    }

    /// Has the tab bar shrink as this list scrolls, where iOS watches another one.
    ///
    /// Search keeps two lists, one over the other. iOS took the one in front, which is empty and
    /// still until something is searched, so the bar never shrank there as on the other tabs.
    private func shrinkTabBar(with scroll: UIScrollView) {
        var responder: UIResponder? = scroll
        while let current = responder {
            if let page = current as? UIViewController, page.parent is UINavigationController {
                if let watched = page.contentScrollView(for: .bottom), watched !== scroll, !watched.isScrollEnabled {
                    page.setContentScrollView(scroll, for: .bottom)
                }
                return
            }
            responder = current.next
        }
    }

    private static func observers(for scroll: UIScrollView, handle: EdgeScrollHandle) -> [NSKeyValueObservation] {
        [observe(scroll, keyPath: \.contentOffset, handle: handle, scrolling: true),
         observe(scroll, keyPath: \.contentSize, handle: handle),
         observe(scroll, keyPath: \.bounds, handle: handle),
         // A page that swaps which list it shows (Search over its categories) turns scrolling off
         // on the one it hides: follow the thumb over to the list now in front.
         observeScrollEnabled(scroll, keyPath: \.isScrollEnabled, handle: handle)]
    }

    nonisolated private static func observeScrollEnabled(_ scroll: UIScrollView, keyPath: KeyPath<UIScrollView, Bool>, handle: EdgeScrollHandle) -> NSKeyValueObservation {
        scroll.observe(keyPath, options: .new) { [weak handle] _, _ in
            Task { @MainActor in
                handle?.refreshBinding()
                // Again once the list coming in has faded up enough to be found.
                try? await Task.sleep(for: .milliseconds(350))
                handle?.refreshBinding()
            }
        }
    }

    // Form UIKit key paths on its actor; callbacks themselves must not inherit that isolation.
    nonisolated private static func observe<Value>(_ scroll: UIScrollView, keyPath: KeyPath<UIScrollView, Value>, handle: EdgeScrollHandle, scrolling: Bool = false) -> NSKeyValueObservation {
        scroll.observe(keyPath, options: .new) { [weak handle] _, _ in
            Task { @MainActor in
                handle?.updateThumb()
                if scrolling, handle?.userIsScrolling == true { handle?.showThumb() }
            }
        }
    }

    private func updateThumb() {
        guard let scroll = scrollView, window != nil else { thumb.isHidden = true; return }
        let insets = scroll.adjustedContentInset
        guard scroll.contentSize.height + insets.top + insets.bottom > scroll.bounds.height + 1 else { thumb.isHidden = true; return }
        let viewport = scroll.convert(scroll.bounds, to: self).intersection(bounds)
        let indicatorInsets = scroll.verticalScrollIndicatorInsets
        let trackTop = max(bounds.minY + 4, viewport.minY + indicatorInsets.top + 4)
        bottomTarget = min(bounds.maxY - 4, viewport.maxY - indicatorInsets.bottom - 4)
        insetTarget = insets.bottom
        let jumps = thumb.alpha < 0.01 || shownLength == nil || UIAccessibility.isReduceMotionEnabled
        if jumps {
            shownBottom = bottomTarget
            shownInset = insetTarget
        }
        let track = max(1, shownBottom - trackTop)
        let visible = max(1, scroll.bounds.height - insets.top - shownInset)
        let range = max(1, scroll.contentSize.height - visible)
        let offset = scroll.contentOffset.y + insets.top
        // Past either end the thumb squashes against that end, as UIKit's own indicator does.
        let overshoot = offset < 0 ? -offset : max(0, offset - range)
        // For the track as it will be: chasing one still on its way, the length trailed behind and
        // the thumb's top went too far and came back.
        let fullTrack = max(1, bottomTarget - trackTop), fullVisible = max(1, scroll.bounds.height - insets.top - insetTarget)
        let target = max(min(8, fullTrack), min(fullTrack, max(28, fullTrack * fullVisible / max(fullVisible, scroll.contentSize.height))))
        lengthTarget = target
        if jumps {
            shownLength = target
        } else if lengthLink == nil, max(abs((shownLength ?? target) - target), abs(shownBottom - bottomTarget), abs(shownInset - insetTarget)) > 0.5 {
            lengthFrame = 0
            let link = CADisplayLink(target: self, selector: #selector(easeLength(_:)))
            lengthLink = link
            link.add(to: .main, forMode: .common)
        }
        let settled = min(track, shownLength ?? target)
        let length = max(min(8, track), settled - overshoot)
        let progress = min(1, max(0, offset / range))
        // Holding widens the thumb leftwards from the same right edge; its length never changes.
        let width: CGFloat = isPressed ? 8 : 3
        thumb.bounds = CGRect(x: 0, y: 0, width: width, height: length)
        thumb.center = CGPoint(x: bounds.maxX - 3.5 - width / 2, y: trackTop + length / 2 + progress * (track - length))
        thumb.layer.cornerRadius = width / 2
        thumb.isHidden = false
    }

    @objc private func easeLength(_ link: CADisplayLink) {
        guard let shown = shownLength, window != nil else { stopEasingLength(); return }
        let elapsed = lengthFrame > 0 ? min(0.1, link.timestamp - lengthFrame) : link.targetTimestamp - link.timestamp
        lengthFrame = link.timestamp
        func eased(_ shown: CGFloat, to target: CGFloat) -> CGFloat {
            let next = shown + (target - shown) * CGFloat(1 - exp(-elapsed / 0.12))
            return abs(target - next) < 0.5 ? target : next
        }
        shownLength = eased(shown, to: lengthTarget)
        shownBottom = eased(shownBottom, to: bottomTarget)
        shownInset = eased(shownInset, to: insetTarget)
        updateThumb()
        if shownLength == lengthTarget, shownBottom == bottomTarget, shownInset == insetTarget { stopEasingLength() }
    }

    private func stopEasingLength() {
        lengthLink?.invalidate()
        lengthLink = nil
    }

    /// Only scrolling shows the thumb. The keyboard coming or going, or a list growing or
    /// shrinking around it, also moves the offset, and flashed a thumb nobody had asked for.
    var userIsScrolling: Bool {
        guard let scroll = scrollView else { return false }
        return scroll.isTracking || scroll.isDragging || scroll.isDecelerating
            || displayLink != nil || followLink != nil || isPressed
    }

    private func showThumb() {
        guard !thumb.isHidden else { return }
        hideTask?.cancel()
        thumb.layer.removeAnimation(forKey: "opacity")
        thumb.alpha = 1
        guard !isPressed else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, !self.isPressed else { return }
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) { self.thumb.alpha = 0 }
        }
        hideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: task)
    }

    private func setPressed(_ pressed: Bool) {
        isPressed = pressed
        showThumb()
        if pressed {
            feedback.impactOccurred(intensity: 0.8)
            feedback.prepare()
        }
        let changes = { self.updateThumb() }
        if UIAccessibility.isReduceMotionEnabled { changes() }
        else {
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.9,
                           initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === stopTouch else { return true }
        // A bounce always finishes: stopping it would leave the page stranded past its end.
        guard displayLink != nil, let scroll = scrollView else { return false }
        let (lower, upper) = limits(of: scroll)
        return scroll.contentOffset.y >= lower && scroll.contentOffset.y <= upper
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === stopTouch || other === stopTouch {
            return gestureRecognizer is UIPanGestureRecognizer || other is UIPanGestureRecognizer
        }
        return gestureRecognizer.view === self && other.view === self
    }

    @objc private func interruptMomentum(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { stopMomentum() }
    }

    private func stopMomentum() {
        let wasMoving = displayLink != nil
        displayLink?.invalidate()
        displayLink = nil
        momentum = nil
        if wasMoving {
            if isPressed { setPressed(false) }
            else { showThumb() }
        }
    }

    @discardableResult
    private func coast(velocity: CGFloat) -> Bool {
        guard let scroll = scrollView else { return false }
        let velocity = velocity.isFinite ? velocity : 0
        let (lower, upper) = limits(of: scroll)
        let outside = scroll.contentOffset.y < lower - 0.5 || scroll.contentOffset.y > upper + 0.5
        guard outside || abs(velocity) >= 80 else { return false }
        displayLink?.invalidate()
        // Track-to-content scaling can be huge in a long library. Bound the release speed
        // so a short flick glides through nearby screens rather than jumping to an end.
        let limit = max(1, scroll.bounds.height) * 12
        let speed = min(limit, max(-limit, velocity))
        // Hitting an end bounces a little past it, at most a tenth of the screen, then settles.
        let bounce = UIAccessibility.isReduceMotionEnabled ? 0 : Double(scroll.bounds.height) * 0.1
        momentum = ScrollMomentum(position: Double(scroll.contentOffset.y), velocity: Double(speed),
                                  decelerationRate: Double(scroll.decelerationRate.rawValue), maxOvershoot: bounce)
        previousFrame = 0
        let link = CADisplayLink(target: self, selector: #selector(advanceMomentum(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
        showThumb()
        return true
    }

    @objc private func advanceMomentum(_ link: CADisplayLink) {
        guard let scroll = scrollView, window != nil, var motion = momentum else { stopMomentum(); return }
        let elapsed = previousFrame > 0 ? link.timestamp - previousFrame : link.targetTimestamp - link.timestamp
        previousFrame = link.timestamp
        guard elapsed >= 0, elapsed < 0.25 else { stopMomentum(); return }
        let (lower, upper) = limits(of: scroll)
        let moving = motion.advance(by: elapsed, within: Double(lower)...Double(upper))
        momentum = motion
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: motion.position), animated: false)
        if !moving { stopMomentum() }
    }

    /// Quick edge swipes also coast normally; a held scrub uses the same pan's velocity.
    @objc private func panNormally(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            panIsScrubbing = isPressed && displayLink == nil
            fingerVelocity = gesture.velocity(in: self).y
            if panIsScrubbing { return }
            stopMomentum()
            refreshBinding()
            guard let scroll = scrollView else { return }
            scroll.setContentOffset(scroll.contentOffset, animated: false)
            startOffset = scroll.contentOffset.y
            showThumb()
        case .changed:
            fingerVelocity = gesture.velocity(in: self).y
            guard !panIsScrubbing, let scroll = scrollView else { return }
            let offset = rubberBanded(startOffset - gesture.translation(in: self).y, in: scroll)
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset), animated: false)
        case .ended:
            fingerVelocity = gesture.velocity(in: self).y
            guard !panIsScrubbing else { return }
            if !coast(velocity: -fingerVelocity) { showThumb() }
        case .cancelled, .failed:
            if !panIsScrubbing { showThumb() }
        default: break
        }
    }

    private func limits(of scroll: UIScrollView) -> (CGFloat, CGFloat) {
        let lower = -scroll.adjustedContentInset.top
        return (lower, max(lower, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom))
    }

    /// Past an end the page stretches like a rubber band instead of stopping hard. `scale` turns
    /// content points back into finger points, so a scrub stretches by how far the finger went.
    private func rubberBanded(_ raw: CGFloat, in scroll: UIScrollView, scale: CGFloat = 1) -> CGFloat {
        let (lower, upper) = limits(of: scroll)
        let edge = raw < lower ? lower : raw > upper ? upper : raw
        guard edge != raw else { return raw }
        return edge + CGFloat(ScrollMomentum.rubberBand(Double((raw - edge) / max(1, scale)), dimension: Double(scroll.bounds.height)))
    }

    private func follow(to target: CGFloat) {
        scrubTarget = target
        guard followLink == nil else { return }
        followFrame = 0
        contentVelocity = 0
        let link = CADisplayLink(target: self, selector: #selector(advanceFollow(_:)))
        followLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func advanceFollow(_ link: CADisplayLink) {
        guard let scroll = scrollView, window != nil else { stopFollowing(); return }
        let elapsed = followFrame > 0 ? link.timestamp - followFrame : link.targetTimestamp - link.timestamp
        followFrame = link.timestamp
        guard elapsed > 0, elapsed < 0.25 else { return }
        let current = scroll.contentOffset.y
        let next = current + (scrubTarget - current) * CGFloat(1 - exp(-elapsed / Self.scrubLag))
        contentVelocity = contentVelocity * 0.3 + (next - current) / CGFloat(elapsed) * 0.7
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: next), animated: false)
        updateThumb()
    }

    private func stopFollowing() {
        followLink?.invalidate()
        followLink = nil
    }

    private func candidate(at point: CGPoint) -> UIScrollView? {
        guard let window, !findingScrollCandidate else { return nil }
        // Ask UIKit which content actually owns this point. A window-wide subtree
        // search can select the retained, transformed list of a departed zoom page.
        // Exclude only this handle during the query, so its overlay does not recurse.
        findingScrollCandidate = true
        defer { findingScrollCandidate = false }
        let location = convert(point, to: window)
        guard let hit = window.hitTest(location, with: nil) else { return nil }
        var responder: UIResponder? = self
        var owner: UIViewController?
        while let current = responder {
            if let controller = current as? UIViewController { owner = controller; break }
            responder = current.next
        }
        // A sheet/player above this page has its own scroll handling. Never hide
        // that page's native indicator from an overlay underneath its presentation.
        guard let scope = owner?.view, hit.isDescendant(of: scope) else { return nil }
        var ancestor: UIView? = hit
        while let view = ancestor {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled,
               (scroll.alwaysBounceVertical || scroll.contentSize.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom > scroll.bounds.height + 1),
               scroll.bounds.height > 140, scroll.bounds.width > 100 { return scroll }
            if view === scope { break }
            ancestor = view.superview
        }
        return nil
    }

    @objc private func scrub(_ gesture: UILongPressGestureRecognizer) {
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            stopMomentum()
            stopFollowing()
            refreshBinding()
            guard let scroll = scrollView else { return }
            panIsScrubbing = true
            fingerVelocity = 0
            scroll.setContentOffset(scroll.contentOffset, animated: false)
            startOffset = scroll.contentOffset.y
            startY = location.y
            let insets = scroll.adjustedContentInset
            let visible = max(1, scroll.bounds.height - insets.top - insets.bottom)
            let length = max(visible, scroll.contentSize.height)
            let range = max(0, length - visible)
            let travel = max(44, visible * (1 - visible / length))
            pointsPerPoint = max(1, range / travel)
            setPressed(true)
        case .changed:
            guard let scroll = scrollView else { return }
            let raw = startOffset + (location.y - startY) * pointsPerPoint
            follow(to: rubberBanded(raw, in: scroll, scale: pointsPerPoint))
        case .ended:
            // The page's own speed, not the finger's: it has caught up with a finger that stopped.
            let velocity = followLink == nil ? 0 : contentVelocity
            stopFollowing()
            // Letting go ends the hold: the thumb slims back down while the page glides on.
            coast(velocity: velocity)
            setPressed(false)
        case .cancelled, .failed:
            stopFollowing()
            coast(velocity: 0)
            setPressed(false)
        default: break
        }
    }
}
#endif

private extension EnvironmentValues {
    @Entry var scrollIndicatorHandled = false
}

private struct ScrollIndicatorPriority: ViewModifier {
    let revision: Int
    @Environment(\.scrollIndicatorHandled) private var handled
    func body(content: Content) -> some View {
        #if os(iOS)
        if handled { content }
        else {
            content.environment(\.scrollIndicatorHandled, true)
                .overlay(alignment: .trailing) { ScrollEdgeScrubber(revision: revision).frame(width: 24).accessibilityHidden(true) }
        }
        #else
        content
        #endif
    }
}

extension View {
    func scrollIndicatorPriority(revision: Int = 0) -> some View { modifier(ScrollIndicatorPriority(revision: revision)) }
}
