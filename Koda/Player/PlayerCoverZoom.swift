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
    @ObservationIgnored private var flightID = 0
    @ObservationIgnored private var waitingForZoom = false
    @ObservationIgnored private var coverFinished = false
    @ObservationIgnored private var movingImage: UIView?
    @ObservationIgnored private var draggedPage: UIView?

    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var attachCover: (() -> Void)?
    @ObservationIgnored private weak var lastCoordinator: AnyObject?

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
        // One render-server timeline for the entire trip. Set the final
        // model state once. Neither SwiftUI layout nor the system zoom's
        // remaining time should advance the cover a second time.
        func travel(from frame: CGRect, returning: Bool) {
            flightID += 1
            let id = flightID
            waitingForZoom = !returning
            coverFinished = false
            let end = returning ? small : large
            let startScale = frame.width / large.width
            let endScale = end.width / large.width
            let startRadius = returning ? radius : thumbRadius / startScale
            let endRadius = returning ? thumbRadius / endScale : radius
            let shadow: Float = compact ? 0.25 : 0.35
            let duration = 0.38
            // Start at rest when opening. A steep initial slope on
            // enlargement used to spend a quarter of the trip in 33 ms,
            // making even a steady display cadence look like a jump.
            let timing = returning
                ? CAMediaTimingFunction(controlPoints: 0.23, 0.04, 0.20, 1)
                : CAMediaTimingFunction(controlPoints: 0.19, 0, 0.19, 1)
            func animate(_ layer: CALayer, _ key: String, from: Any, to: Any) {
                let animation: CAPropertyAnimation
                if !returning && key == "cornerRadius" {
                    // The radius lives inside the scaling view. Interpolating
                    // its unscaled endpoints alone rounds the cover too far
                    // halfway through, then squares it off again as it lands.
                    let corners = CAKeyframeAnimation(keyPath: key)
                    corners.values = (0...48).map { index -> CGFloat in
                        let progress = CGFloat(index) / 48
                        let scale = startScale + (endScale - startScale) * progress
                        let visible = startRadius * startScale + (endRadius * endScale - startRadius * startScale) * progress
                        return visible / scale
                    }
                    animation = corners
                } else {
                    let basic = CABasicAnimation(keyPath: key)
                    basic.fromValue = from
                    basic.toValue = to
                    animation = basic
                }
                animation.duration = duration
                animation.timingFunction = timing
                animation.preferredFrameRateRange = .init(minimum: 80, maximum: 120, preferred: 120)
                layer.add(animation, forKey: key)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            moving.center = CGPoint(x: end.midX, y: end.midY)
            moving.transform = CGAffineTransform(scaleX: endScale, y: endScale)
            moving.layer.shadowOpacity = returning ? 0 : shadow
            picture.layer.cornerRadius = endRadius
            movingImage = moving
            window.addSubview(moving)
            isMoving = true
            CATransaction.setCompletionBlock { [weak self, weak moving] in
                MainActor.assumeIsolated {
                    guard let self, self.flightID == id, let moving, self.movingImage === moving else { return }
                    self.coverFinished = true
                    if !self.waitingForZoom { self.stop() }
                }
            }
            animate(moving.layer, "position", from: CGPoint(x: frame.midX, y: frame.midY), to: moving.center)
            animate(moving.layer, "transform.scale", from: startScale, to: endScale)
            animate(moving.layer, "shadowOpacity", from: returning ? shadow : 0, to: moving.layer.shadowOpacity)
            animate(picture.layer, "cornerRadius", from: startRadius, to: endRadius)
            CATransaction.commit()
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
                        // Keep even a partly offscreen origin at release.
                        // Clamping it to the screen made the first frame leap.
                        frame = displayed
                    }
                }
            }
            self.draggedPage?.removeFromSuperview()
            self.draggedPage = nil
            self.movingImage?.removeFromSuperview()
            moving.layer.removeAllAnimations()
            picture.layer.removeAllAnimations()
            travel(from: frame, returning: true)
        }
        let beganInteractive = coordinator.isInteractive
        coordinator.notifyWhenInteractionChanges(release)
        // UIKit may still be moving the live cover by a few points at
        // the end of our zoom. Reveal it only after both have settled.
        let openingID = flightID
        let registered = coordinator.animate(alongsideTransition: { _ in }) { [weak self, weak coordinator] context in
            guard let self, self.lastCoordinator === coordinator else { return }
            self.stopLooking()
            if beganInteractive || (opening && context.isCancelled) { release(context) }
            if !released && self.draggedPage === clip { self.stop() }
            if opening && self.flightID == openingID {
                self.waitingForZoom = false
                if self.coverFinished { self.stop() }
            }
        }
        if !registered && opening && flightID == openingID { waitingForZoom = false }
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
