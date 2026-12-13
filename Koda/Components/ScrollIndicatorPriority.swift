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
private final class EdgeScrollHandle: UIView {
    private let thumb = UIView()
    private weak var scrollView: UIScrollView?
    private var observations: [NSKeyValueObservation] = []
    private var originalIndicatorVisibility = true
    private var isPressed = false
    private var hideTask: DispatchWorkItem?
    private let feedback = UIImpactFeedbackGenerator(style: .light)
    private var navigationRevision: Int?
    private var startY: CGFloat = 0
    private var startOffset: CGFloat = 0
    private var pointsPerPoint: CGFloat = 1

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
        addGestureRecognizer(drag)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panNormally(_:)))
        pan.require(toFail: drag)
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
        guard bounds.contains(point), let scroll = candidate(at: point) else { return false }
        guard thumb.alpha > 0.05, !thumb.isHidden else { return false }
        return scroll.contentSize.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom > scroll.bounds.height + 1
    }

    func detach() {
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
            originalIndicatorVisibility = target.showsVerticalScrollIndicator
            observations = Self.observers(for: target, handle: self)
        }
        target.showsVerticalScrollIndicator = false
        updateThumb()
    }

    private static func observers(for scroll: UIScrollView, handle: EdgeScrollHandle) -> [NSKeyValueObservation] {
        [observe(scroll, keyPath: \.contentOffset, handle: handle, scrolling: true),
         observe(scroll, keyPath: \.contentSize, handle: handle),
         observe(scroll, keyPath: \.bounds, handle: handle)]
    }

    // Form UIKit key paths on its actor; callbacks themselves must not inherit that isolation.
    nonisolated private static func observe<Value>(_ scroll: UIScrollView, keyPath: KeyPath<UIScrollView, Value>, handle: EdgeScrollHandle, scrolling: Bool = false) -> NSKeyValueObservation {
        scroll.observe(keyPath, options: .new) { [weak handle] _, _ in
            Task { @MainActor in
                handle?.updateThumb()
                if scrolling { handle?.showThumb() }
            }
        }
    }

    private func updateThumb() {
        guard let scroll = scrollView, window != nil else { thumb.isHidden = true; return }
        let insets = scroll.adjustedContentInset
        let visible = max(1, scroll.bounds.height - insets.top - insets.bottom)
        let range = scroll.contentSize.height - visible
        guard range > 1 else { thumb.isHidden = true; return }
        let viewport = scroll.convert(scroll.bounds, to: self).intersection(bounds)
        let indicatorInsets = scroll.verticalScrollIndicatorInsets
        let trackTop = max(bounds.minY + 4, viewport.minY + indicatorInsets.top + 4)
        let trackBottom = min(bounds.maxY - 4, viewport.maxY - indicatorInsets.bottom - 4)
        let track = max(1, trackBottom - trackTop)
        let length = min(track, max(28, track * visible / max(visible, scroll.contentSize.height)))
        let progress = min(1, max(0, (scroll.contentOffset.y + insets.top) / range))
        // Holding widens the thumb leftwards from the same right edge; its length never changes.
        let width: CGFloat = isPressed ? 8 : 3
        thumb.bounds = CGRect(x: 0, y: 0, width: width, height: length)
        thumb.center = CGPoint(x: bounds.maxX - 3.5 - width / 2, y: trackTop + length / 2 + progress * (track - length))
        thumb.layer.cornerRadius = width / 2
        thumb.isHidden = false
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
            feedback.impactOccurred(intensity: 0.7)
            feedback.prepare()
        }
        let changes = { self.updateThumb() }
        if UIAccessibility.isReduceMotionEnabled { changes() }
        else {
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.9,
                           initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
        }
    }

    /// A quick swipe at the edge still moves the page normally; it never opens a card.
    @objc private func panNormally(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            refreshBinding()
            guard let scroll = scrollView else { return }
            scroll.setContentOffset(scroll.contentOffset, animated: false)
            startOffset = scroll.contentOffset.y
            showThumb()
        case .changed:
            guard let scroll = scrollView else { return }
            let lower = -scroll.adjustedContentInset.top
            let upper = max(lower, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let offset = min(upper, max(lower, startOffset - gesture.translation(in: self).y))
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset), animated: false)
        default:
            showThumb()
        }
    }

    private func candidate(at point: CGPoint) -> UIScrollView? {
        guard let window else { return nil }
        let location = convert(point, to: window)
        func visit(_ view: UIView) -> UIScrollView? {
            guard !view.isHidden, view.alpha > 0.01, view !== self else { return nil }
            for child in view.subviews.reversed() {
                if let found = visit(child) { return found }
            }
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled,
               (scroll.alwaysBounceVertical || scroll.contentSize.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom > scroll.bounds.height + 1),
               scroll.bounds.height > 140, scroll.bounds.width > 100, scroll.convert(scroll.bounds, to: window).contains(location) { return scroll }
            return nil
        }
        return visit(window)
    }

    @objc private func scrub(_ gesture: UILongPressGestureRecognizer) {
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            refreshBinding()
            guard let scroll = scrollView else { return }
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
            let lower = -scroll.adjustedContentInset.top
            let upper = max(lower, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let offset = min(upper, max(lower, startOffset + (location.y - startY) * pointsPerPoint))
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset), animated: false)
            updateThumb()
        default:
            setPressed(false)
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
