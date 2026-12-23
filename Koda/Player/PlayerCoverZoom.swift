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

    static func rememberThumbnail(_ flight: PlayerArtworkFlight, artwork: URL?) {
        flight.artwork = artwork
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
            if oldValue != artwork {
                stop()
                retainedCover = nil
            }
            if let artwork, let image = ImagePipeline.shared.cachedAtAnySize(artwork) {
                retainedCover = image
            }
        }
    }
    // Keep one picture for the lifetime of this selection. The image cache
    // can evict a large cover while the player or its queue is on screen.
    @ObservationIgnored private var retainedCover: UIImage?
    @ObservationIgnored private var animator: UIViewPropertyAnimator?
    @ObservationIgnored private var movingImage: UIView?
    @ObservationIgnored private var draggedPage: UIView?

    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var attachCover: (() -> Void)?
    @ObservationIgnored private weak var lastCoordinator: AnyObject?

    // Start on touch-up. Creating the full-screen SwiftUI hierarchy can take
    // several frames. Give Core Animation the cover before doing that work.
    @ObservationIgnored private var pendingOpen: (() -> Void)?

    func open(_ present: @escaping () -> Void) {
        guard pendingOpen == nil else { return }
        let small = PlayerCoverZoom.origin
        guard !UIAccessibility.isReduceMotionEnabled,
              let window = PlayerCoverZoom.sourceWindow, small.width > 0,
              window.bounds.intersects(small), let artwork, let image = retainedCover else {
            present()
            return
        }
        let start = movingImage?.layer.presentation()?.frame ?? small
        stop()
        let lift = Self.picture(image, artwork: artwork)
        lift.isUserInteractionEnabled = false
        lift.accessibilityElementsHidden = true
        UIView.performWithoutAnimation {
            lift.frame = start
            lift.layer.cornerRadius = (small.width * 0.23).rounded()
            window.addSubview(lift)
            movingImage = lift
            isMoving = true
        }
        // Aim through the whole trip so even a slow first layout cannot
        // strand the picture halfway up. Hand off at its presentation frame
        // to the measured cover, including the pause scale and safe areas.
        let towards = CGPoint(x: window.bounds.midX, y: window.bounds.height * 0.32)
        let size = min(window.bounds.width - 48, window.bounds.height * 0.4) * 0.9
        UIView.animate(withDuration: 0.42, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            lift.center = towards
            lift.bounds.size = CGSize(width: size, height: size)
            lift.layer.cornerRadius = 16
        }
        pendingOpen = present
        let link = CADisplayLink(target: self, selector: #selector(presentPlayer(_:)))
        link.add(to: .main, forMode: .common)
    }

    @objc private func presentPlayer(_ link: CADisplayLink) {
        link.invalidate()
        let present = pendingOpen
        pendingOpen = nil
        let lift = movingImage
        present?()
        // A system interruption can prevent presentation entirely.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak lift] in
            guard let self, let lift, self.movingImage === lift else { return }
            self.stop()
        }
    }

    private static func picture(_ image: UIImage, artwork: URL) -> UIImageView {
        let picture = UIImageView(image: image)
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        if ArtworkView.isLetterboxed(image, url: artwork) {
            picture.layer.contentsRect = CGRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75)
        }
        picture.layer.cornerCurve = .continuous
        return picture
    }

    @objc private func tryAttach() { attachCover?() }

    private func stopLooking() {
        displayLink?.invalidate()
        displayLink = nil
        attachCover = nil
    }

    private func stop() {
        stopLooking()
        draggedPage?.removeFromSuperview()
        draggedPage = nil
        if animator?.state == .active { animator?.stopAnimation(true) }
        animator = nil
        movingImage?.removeFromSuperview()
        movingImage = nil
        isMoving = false
    }

    fileprivate func prepare(_ player: UIViewController, target: CGRect) {
        guard !UIAccessibility.isReduceMotionEnabled, let artwork,
              let image = ImagePipeline.shared.cachedAtAnySize(artwork) ?? retainedCover,
              let coordinator = player.transitionCoordinator, let view = player.viewIfLoaded,
              let window = view.window, window === PlayerCoverZoom.sourceWindow,
              window.bounds == PlayerCoverZoom.sourceBounds, lastCoordinator !== coordinator else { return }
        let opening = coordinator.viewController(forKey: .to) === player
        guard opening || coordinator.viewController(forKey: .from) === player else { return }
        let small = PlayerCoverZoom.origin
        let large = view.convert(target, to: window)
        guard small.width > 0, large.width > small.width, window.bounds.intersects(small) else { return }
        let interrupted = movingImage?.layer.presentation()?.frame
        lastCoordinator = coordinator
        stop()
        retainedCover = image
        let moving = UIView(frame: CGRect(origin: .zero, size: large.size))
        moving.isUserInteractionEnabled = false
        moving.accessibilityElementsHidden = true
        let picture = Self.picture(image, artwork: artwork)
        picture.frame = moving.bounds
        moving.addSubview(picture)
        let compact = target.width < 90
        let factor = PlayerCoverZoom.cover?.scale ?? 1
        let radius: CGFloat = compact ? 8 : 18 * factor
        // A known outline avoids offscreen alpha sampling while the image scales.
        moving.layer.shadowPath = UIBezierPath(roundedRect: moving.bounds, cornerRadius: radius).cgPath
        let thumbRadius = (small.width * 0.23).rounded()
        // Match floatingArtwork. The outer view casts the shadow while the image
        // clips its own corners. Scaling the pair keeps their proportions intact.
        moving.layer.shadowColor = UIColor.black.cgColor
        moving.layer.shadowRadius = (compact ? 8 : 30) * factor
        moving.layer.shadowOffset = CGSize(width: 0, height: (compact ? 4 : 18) * factor)
        func position(_ frame: CGRect, thumbnail: Bool) {
            let scale = frame.width / large.width
            moving.center = CGPoint(x: frame.midX, y: frame.midY)
            moving.transform = CGAffineTransform(scaleX: scale, y: scale)
            picture.layer.cornerRadius = thumbnail ? thumbRadius / scale : radius
            moving.layer.shadowOpacity = thumbnail ? 0 : (compact ? 0.25 : 0.35)
        }
        func travel(from frame: CGRect, returning: Bool) {
            UIView.performWithoutAnimation {
                position(frame, thumbnail: !returning)
                movingImage = moving
                window.addSubview(moving)
                isMoving = true
            }
            // UIKit can finish a high-velocity zoom in the very callback
            // that reports finger-up. Its remaining duration, clip and opacity
            // must never control the artwork's final trip to the bar.
            let destination = returning ? small : large
            let motion: UIViewPropertyAnimator
            if returning && frame.midY > window.bounds.midY {
                // At the bottom most of the visible trip is sideways. Spread
                // the shrink over that trip instead of snapping down to size.
                motion = UIViewPropertyAnimator(duration: 0.30,
                    controlPoint1: CGPoint(x: 0.22, y: 0.38),
                    controlPoint2: CGPoint(x: 0.24, y: 1), animations: nil)
            } else {
                motion = UIViewPropertyAnimator(duration: 0.42, dampingRatio: 1, animations: nil)
            }
            motion.addAnimations { position(destination, thumbnail: returning) }
            motion.isUserInteractionEnabled = true
            motion.addCompletion { [weak self] _ in
                moving.removeFromSuperview()
                guard self?.movingImage === moving else { return }
                self?.stop()
            }
            animator = motion
            motion.startAnimation()
        }
        if !coordinator.isInteractive {
            travel(from: interrupted ?? (opening ? small : large), returning: !opening)
        }
        guard opening || coordinator.isInteractive else { return }
        // A finger can catch the opening zoom. In that case UIKit cancels
        // the *presentation* instead of starting a dismissal coordinator.
        // Listen for both directions and keep a single authoritative release.
        // UIKit animates a clipped copy of the player. Pin one still of the
        // whole page to that viewport. The system moves it with the gesture, so
        // the artwork, its shadow and the controls share a single transform.
        let page = !opening && coordinator.isInteractive ? view.snapshotView(afterScreenUpdates: false) : nil
        page?.isUserInteractionEnabled = false
        page?.accessibilityElementsHidden = true
        let clip = UIView()
        clip.clipsToBounds = true
        clip.layer.cornerCurve = .continuous
        clip.isUserInteractionEnabled = false
        clip.accessibilityElementsHidden = true
        clip.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if let page { clip.addSubview(page) }
        attachCover = { [weak self] in
            guard let self, let page, let host = Self.dragHost(for: view, in: window) else { return }
            self.stopLooking()
            UIView.performWithoutAnimation {
                clip.frame = host.bounds
                // The system may draw the rounded edge inside the viewport rather
                // than masking its subviews. Keep the still inside the same outline.
                let radius = host.layer.cornerRadius
                clip.layer.cornerRadius = radius > 0 ? radius : min(view.safeAreaInsets.top, view.bounds.width / 8)
                page.frame = view.bounds
                host.addSubview(clip)
                self.draggedPage = clip
                self.isMoving = true
            }
        }
        if page != nil {
            let link = CADisplayLink(target: self, selector: #selector(tryAttach))
            displayLink = link
            link.add(to: .main, forMode: .common)
        }
        var released = false
        let release: (UIViewControllerTransitionCoordinatorContext) -> Void = { [weak self, weak coordinator] context in
            guard let self, self.lastCoordinator === coordinator, !context.isInteractive, !released else { return }
            self.stopLooking()
            guard context.isCancelled == opening else { return }
            released = true
            // A quick release can beat the display link or the new page's
            // first frame. Always finish a committed return with the cover.
            // Sample the native viewport only once, never while dragging.
            var frame = self.movingImage?.layer.presentation()?.frame ?? interrupted ?? large
            if let base = window.layer.presentation() {
                let live = self.draggedPage === clip ? page?.layer.presentation() : nil
                if let layer = live ?? Self.dragHost(for: view, in: window)?.layer.presentation() {
                    let displayed = layer.convert(target, to: base)
                    if displayed.width > small.width, displayed.width <= large.width + 1 {
                        frame = displayed
                        // A downward throw can carry the system's viewport off
                        // screen. Start at the last visible position, not below
                        // the display or back up at the full-size cover.
                        frame.origin.y = min(frame.minY, window.bounds.maxY - frame.height)
                    }
                }
            }
            self.stop()
            travel(from: frame, returning: true)
        }
        let beganInteractive = coordinator.isInteractive
        coordinator.notifyWhenInteractionChanges(release)
        coordinator.animate(alongsideTransition: nil) { [weak self, weak coordinator] context in
            guard let self, self.lastCoordinator === coordinator else { return }
            self.stopLooking()
            if beganInteractive || (opening && context.isCancelled) { release(context) }
            if !released && self.draggedPage === clip { self.stop() }
        }
    }

    /// The presented controller stays full size while UIKit moves a clipped copy.
    /// Only use the outer, uniformly scaled player above the stationary root.
    /// Keep the native artwork if that viewport is unavailable.
    private static func dragHost(for view: UIView, in window: UIWindow) -> UIView? {
        guard let base = window.layer.presentation() else { return nil }
        let width = view.bounds.width
        let root = window.rootViewController?.viewIfLoaded?.layer
        @MainActor func find(_ layer: CALayer) -> UIView? {
            let model = layer.model()
            guard model !== root, model !== view.layer, !layer.isHidden, layer.opacity > 0 else { return nil }
            let bounds = layer.bounds
            if bounds.width == width, bounds.height > 0, let host = model.delegate as? UIView,
               host.layer === model, host.window === window {
                let frame = layer.convert(bounds, to: base)
                let scale = frame.width / width
                if scale > 0, scale < 1, frame.minY > 0,
                   abs(scale - frame.height / bounds.height) < 0.001 {
                    return host
                }
            }
            for child in layer.sublayers ?? [] {
                if let host = find(child) { return host }
            }
            return nil
        }
        return find(base)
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

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            lineUp()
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
