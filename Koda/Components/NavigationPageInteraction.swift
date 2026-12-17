import SwiftUI

@MainActor @Observable
final class NavigationPageActivity {
    var acceptsTouches = true

    func setActive(_ active: Bool) {
        acceptsTouches = active
    }
}

#if os(iOS)
import UIKit
import OSLog

/// Follow UIKit's actual navigation lifecycle, including cancelled interactive returns.
/// Drawing may continue during a zoom; departed content must not keep receiving touches.
private struct NavigationPageInteraction: ViewModifier {
    @State private var activity = NavigationPageActivity()

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(activity.acceptsTouches)
            .environment(\.navigationPageActivity, activity)
            .background { PageLifecycleObserver(activity: activity).frame(width: 0, height: 0).allowsHitTesting(false) }
    }
}


private struct PageLifecycleObserver: UIViewControllerRepresentable {
    let activity: NavigationPageActivity
    func makeUIViewController(context: Context) -> Controller { Controller(activity: activity) }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        let activity: NavigationPageActivity
        private weak var knownHost: UIViewController?
        private weak var knownNavigation: UINavigationController?
        private var transitionID = 0

        init(activity: NavigationPageActivity) {
            self.activity = activity
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func loadView() { view = UIView(); view.isUserInteractionEnabled = false }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            transitionID += 1
            if let nav = navigationController {
                knownNavigation = nav
                knownHost = navigationHost(in: nav) ?? knownHost
            }
            restoreHost()
            activity.setActive(true)
            diagnose("willAppear")
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            transitionID += 1
            let id = transitionID
            activity.setActive(false)
            diagnose("willDisappear")
            guard let nav = navigationController ?? knownNavigation,
                  let transition = transitionCoordinator ?? nav.transitionCoordinator,
                  let host = navigationHost(in: nav) ?? knownHost,
                  transition.viewController(forKey: .from) === host else { return }

            // The gesture belongs to UIKit's navigation container. Wait until its finger
            // interaction ends before excluding the outgoing host from new hit tests.
            // Cancellation restores that same page, rather than rebuilding the source.
            transition.notifyWhenInteractionChanges { [weak self, weak host] context in
                guard let self, transitionID == id else { return }
                if context.isCancelled {
                    restoreHost()
                    activity.setActive(true)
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

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            restoreHost()
            activity.setActive(true)
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            activity.setActive(false)
            if let host = knownHost, let nav = knownNavigation, nav.topViewController !== host {
                excludeHost(host)
            }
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
    func navigationPageInteractionBoundary() -> some View {
        #if os(iOS)
        modifier(NavigationPageInteraction())
        #else
        self
        #endif
    }
}
