import SwiftUI

#if os(iOS)
import UIKit

/// The three lines at the end of a queue row, as in Music: a finger on them picks the row up at
/// once and moves it.
///
/// SwiftUI shows its own only in edit mode, which switches every swipe action off. Its list is a
/// `UICollectionView`, which moves the row here as it does there, and hands the new order to the
/// list's `onMove`. Without one, there is no list to move the row in and nothing happens.
struct QueueGrip: UIViewRepresentable {
    let canMove: () -> Bool
    /// The rows of the list that can be moved: there can be others above and below them.
    let rows: Range<Int>
    /// The row was picked up, or, with false, put down.
    let lifted: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIImageView {
        let view = GripView(image: UIImage(systemName: "line.3.horizontal"))
        view.contentMode = .center
        view.tintColor = .tertiaryLabel
        view.isUserInteractionEnabled = true
        view.isAccessibilityElement = false
        let hold = Hold(target: context.coordinator, action: #selector(Coordinator.moved))
        hold.minimumPressDuration = 0
        hold.allowableMovement = .infinity
        hold.delegate = context.coordinator
        view.addGestureRecognizer(hold)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        context.coordinator.grip = self
        view.preferredSymbolConfiguration = .init(pointSize: CGFloat(17).scaled, weight: .regular)
    }

    /// The held song came on, and its row went: nobody else would say that it was put down.
    static func dismantleUIView(_ view: UIImageView, coordinator: Coordinator) { coordinator.drop() }

    /// The list also picks a row up on a long press, to drag it out of the app: that one is drawn
    /// on black, cut off at the list's edges, and the menu comes up under it.
    final class GripView: UIImageView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            QueueGrip.list(of: self)?.dragInteractionEnabled = false
        }
    }

    /// Has the finger from the moment it comes down, and remembers where that was: a quick one is
    /// well on its way by the time it is reported, and the row stayed that far behind it.
    fileprivate final class Hold: UILongPressGestureRecognizer {
        private(set) var start = CGPoint.zero

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if state == .possible, let touch = touches.first { start = touch.location(in: nil) }
            super.touchesBegan(touches, with: event)
        }
    }

    static func list(of view: UIView) -> UICollectionView? {
        sequence(first: view, next: \.superview).lazy.compactMap { $0 as? UICollectionView }.first
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var grip: QueueGrip?
        private weak var list: UICollectionView?
        /// From the finger to the middle of the row, which stays in its column.
        private var reach: CGFloat = 0
        private var middle: CGFloat = 0
        private var height: CGFloat = 0

        /// Nothing else has a say in a finger on the lines. The row's menu came up under one that
        /// rested there, and took the row away from it: it snapped back once the finger moved.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { true }

        @objc func moved(_ press: UIGestureRecognizer) {
            switch press.state {
            case .began:
                guard grip?.canMove() == true, let hold = press as? Hold, let view = press.view, let list = QueueGrip.list(of: view),
                      let cell = sequence(first: view, next: \.superview).lazy.compactMap({ $0 as? UICollectionViewCell }).first,
                      let path = list.indexPath(for: cell), list.beginInteractiveMovementForItem(at: path) else { return }
                self.list = list
                reach = cell.center.y - list.convert(hold.start, from: nil).y
                middle = cell.center.x
                height = cell.bounds.height
                grip?.lifted(true)
                follow(press)
            case .changed:
                follow(press)
            case .ended:
                list?.endInteractiveMovement()
                finish()
            default:
                list?.cancelInteractiveMovement()
                finish()
            }
        }

        private func follow(_ press: UIGestureRecognizer) {
            guard let list, let rows = grip?.rows else { return }
            var y = press.location(in: list).y + reach
            // Among the songs of the queue, not up into what is above them, where the list wouldn't have
            // it and put it back, over and over: it flickered. Told by the rows around the songs. The
            // first song's own place is the finger's once the held one is the first.
            let top = rows.lowerBound == 0 ? 0 : list.layoutAttributesForItem(at: IndexPath(item: rows.lowerBound - 1, section: 0))?.frame.maxY
            let bottom = rows.upperBound >= list.numberOfItems(inSection: 0) ? list.contentSize.height
                : list.layoutAttributesForItem(at: IndexPath(item: rows.upperBound, section: 0))?.frame.minY
            if let top, let bottom { y = max(min(y, bottom - height / 2), top + height / 2) }
            list.updateInteractiveMovementTargetPosition(CGPoint(x: middle, y: y))
        }

        func drop() {
            guard list != nil else { return }
            list?.cancelInteractiveMovement()
            list = nil
            // Views are being updated now, and what this changes is theirs.
            DispatchQueue.main.async { [grip] in grip?.lifted(false) }
        }

        private func finish() {
            guard list != nil else { return }
            list = nil
            grip?.lifted(false)
        }
    }
}
#endif
