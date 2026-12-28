import SwiftUI

#if os(iOS)
import UIKit

/// Now Playing's own window, over the app's (#77).
///
/// Presented from the tabs, the player shared a window with whatever page was still opening,
/// closing or sliding there, and iOS ended that motion on the spot to present over it: an album
/// jumped to full size the moment the mini-player was tapped. Here the presentation has nothing
/// to do with the pages, which carry on underneath as they do in Music.
///
/// The zoom is still UIKit's, out of the mini-player in the window below.
@MainActor @Observable
final class PlayerWindow {
    /// A view outside the app's scene isn't told of it, and the moving covers pause by it.
    var scenePhase = ScenePhase.active
    @ObservationIgnored private var window: Window?
    @ObservationIgnored private var isOpen = false

    /// Lets touches through to the page once the player is out of sight, while its card is still landing.
    private final class Window: UIWindow {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            if let player = rootViewController?.presentedViewController, !player.isBeingDismissed,
               player.presentationController?.containerView?.isHidden != true {
                return super.hitTest(point, with: event)
            }
            // Not on the mini-player itself, which the card is still standing in for: iOS stretches
            // its pill under a finger, and the card would stay where it was (#77).
            guard PlayerCoverZoom.landing(in: self)?.bar.contains(point) == true else { return nil }
            return rootViewController?.view
        }
    }

    func open(_ flight: PlayerArtworkFlight, content: some View) {
        guard !isOpen, let below = PlayerCoverZoom.sourceWindow, let scene = below.windowScene else { return }
        let window = Window(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        // The app's own appearance, which may not be the phone's.
        window.overrideUserInterfaceStyle = below.traitCollection.userInterfaceStyle
        let root = UIViewController()
        root.view.backgroundColor = .clear
        window.rootViewController = root
        self.window = window
        isOpen = true

        let player = UIHostingController(rootView: Content(layer: self, content: content))
        player.modalPresentationStyle = .fullScreen
        // A sheet over it may ask for a name; the player stays as it is behind the keyboard.
        player.safeAreaRegions = .container
        player.preferredTransition = UIAccessibility.isReduceMotionEnabled ? .crossDissolve : PlayerCoverZoom.zoom()
        player.loadViewIfNeeded()
        // Before it opens, so that a finger can take the card as soon as it arrives.
        flight.install(on: player)
        // Laid out before it is the key window, whose safe area the pages' headers measure.
        window.isHidden = false
        window.layoutIfNeeded()
        window.makeKey()
        root.present(player, animated: true)
        below.accessibilityElementsHidden = true
    }

    /// Takes the player away. Its card has closed by itself already, unless something was over it.
    func close(animated: Bool) {
        guard isOpen, let root = window?.rootViewController else { return }
        isOpen = false
        let below = PlayerCoverZoom.sourceWindow
        below?.accessibilityElementsHidden = false
        below?.makeKey()
        root.dismiss(animated: animated) { [weak self] in
            guard animated else { return }
            self?.hide()
        }
    }

    /// Once the card has landed, or straight away with no card.
    func hide() {
        guard !isOpen else { return }
        window?.isHidden = true
        window = nil
    }

    private struct Content<Player: View>: View {
        let layer: PlayerWindow
        let content: Player

        var body: some View { content.environment(\.scenePhase, layer.scenePhase) }
    }
}
#endif
