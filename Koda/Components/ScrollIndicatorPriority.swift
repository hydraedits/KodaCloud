import SwiftUI
#if os(iOS)
import UIKit

/// The right edge is reserved for fast scrolling, ahead of card presses and context menus.
private struct ScrollEdgeScrubber: UIViewRepresentable {
    func makeUIView(context: Context) -> EdgeScrollHandle { EdgeScrollHandle() }
    func updateUIView(_ uiView: EdgeScrollHandle, context: Context) {}
}

private final class EdgeScrollHandle: UIView {
    private weak var scrollView: UIScrollView?
    private var startY: CGFloat = 0
    private var startOffset: CGFloat = 0
    private var pointsPerPoint: CGFloat = 1

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isAccessibilityElement = false
        let drag = UILongPressGestureRecognizer(target: self, action: #selector(scrub(_:)))
        drag.minimumPressDuration = 0
        drag.allowableMovement = .greatestFiniteMagnitude
        drag.cancelsTouchesInView = true
        addGestureRecognizer(drag)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.contains(point) && candidate(at: point) != nil
    }

    private func candidate(at point: CGPoint) -> UIScrollView? {
        guard let window else { return nil }
        let location = convert(point, to: window)
        var candidates: [UIScrollView] = []
        func visit(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01, view !== self else { return }
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled,
               scroll.contentSize.height > scroll.bounds.height + 1,
               scroll.bounds.width > 100,
               scroll.convert(scroll.bounds, to: window).contains(location) {
                candidates.append(scroll)
            }
            for child in view.subviews { visit(child) }
        }
        visit(window)
        return candidates.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    @objc private func scrub(_ gesture: UILongPressGestureRecognizer) {
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            guard let scroll = candidate(at: location) else { return }
            scrollView = scroll
            scroll.setContentOffset(scroll.contentOffset, animated: false)
            startOffset = scroll.contentOffset.y
            startY = location.y
            let insets = scroll.adjustedContentInset
            let visible = max(1, scroll.bounds.height - insets.top - insets.bottom)
            let length = max(visible, scroll.contentSize.height)
            let range = max(0, length - visible)
            let travel = max(44, visible * (1 - visible / length))
            pointsPerPoint = max(1, range / travel)
            scroll.flashScrollIndicators()
        case .changed:
            guard let scroll = scrollView else { return }
            let lower = -scroll.adjustedContentInset.top
            let upper = max(lower, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let offset = min(upper, max(lower, startOffset + (location.y - startY) * pointsPerPoint))
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset), animated: false)
            scroll.flashScrollIndicators()
        default:
            scrollView = nil
        }
    }
}
#endif

extension View {
    func scrollIndicatorPriority() -> some View {
        #if os(iOS)
        overlay(alignment: .trailing) {
            ScrollEdgeScrubber().frame(width: 24).accessibilityHidden(true)
        }
        #else
        self
        #endif
    }
}
