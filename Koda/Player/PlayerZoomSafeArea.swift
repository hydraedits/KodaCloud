import SwiftUI

#if os(iOS)
import UIKit

/// Keeps the tabs' layout still while Now Playing zooms in from the mini-player or back into it (#77).
///
/// For a modal zoom UIKit shrinks the tab bar controller's content behind the new screen, with a
/// scale on its layer. The tabs then work out their safe areas inside the shrunken frame, so the
/// status bar and the mini-player seem to cover less of them: Home's bar and list jumped up 37 pt
/// in the frame before the zoom started, and back down as it ended. Music's player has no such
/// jump. Each tab is given back, as extra safe area, what the shrink took away, so its layout is
/// what it was and the shrink only scales a still picture.
///
/// The owner approved this workaround for #77.
struct PlayerZoomSafeArea: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            follow()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            follow()
        }

        /// Opening and closing both change the shrink, interactively too: match it when the
        /// animation is set up, and again once it has finished or been cancelled.
        private func follow() {
            let window = view.window ?? presentingViewController?.view.window
            Self.watch(window)
            Self.match(in: window)
            guard let coordinator = transitionCoordinator else { return }
            coordinator.animate(alongsideTransition: { _ in
                UIView.performWithoutAnimation { Self.match(in: window) }
            }, completion: { _ in
                Self.match(in: window)
            })
        }

        private static var watcher: NSKeyValueObservation?

        static func watch(_ window: UIWindow?) {
            guard watcher == nil, let tabs = window?.rootViewController.flatMap(tabBarController(in:)) else { return }
            watcher = tabs.view.layer.observe(\.sublayerTransform, options: [.new]) { [weak window] _, _ in
                MainActor.assumeIsolated { match(in: window) }
            }
        }

        /// What each tab was given last, so a later change replaces it rather than adding to it.
        private static var given: [ObjectIdentifier: UIEdgeInsets] = [:]

        static func match(in window: UIWindow?) {
            guard let tabs = window?.rootViewController.flatMap(tabBarController(in:)) else { return }
            let lost = lostInsets(of: tabs)
            for tab in tabs.children {
                let key = ObjectIdentifier(tab)
                let previous = given[key] ?? .zero
                guard previous != lost else { continue }
                var extra = tab.additionalSafeAreaInsets
                extra.top += lost.top - previous.top
                extra.bottom += lost.bottom - previous.bottom
                tab.additionalSafeAreaInsets = extra
                given[key] = lost == .zero ? nil : lost
            }
            tabs.view.layoutIfNeeded()
        }

        /// How much of the status bar and of the bottom edge the shrink moved the tabs out from
        /// under, with nothing more than the tab bar controller's own safe area to give back.
        private static func lostInsets(of tabs: UITabBarController) -> UIEdgeInsets {
            let layer = tabs.view.layer
            let scale = layer.sublayerTransform
            guard !CATransform3DIsIdentity(scale) else { return .zero }
            let bounds = layer.bounds
            let middle = bounds.minY + bounds.height * layer.anchorPoint.y
            let top = middle + scale.m22 * (bounds.minY - middle) + scale.m42 - bounds.minY
            let bottom = bounds.maxY - (middle + scale.m22 * (bounds.maxY - middle) + scale.m42)
            let own = tabs.view.safeAreaInsets
            return UIEdgeInsets(top: min(own.top, max(0, top)), left: 0,
                                bottom: min(own.bottom, max(0, bottom)), right: 0)
        }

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
