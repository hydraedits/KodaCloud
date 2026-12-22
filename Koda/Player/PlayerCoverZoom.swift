import SwiftUI
import KodaCore

#if os(iOS)
import UIKit

/// Lines the mini-player's zoom up on the covers, so its thumbnail grows into Now Playing's cover
/// and shrinks back into it, as in Music (#77).
///
/// SwiftUI's `navigationTransition(.zoom)` fits the source to the whole player, so the player
/// grew out of the mini-player as one block and the two covers never met. UIKit's zoom can be
/// told which part of the player its source lines up with, as `CoverZoom` does for albums, but
/// SwiftUI has no way to pass that on: the player sets UIKit's zoom itself, over SwiftUI's.
@MainActor
enum PlayerCoverZoom {
    // Measure before UIKit lifts the bar. Its inline and regular placements differ.
    fileprivate static weak var sourceWindow: UIWindow?
    fileprivate static var sourceBounds: CGRect = .zero
    fileprivate static var origin: CGRect = .zero

    static func rememberThumbnail() {
        sourceWindow = thumbnail?.window
        guard let thumbnail, let window = sourceWindow else { return }
        sourceBounds = window.bounds
        origin = thumbnail.convert(thumbnail.bounds, to: window)
    }

    fileprivate static weak var thumbnail: PlayerZoomMarker?
    fileprivate static weak var cover: PlayerZoomMarker?
    /// The zoom set last, so SwiftUI's own is replaced once, not on every update.
    private static weak var ours: UIViewController.Transition?

    /// Call with the presented player once SwiftUI has given it its zoom.
    static func lineUp(_ player: UIViewController) {
        guard let given = player.preferredTransition, given !== ours else { return }
        let options = UIViewController.Transition.ZoomOptions()
        options.alignmentRectProvider = { context in
            let controller = context.zoomedViewController
            guard let rect = coverRect(in: controller) else { return nil }
            cover?.flight?.prepare(controller, target: rect)
            return rect
        }
        let zoom = UIViewController.Transition.zoom(options: options) { _ in thumbnail?.card }
        // SwiftUI may have chosen something other than a zoom, such as for Reduce Motion.
        guard type(of: given) == type(of: zoom) else { return }
        player.preferredTransition = zoom
        ours = zoom
    }

    /// The cover as drawn: paused, the big cover is shown smaller than its place.
    fileprivate static func coverRect(in player: UIViewController) -> CGRect? {
        guard let view = player.viewIfLoaded, let cover, cover.window != nil,
              cover.isDescendant(of: view), cover.bounds.height > 0 else { return nil }
        let rect = cover.convert(cover.bounds, to: view)
        let inset = (1 - cover.scale) / 2
        return rect.insetBy(dx: rect.width * inset, dy: rect.height * inset)
    }
}

/// UIKit fades and crops the presented controller before it reaches the source.
/// Keep one unfaded image above the transition during the trip between covers.
@MainActor @Observable
final class PlayerArtworkFlight {
    private(set) var isMoving = false
    @ObservationIgnored var artwork: URL? {
        didSet {
            if oldValue != artwork { stop() }
        }
    }
    @ObservationIgnored private var movingImage: UIImageView?

    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private weak var viewport: CALayer?
    @ObservationIgnored private var updateFrame: (() -> Void)?
    @ObservationIgnored private weak var lastCoordinator: AnyObject?

    @objc private func follow() { updateFrame?() }

    private func stopFollowing() {
        displayLink?.invalidate()
        displayLink = nil
        updateFrame = nil
        viewport = nil
    }

    private func stop() {
        stopFollowing()
        movingImage?.removeFromSuperview()
        movingImage = nil
        isMoving = false
    }

    fileprivate func prepare(_ player: UIViewController, target: CGRect) {
        guard !UIAccessibility.isReduceMotionEnabled, let artwork,
              let image = ImagePipeline.shared.cachedAtAnySize(artwork),
              let coordinator = player.transitionCoordinator, let view = player.viewIfLoaded,
              let window = view.window, window === PlayerCoverZoom.sourceWindow,
              window.bounds == PlayerCoverZoom.sourceBounds, lastCoordinator !== coordinator else { return }
        let opening = coordinator.viewController(forKey: .to) === player
        guard opening || coordinator.viewController(forKey: .from) === player else { return }
        let small = PlayerCoverZoom.origin
        let large = view.convert(target, to: window)
        guard small.width > 0, large.width > small.width, window.bounds.intersects(small) else { return }
        lastCoordinator = coordinator
        stop()
        let moving = UIImageView(image: image)
        moving.isUserInteractionEnabled = false
        moving.isAccessibilityElement = false
        moving.contentMode = .scaleAspectFill
        moving.clipsToBounds = true
        if ArtworkView.isLetterboxed(image, url: artwork) {
            moving.layer.contentsRect = CGRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75)
        }
        moving.layer.cornerCurve = .continuous
        let radius: CGFloat = target.width < 90 ? 8 : 18 * (PlayerCoverZoom.cover?.scale ?? 1)
        let thumbRadius = (small.width * 0.23).rounded()
        func place(_ frame: CGRect) {
            UIView.performWithoutAnimation {
                moving.frame = frame
                moving.layer.cornerRadius = opening ? thumbRadius : radius * frame.width / large.width
                if moving.superview == nil {
                    movingImage = moving
                    window.addSubview(moving)
                    isMoving = true
                }
            }
        }
        func settle(expanded: Bool) {
            UIView.animate(springDuration: 0.42, bounce: 0, initialSpringVelocity: 0, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                moving.frame = expanded ? large : small
                moving.layer.cornerRadius = expanded ? radius : thumbRadius
            } completion: { [weak self] _ in
                moving.removeFromSuperview()
                guard self?.movingImage === moving else { return }
                self?.stop()
            }
        }
        guard coordinator.isInteractive, !opening else {
            place(opening ? small : large)
            settle(expanded: opening)
            return
        }
        // The native crop can change while a finger is stationary. Keep the picture
        // pinned to the top of the moving player, even during that change.
        updateFrame = { [weak self] in
            guard let self, let rect = self.draggedCover(target, in: view, window: window) else { return }
            place(rect)
        }
        let link = CADisplayLink(target: self, selector: #selector(follow))
        displayLink = link
        link.add(to: .main, forMode: .common)
        coordinator.notifyWhenInteractionChanges { [weak self] context in
            guard let self, self.displayLink === link else { return }
            self.stopFollowing()
            if self.movingImage === moving { settle(expanded: context.isCancelled) }
        }
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            if self?.displayLink === link { self?.stop() }
        }
    }

    /// The controller's layer stays full size. UIKit moves a clipped copy above the tabs.
    /// Track the outer viewport's top edge and scale. Its inner full-height
    /// content can extend above the clip. If the system layout differs, keep its native zoom.
    private func draggedCover(_ target: CGRect, in view: UIView, window: UIWindow) -> CGRect? {
        guard let base = window.layer.presentation() else { return nil }
        let width = view.bounds.width
        if let live = viewport?.presentation(), live.superlayer != nil {
            let frame = live.convert(live.bounds, to: base)
            let scale = frame.width / width
            return target.applying(CGAffineTransform(scaleX: scale, y: scale))
                .offsetBy(dx: frame.minX, dy: frame.minY)
        }
        let root = window.rootViewController?.viewIfLoaded?.layer.presentation()
        func project(_ layer: CALayer) -> CGRect? {
            guard layer !== root, !layer.isHidden, layer.opacity > 0 else { return nil }
            let bounds = layer.bounds
            if bounds.width == width, bounds.height > 0 {
                let frame = layer.convert(bounds, to: base)
                let scale = frame.width / width
                if scale > 0, scale < 1, frame.minY > 0,
                   abs(scale - frame.height / bounds.height) < 0.001 {
                    viewport = layer.model()
                    return target.applying(CGAffineTransform(scaleX: scale, y: scale))
                        .offsetBy(dx: frame.minX, dy: frame.minY)
                }
            }
            for child in layer.sublayers ?? [] {
                if let rect = project(child) { return rect }
            }
            return nil
        }
        return project(base)
    }
}

/// Behind the mini-player's thumbnail or Now Playing's cover, for the zoom to find.
fileprivate final class PlayerZoomMarker: UIView {
    enum Role { case thumbnail, cover }
    let role: Role
    var scale: CGFloat = 1
    weak var flight: PlayerArtworkFlight?

    init(role: Role) {
        self.role = role
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        switch role {
        case .thumbnail: PlayerCoverZoom.thumbnail = self
        case .cover: PlayerCoverZoom.cover = self
        }
    }

    /// The view SwiftUI's own zoom source is drawn in, which UIKit hides while it moves the
    /// thumbnail: the outermost one of the same size placed by its centre (see `CoverZoom`).
    var card: UIView {
        var card: UIView = self, view: UIView = self
        while let outer = view.superview, outer.bounds.size == bounds.size {
            if outer.layer.anchorPoint == CGPoint(x: 0.5, y: 0.5) { card = outer }
            view = outer
        }
        return card
    }
}

private struct PlayerZoomMarkerView: UIViewRepresentable {
    let role: PlayerZoomMarker.Role
    var scale: CGFloat = 1
    var flight: PlayerArtworkFlight?

    func makeUIView(context: Context) -> PlayerZoomMarker { PlayerZoomMarker(role: role) }
    func updateUIView(_ marker: PlayerZoomMarker, context: Context) {
        marker.scale = scale
        marker.flight = flight
    }
}

/// Inside the presented player: lines its zoom up as SwiftUI builds it, before it opens.
struct PlayerZoomLineUp: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.lineUp() }

    final class Controller: UIViewController {
        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func willMove(toParent parent: UIViewController?) {
            super.willMove(toParent: parent)
            lineUp(from: parent)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            var host: UIViewController = self
            while let next = host.parent { host = next }
            if host.isBeingDismissed, let rect = PlayerCoverZoom.coverRect(in: host) {
                PlayerCoverZoom.cover?.flight?.prepare(host, target: rect)
            }
        }

        func lineUp(from start: UIViewController? = nil) {
            guard var top = start ?? parent else { return }
            while let outer = top.parent { top = outer }
            PlayerCoverZoom.lineUp(top)
        }
    }
}
#else
@MainActor final class PlayerArtworkFlight {
    let isMoving = false
}
#endif

extension View {
    /// The mini-player's thumbnail, which Now Playing zooms out of and back into.
    func playerZoomThumbnail(in namespace: Namespace.ID) -> some View {
        #if os(iOS)
        background { PlayerZoomMarkerView(role: .thumbnail).allowsHitTesting(false).accessibilityHidden(true) }
            .matchedTransitionSource(id: "player", in: namespace)
        #else
        self
        #endif
    }

    /// Now Playing's cover, which the thumbnail turns into. `scale` is how much smaller than
    /// its place the cover is drawn.
    func playerZoomCover(scale: CGFloat, flight: PlayerArtworkFlight) -> some View {
        #if os(iOS)
        background { PlayerZoomMarkerView(role: .cover, scale: scale, flight: flight).allowsHitTesting(false).accessibilityHidden(true) }
        #else
        self
        #endif
    }
}
