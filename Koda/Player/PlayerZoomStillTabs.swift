import SwiftUI

#if os(iOS)
import UIKit

/// Keeps the tabs still behind Now Playing while it zooms out of the mini-player and back (#77).
///
/// For a presented zoom UIKit shrinks the tab bar controller's content behind the new screen,
/// with a scale on its layer, though the player is in a window of its own (`PlayerWindow`); the zoom of a pushed page (an album, a playlist) leaves the page
/// behind where it is, and so does Music's player. Nothing in `ZoomOptions` turns the shrink
/// off, and the tabs cannot be the root of an outer stack to push the player onto: their own
/// navigation bars go. So the scale is taken off again as it is set. The zoom itself, its
/// dimming and its gestures stay the system's.
///
/// The owner approved a workaround for #77; this replaces the earlier one, which kept the
/// shrink and corrected the tabs' safe areas inside it.
struct PlayerZoomStillTabs: UIViewRepresentable {
    /// Read only so that SwiftUI calls `updateUIView` just before it presents or dismisses.
    let isOpen: Bool

    func makeUIView(context: Context) -> Watcher { Watcher() }
    func updateUIView(_ watcher: Watcher, context: Context) {
        if watcher.isOpen != isOpen {
            watcher.keepFullRate()
            watcher.changed = CACurrentMediaTime()
        }
        watcher.isOpen = isOpen
        watcher.watch()
    }

    final class Watcher: UIView {
        var isOpen = false
        var changed: CFTimeInterval = 0
        private var observation: NSKeyValueObservation?
        private weak var watched: CALayer?
        private var fullRate: CADisplayLink?

        /// Asks for 120 Hz while the player opens or closes. Left to itself iOS moved between 120
        /// and 60 within one opening, about ten late frames each time. Measured on an iPhone 14
        /// Pro Max: none late when asked (#77). `PlayerCard` asks for itself while it is held.
        func keepFullRate() {
            fullRate?.invalidate()
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            fullRate = link
            // The link keeps this view alive until it stops, so it always stops.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { link.invalidate() }
        }

        @objc private func tick() {}

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            watch()
        }

        /// SwiftUI builds the tab bar controller after this view is in the window, so this is
        /// asked again whenever the player is about to open or close.
        func watch() {
            guard let tabs = window?.rootViewController.flatMap(Self.tabBarController(in:)) else { return }
            let layer = tabs.view.layer
            guard watched !== layer else { return }
            watched = layer
            observation = layer.observe(\.sublayerTransform) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.settle() }
            }
        }

        /// The scale is taken off inside the setter that put it on and without an animation, so
        /// UIKit's own animation of it, which starts next, runs from no scale to no scale. Set
        /// back any later, or animated, the tabs are drawn shrunk for a frame and spring back.
        private func settle() {
            guard let layer = watched, !CATransform3DIsIdentity(layer.sublayerTransform), isPlayerTransition else { return }
            UIView.performWithoutAnimation { layer.sublayerTransform = CATransform3DIdentity }
        }

        /// Only the player's zoom: open, or closing, which starts after `isOpen` is cleared.
        private var isPlayerTransition: Bool { isOpen || CACurrentMediaTime() - changed < 1.5 }

        private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children {
                if let tabs = tabBarController(in: child) { return tabs }
            }
            return nil
        }
    }
}
#endif
