import SwiftUI
#if os(iOS)
import UIKit
import OSLog
#endif

@MainActor @Observable
final class NavigationPageActivity {
    var acceptsTouches = true
    #if os(iOS)
    /// Behind the page's own cover, if it has one (see `CoverZoom`).
    @ObservationIgnored weak var cover: UIView?
    #endif

    func setActive(_ active: Bool) {
        acceptsTouches = active
    }
}

#if os(iOS)
/// Follow UIKit's actual navigation lifecycle, including cancelled interactive returns.
/// Drawing may continue during a zoom; departed content must not keep receiving touches.
private struct NavigationPageInteraction: ViewModifier {
    let zoom: CoverZoomID?
    @State private var activity = NavigationPageActivity()

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(activity.acceptsTouches)
            .environment(\.navigationPageActivity, activity)
            .background { PageLifecycleObserver(activity: activity, zoom: zoom).frame(width: 0, height: 0).allowsHitTesting(false) }
    }
}


private struct PageLifecycleObserver: UIViewControllerRepresentable {
    let activity: NavigationPageActivity
    let zoom: CoverZoomID?
    func makeUIViewController(context: Context) -> Controller {
        Controller(activity: activity, zoom: zoom.map { CoverZoom(id: $0, activity: activity) })
    }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        let activity: NavigationPageActivity
        private let zoom: CoverZoom?
        private weak var knownHost: UIViewController?
        private weak var knownNavigation: UINavigationController?
        private var transitionID = 0

        init(activity: NavigationPageActivity, zoom: CoverZoom?) {
            self.activity = activity
            self.zoom = zoom
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func loadView() { view = UIView(); view.isUserInteractionEnabled = false }

        /// The page is made and given its transition before the stack pushes it, and UIKit starts
        /// the zoom before the page hears it will appear: this is the moment in between.
        override func willMove(toParent parent: UIViewController?) {
            super.willMove(toParent: parent)
            if let parent { zoom?.lineUp(parent) }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            transitionID += 1
            if let nav = navigationController {
                knownNavigation = nav
                knownHost = navigationHost(in: nav) ?? knownHost
            }
            // Content rebuilt while its page shrinks away after a cancelled opening (an album
            // finishing loading) brings a new observer that also hears "will appear". UIKit's
            // transition still says this page is backing out, so it stays out of touch.
            if let host = backingOutHost() {
                excludeHost(host)
                diagnose("willAppearWhileBackingOut")
                return
            }
            restoreHost()
            activity.setActive(true)
            diagnose("willAppear")
            watchArrival()
        }

        /// A swipe back during the opening zoom cancels the push rather than popping. The page
        /// then shrinks back into its cover for about a second while UIKit still lists it as the
        /// top page, and UIKit keeps the page beneath from taking touches until the animation
        /// ends, so every touch reached the invisible page: scrolls moved its hidden list and taps
        /// played its songs (#67). Once the finger lifts on a cancelled arrival, this page stops
        /// taking touches; the page beneath takes them again (see `watchDeparture`).
        private func watchArrival() {
            let id = transitionID
            guard let nav = navigationController ?? knownNavigation,
                  let transition = transitionCoordinator ?? nav.transitionCoordinator,
                  let host = navigationHost(in: nav) ?? knownHost,
                  transition.viewController(forKey: .to) === host else { return }
            if transition.isAnimated, nav.viewControllers.contains(host) {
                PlayerCoverZoom.noteNavigation(transition, in: nav, motion: zoom == nil ? .slide : .opening)
            }
            let backOut: (UIViewControllerTransitionCoordinatorContext) -> Void = { [weak self, weak host] context in
                // Catching a running transition also reports a change: only the finger lifting counts.
                guard let self, transitionID == id, !context.isInteractive, context.isCancelled, let host else { return }
                excludeHost(host)
                diagnose("arrivalCancelled")
            }
            transition.notifyWhenInteractionChanges(backOut)
            transition.animate(alongsideTransition: nil, completion: backOut)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            transitionID += 1
            let id = transitionID
            activity.setActive(false)
            diagnose("willDisappear")
            watchDeparture(id)
        }

        private func watchDeparture(_ id: Int) {
            guard let nav = navigationController ?? knownNavigation,
                  let transition = transitionCoordinator ?? nav.transitionCoordinator,
                  let host = navigationHost(in: nav) ?? knownHost,
                  transition.viewController(forKey: .from) === host else { return }

            if transition.isAnimated,
               let destination = transition.viewController(forKey: .to),
               let target = nav.viewControllers.firstIndex(of: destination),
               target < (nav.viewControllers.firstIndex(of: host) ?? nav.viewControllers.count) {
                PlayerCoverZoom.noteNavigation(transition, in: nav, motion: .returning(zoom))
            }

            if zoom != nil, transition.isInteractive,
               transition.viewController(forKey: .to) === nav.viewControllers.first {
                fadeOutgoingControls(in: nav.navigationBar, during: transition)
            }

            if let zoom, transition.isAnimated, !transition.isInteractive, let window = nav.view.window {
                zoom.holdSteady(during: transition, in: window)
            }

            // The gesture belongs to UIKit's navigation container. Wait until its finger
            // interaction ends before excluding the outgoing host from new hit tests.
            // Cancellation restores that same page, rather than rebuilding the source.
            transition.notifyWhenInteractionChanges { [weak self, weak host] context in
                // Catching a running transition also reports a change: only the finger lifting counts.
                guard let self, transitionID == id, !context.isInteractive else { return }
                if context.isCancelled {
                    restoreHost()
                    activity.setActive(true)
                    // UIKit keeps the departing page from taking touches until the reverse
                    // animation ends, though it is the page on screen again: take them now.
                    host?.viewIfLoaded?.isUserInteractionEnabled = true
                } else if let host {
                    excludeHost(host)
                }
                diagnose(context.isCancelled ? "interactionCancelled" : "interactionFinished")
            }
            transition.animate(alongsideTransition: nil) { [weak self, weak host] context in
                guard let self, transitionID == id else { return }
                if context.isCancelled {
                    restoreHost()
                    activity.setActive(true)
                } else if let host {
                    excludeHost(host)
                }
                diagnose(context.isCancelled ? "returnCancelled" : "departureCompleted")
            }
        }

        // During a held return UIKit can paint the outgoing Back and action
        // groups on top of Home's incoming principal item. The bar itself is
        // shared. Only fade the compact groups, leaving the full-width title
        // and the status edge untouched. Restore even on a cancelled pop.
        private func fadeOutgoingControls(in bar: UINavigationBar, during transition: UIViewControllerTransitionCoordinator) {
            // iOS rebuilds the individual glass buttons when the pop begins.
            // Find their stable hosting view by the pair at opposite edges.
            // Fall back to UIKit if the bar has no separate group for them.
            func controlHost(_ view: UIView) -> UIView? {
                if view.bounds.isEmpty, view.subviews.count >= 2 {
                    let frames = view.subviews.map { $0.convert($0.bounds, to: bar) }
                    guard frames.contains(where: { $0.width >= 32 && $0.maxX < bar.bounds.midX }),
                          frames.contains(where: { $0.width >= 32 && $0.minX > bar.bounds.midX }) else { return nil }
                    var node = view
                    while let parent = node.superview, parent !== bar {
                        if node.bounds.size == bar.bounds.size, parent.subviews.count > 1 {
                            return node
                        }
                        node = parent
                    }
                }
                for child in view.subviews {
                    if let host = controlHost(child) { return host }
                }
                return nil
            }
            guard let layer = controlHost(bar)?.layer else { return }
            let key = "koda.departingControls"
            guard transition.animate(alongsideTransition: nil, completion: { _ in
                layer.removeAnimation(forKey: key)
            }) else { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
            fade.toValue = 0
            fade.duration = 0.13
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            layer.add(fade, forKey: key)
            transition.notifyWhenInteractionChanges { context in
                guard !context.isInteractive, context.isCancelled else { return }
                let restore = CABasicAnimation(keyPath: "opacity")
                restore.fromValue = layer.presentation()?.opacity ?? 0
                restore.toValue = layer.opacity
                restore.duration = 0.15
                layer.add(restore, forKey: key)
            }
        }

        private func navigationHost(in nav: UINavigationController) -> UIViewController? {
            let transition = transitionCoordinator ?? nav.transitionCoordinator
            // A pop can remove its source from viewControllers before disappearance.
            let participants = nav.viewControllers + [transition?.viewController(forKey: .from),
                                                       transition?.viewController(forKey: .to)].compactMap { $0 }
            var node: UIViewController? = self
            while let current = node {
                if participants.contains(where: { $0 === current }) { return current }
                node = current.parent
            }
            return nil
        }

        /// This page, while UIKit is reversing its cancelled opening.
        private func backingOutHost() -> UIViewController? {
            guard let host = knownHost,
                  let transition = transitionCoordinator ?? knownNavigation?.transitionCoordinator,
                  transition.isCancelled, transition.viewController(forKey: .to) === host else { return nil }
            return host
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if let host = backingOutHost() {
                excludeHost(host)
                diagnose("didAppearWhileBackingOut")
                return
            }
            restoreHost()
            activity.setActive(true)
            diagnose("didAppear")
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            activity.setActive(false)
            if let host = knownHost, let nav = knownNavigation, nav.topViewController !== host {
                excludeHost(host)
            }
            diagnose("didDisappear")
        }

        private func excludeHost(_ host: UIViewController) {
            NavigationHostInteraction.exclude(host)
            activity.setActive(false)
        }

        private func restoreHost() {
            if let host = knownHost { NavigationHostInteraction.restore(host) }
        }

        private func diagnose(_ event: String) {
            #if DEBUG
            guard UITestConfiguration.enabled else { return }
            let nav = navigationController ?? knownNavigation
            let host = nav.flatMap { navigationHost(in: $0) } ?? knownHost
            let top = nav?.topViewController === host
            let enabled = host?.viewIfLoaded?.isUserInteractionEnabled ?? false
            let depth = nav?.viewControllers.count ?? 0
            let preferred = host?.preferredTransition.map { String(describing: type(of: $0)) } ?? "none"
            let gestures = nav?.view.gestureRecognizers?.map { String(describing: type(of: $0)) }.joined(separator: ",") ?? "none"
            let identity = host.map { String(describing: ObjectIdentifier($0)) } ?? "none"
            Logger(subsystem: "ivors.Koda.Navigation", category: "Lifecycle")
                .notice("\(event, privacy: .public) host=\(identity, privacy: .public) transition=\(preferred, privacy: .public) gestures=\(gestures, privacy: .public) top=\(top) depth=\(depth) enabled=\(enabled) content=\(self.activity.acceptsTouches)")
            #endif
        }
    }
}
@MainActor private enum NavigationHostInteraction {
    private static let previous = NSMapTable<UIViewController, NSNumber>.weakToStrongObjects()
    static func exclude(_ host: UIViewController) {
        if previous.object(forKey: host) == nil {
            previous.setObject(NSNumber(value: host.view.isUserInteractionEnabled), forKey: host)
        }
        host.view.isUserInteractionEnabled = false
    }
    static func restore(_ host: UIViewController) {
        guard let enabled = previous.object(forKey: host) else { return }
        host.viewIfLoaded?.isUserInteractionEnabled = enabled.boolValue
        previous.removeObject(forKey: host)
    }
}

#endif

extension EnvironmentValues {
    @Entry var navigationPageActivity: NavigationPageActivity? = nil
}

extension View {
    /// `zoom` is the cover the page opens out of, if it does.
    func navigationPageInteractionBoundary(zoom: CoverZoomID? = nil) -> some View {
        #if os(iOS)
        modifier(NavigationPageInteraction(zoom: zoom))
        #else
        self
        #endif
    }
}
