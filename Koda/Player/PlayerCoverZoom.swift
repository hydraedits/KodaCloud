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
    /// The bar the thumbnail sits in, which the card grows out of.
    fileprivate static var bar: CGRect = .zero

    private static weak var arriving: UIViewControllerTransitionCoordinator?
    private static weak var stack: UINavigationController?
    private static var arrivalTime: CFTimeInterval = 0

    static func noteArrival(_ transition: UIViewControllerTransitionCoordinator, in nav: UINavigationController) {
        guard arriving !== transition else { return }
        arriving = transition
        stack = nav
        arrivalTime = CACurrentMediaTime()
    }

    // UIKit keeps a navigation coordinator for the long spring tail. Wait
    // only for the visible expansion, and never hold up a settled page.
    static func whenReady(_ present: @escaping @MainActor () -> Void) {
        let remaining = 0.24 - (CACurrentMediaTime() - arrivalTime)
        guard remaining > 0, let transition = arriving, let nav = stack,
              let window = thumbnail?.window, nav.viewIfLoaded?.window === window,
              nav.transitionCoordinator === transition, !transition.isInteractive,
              !transition.isCancelled, let destination = transition.viewController(forKey: .to),
              destination === nav.topViewController
        else { present(); return }
        Task { @MainActor [weak nav, weak window] in
            try? await Task.sleep(for: .seconds(remaining))
            guard let window, let nav, nav.viewIfLoaded?.window === window,
                  thumbnail?.window === window, !transition.isCancelled, !transition.isInteractive,
                  destination === nav.topViewController,
                  nav.presentedViewController == nil else { return }
            present()
        }
    }

    static func rememberThumbnail(_ flight: PlayerArtworkFlight, artwork: URL?) {
        flight.releaseFrame = nil
        flight.artwork = artwork
        sourceWindow = thumbnail?.window
        guard let thumbnail, let window = sourceWindow else { return }
        // A tap can land while Home is still zooming into an album. A still of
        // that transition freezes its presentation and then reveals the finished
        // page in one frame. Check before presenting, while the coordinator still
        // belongs to the navigation stack rather than to Now Playing.
        flight.keepTabsLive = window.rootViewController.map(hasActivePush) ?? false
        sourceBounds = window.bounds
        origin = thumbnail.convert(thumbnail.bounds, to: window)
        bar = origin
        var next = thumbnail.superview
        while let outer = next, outer !== window {
            let frame = outer.convert(outer.bounds, to: window)
            // Past the bar come the views that fill the screen.
            guard frame.height <= 80, frame.width < window.bounds.width else { break }
            bar = bar.union(frame)
            next = outer.superview
        }
    }

    private static func hasActivePush(_ controller: UIViewController) -> Bool {
        if let navigation = controller as? UINavigationController, navigation.transitionCoordinator != nil {
            return true
        }
        if let tabs = controller as? UITabBarController {
            return tabs.selectedViewController.map(hasActivePush) ?? false
        }
        return controller.children.contains(where: hasActivePush)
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
            return controller.isBeingPresented ? openingRect(in: controller) ?? rect : rect
        }
        let zoom = UIViewController.Transition.zoom(options: options) { _ in thumbnail?.card }
        // SwiftUI may have chosen something other than a zoom, such as for Reduce Motion.
        guard type(of: given) == type(of: zoom) else { return }
        player.preferredTransition = zoom
        ours = zoom
    }

    /// The strip across the top of the page that the bar lines up with as the player opens. iOS
    /// matches the whole bar, not the thumbnail, to this rect.
    private static func openingRect(in player: UIViewController) -> CGRect? {
        guard let page = player.viewIfLoaded?.bounds, bar.width > origin.width else { return nil }
        return CGRect(x: 0, y: 0, width: page.width, height: bar.height * page.width / bar.width)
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
    @ObservationIgnored fileprivate var releaseFrame: CGRect?
    @ObservationIgnored private var flightID = 0
    @ObservationIgnored private var movingImage: UIView?
    @ObservationIgnored private var draggedPage: UIView?

    /// Moves the cover with the card while the player opens.
    @ObservationIgnored private var follower: UIUpdateLink?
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

    /// A still of the tabs, shown in their place while the card grows over them.
    @ObservationIgnored fileprivate var keepTabsLive = false
    @ObservationIgnored private var still: UIView?
    @ObservationIgnored private weak var restingTabs: UIView?

    private func stopFollowing() {
        follower?.isEnabled = false
        follower = nil
        wakeTabs()
    }

    /// The card is glass over everything behind it, so each frame of the opening drew the whole
    /// page and its own glass bars again underneath. That was more than an iPhone 14 Pro Max could
    /// do at 120 Hz: the display showed about 33 of 80 frames late, against 0 to 5 over a still.
    /// The app's own clocks ran on time throughout, so only the display's times show it (#77).
    private func restTabs(in window: UIWindow) {
        guard still == nil, let tabs = window.rootViewController?.viewIfLoaded, tabs.superview != nil,
              tabs.alpha == 1, let picture = tabs.snapshotView(afterScreenUpdates: false) else { return }
        picture.isUserInteractionEnabled = false
        picture.accessibilityElementsHidden = true
        picture.frame = tabs.frame
        UIView.performWithoutAnimation {
            tabs.superview?.insertSubview(picture, aboveSubview: tabs)
            tabs.alpha = 0
        }
        still = picture
        restingTabs = tabs
    }

    private func wakeTabs() {
        guard let picture = still else { return }
        UIView.performWithoutAnimation {
            restingTabs?.alpha = 1
            picture.removeFromSuperview()
        }
        still = nil
        restingTabs = nil
    }

    private func stop() {
        stopLooking()
        stopFollowing()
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
        // A caught opening may have reparented the cover to the scaled
        // viewport. Its local frame is no longer a window rectangle.
        let interrupted = releaseFrame ?? movingImage.flatMap { image -> CGRect? in
            guard let layer = image.layer.presentation(), let base = window.layer.presentation() else {
                return image.convert(image.bounds, to: window)
            }
            return layer.convert(layer.bounds, to: base)
        }
        releaseFrame = nil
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
        let shadow: Float = compact ? 0.25 : 0.35
        func show() {
            movingImage = moving
            window.addSubview(moving)
            isMoving = true
        }
        // Opening: iOS moves the card itself, a frame at a time, on a spring it doesn't share. The
        // cover is placed from the card's own progress just before each frame is drawn, as in
        // Music, where it never leaves its place in the card. On a curve of its own the cover
        // started late at the foot of the card and then rushed to catch it up.
        func open(from frame: CGRect) {
            flightID += 1
            let barTop = PlayerCoverZoom.bar.minY
            weak var card: CALayer?
            var isGrowing = false
            var framesWaited = 0
            var leftAlone: CFTimeInterval?
            func place(_ progress: CGFloat) {
                func between(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * progress }
                let scale = between(frame.width, large.width) / large.width
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                moving.center = CGPoint(x: between(frame.midX, large.midX), y: between(frame.midY, large.midY))
                moving.transform = CGAffineTransform(scaleX: scale, y: scale)
                moving.layer.shadowOpacity = shadow * Float(min(max(progress, 0), 1))
                // The radius is inside the scaled view: keep the corner as seen between the two.
                picture.layer.cornerRadius = max(between(thumbRadius, radius), 0) / scale
                CATransaction.commit()
            }
            place(0)
            show()
            let link = UIUpdateLink(view: moving)
            link.addAction(to: .beforeCATransactionCommit) { [weak self, weak window, weak coordinator, weak view] _, _ in
                MainActor.assumeIsolated {
                    guard let self, self.movingImage === moving, let window else { return }
                    // The user can catch a presentation still settling on its spring.
                    // Its vertical progress no longer describes a sideways drag.
                    // Hand the picture to the viewport so it inherits both axes
                    // and the scale, with no display-link lag on direction changes.
                    if coordinator?.isInteractive == true {
                        self.wakeTabs()
                        if let view, let host = Self.dragHost(for: view, in: window) {
                            self.stopFollowing()
                            UIView.performWithoutAnimation {
                                moving.transform = .identity
                                moving.frame = target
                                moving.layer.shadowOpacity = shadow
                                picture.layer.cornerRadius = radius
                                host.addSubview(moving)
                            }
                        }
                        return
                    }
                    if card == nil, leftAlone == nil { card = Self.growingCard(in: window) }
                    if let shown = card?.presentation(), let base = window.layer.presentation() {
                        // A frame after the card first moves, when the bar has left the tabs for it.
                        if isGrowing && !self.keepTabsLive { self.restTabs(in: window) }
                        isGrowing = true
                        // Past 1 for a moment as the spring settles, as the card is.
                        place(max(1 - shown.convert(shown.bounds, to: base).minY / barTop, 0))
                    } else if let leftAlone {
                        let time = (CACurrentMediaTime() - leftAlone) * 14
                        place(1 - (1 + time) * exp(-time))
                    } else if !isGrowing {
                        // No card to follow: arrive on much the same spring regardless. Counted in
                        // frames, as building the player can hold up the first one, and a cover
                        // that set off by the clock then jumped back to the card.
                        framesWaited += 1
                        if framesWaited > 24 { leftAlone = CACurrentMediaTime() }
                    }
                }
            }
            link.requiresContinuousUpdates = true
            link.preferredFrameRateRange = .init(minimum: 80, maximum: 120, preferred: 120)
            link.isEnabled = true
            follower = link
        }
        // Closing: one render-server timeline for the entire trip. Set the final model state once.
        // Neither SwiftUI layout nor the system zoom's remaining time should advance the cover a
        // second time.
        func close(from frame: CGRect) {
            flightID += 1
            let id = flightID
            stopFollowing()
            let startScale = frame.width / large.width
            let endScale = small.width / large.width
            let endRadius = thumbRadius / endScale
            func animate(_ layer: CALayer, _ key: String, from: Any, to: Any) {
                let animation = CABasicAnimation(keyPath: key)
                animation.fromValue = from
                animation.toValue = to
                animation.duration = 0.38
                animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 0.04, 0.20, 1)
                animation.preferredFrameRateRange = .init(minimum: 80, maximum: 120, preferred: 120)
                layer.add(animation, forKey: key)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            moving.center = CGPoint(x: small.midX, y: small.midY)
            moving.transform = CGAffineTransform(scaleX: endScale, y: endScale)
            moving.layer.shadowOpacity = 0
            picture.layer.cornerRadius = endRadius
            show()
            CATransaction.setCompletionBlock { [weak self, weak moving] in
                MainActor.assumeIsolated {
                    guard let self, self.flightID == id, let moving, self.movingImage === moving else { return }
                    self.stop()
                }
            }
            animate(moving.layer, "position", from: CGPoint(x: frame.midX, y: frame.midY), to: moving.center)
            animate(moving.layer, "transform.scale", from: startScale, to: endScale)
            animate(moving.layer, "shadowOpacity", from: shadow, to: 0)
            animate(picture.layer, "cornerRadius", from: radius, to: endRadius)
            CATransaction.commit()
        }
        if opening {
            open(from: interrupted ?? small)
        } else if !coordinator.isInteractive {
            close(from: interrupted ?? large)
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
            // A very short interruption can end before the first interactive
            // display tick. Never let the opening follower move the cover again.
            self.stopFollowing()
            // A quick release can beat the display link or the new page's
            // first frame. Always finish a committed return with the cover.
            // Sample the native viewport only once, never while dragging.
            var frame = interrupted ?? large
            if let base = window.layer.presentation() {
                let live = self.draggedPage === clip ? page?.layer.presentation() : nil
                if moving.superview != nil, let layer = moving.layer.presentation() {
                    frame = layer.convert(layer.bounds, to: base)
                } else if let layer = live ?? Self.dragHost(for: view, in: window)?.layer.presentation() {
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
            close(from: frame)
        }
        let beganInteractive = coordinator.isInteractive
        coordinator.notifyWhenInteractionChanges(release)
        // The card can still be settling by a few points. Reveal the live cover once it is still.
        let openingID = flightID
        let registered = coordinator.animate(alongsideTransition: { _ in }) { [weak self, weak coordinator] context in
            guard let self, self.lastCoordinator === coordinator else { return }
            self.stopLooking()
            if beganInteractive || (opening && context.isCancelled) { release(context) }
            if !released && self.draggedPage === clip { self.stop() }
            if opening && self.flightID == openingID { self.stop() }
        }
        if !registered && opening && flightID == openingID { stop() }
    }

    /// The card the player is growing in: the outermost layer over the tabs that already fills the
    /// window in the model but is still being drawn smaller. The player's own view is no guide, as
    /// iOS shows a copy of it in the card. Nil until the card first moves.
    private static func growingCard(in window: UIWindow) -> CALayer? {
        guard let base = window.layer.presentation() else { return nil }
        let tabs = window.rootViewController?.viewIfLoaded?.layer
        func find(_ layer: CALayer, depth: Int) -> CALayer? {
            guard layer !== tabs, !layer.isHidden, depth < 10 else { return nil }
            if layer.bounds.size == window.bounds.size, let shown = layer.presentation() {
                let frame = shown.convert(shown.bounds, to: base)
                if frame.minY > 0.5, frame.height < window.bounds.height - 0.5 { return layer }
            }
            for child in layer.sublayers ?? [] {
                if let card = find(child, depth: depth + 1) { return card }
            }
            return nil
        }
        return find(window.layer, depth: 0)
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

    // UIKit's zoom can reject a diagonal pull before it even calls
    // interactiveDismissShouldBegin. Let the system pans decide first.
    // Only rescue a missed pull over the large artwork, never the sliders,
    // the queue, lyrics, or the mini-player's horizontal skip gesture.
    private final class ArtworkPan: NSObject, UIGestureRecognizerDelegate {
        private weak var player: UIViewController?
        private weak var card: UIView?
        private var anchor = CGPoint.zero
        private var originalRadius: CGFloat = 0
        private var clipped = false

        func install(on player: UIViewController) {
            guard self.player !== player, let view = player.viewIfLoaded else { return }
            self.player = player
            let pan = UIPanGestureRecognizer(target: self, action: #selector(drag))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            for system in view.gestureRecognizers ?? [] where system is UIPanGestureRecognizer {
                pan.require(toFail: system)
            }
            view.addGestureRecognizer(pan)
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let player, player.transitionCoordinator == nil, !UIAccessibility.isReduceMotionEnabled,
                  let view = player.viewIfLoaded, let pan = recognizer as? UIPanGestureRecognizer,
                  let target = PlayerCoverZoom.coverRect(in: player), target.width > 90 else { return false }
            let velocity = pan.velocity(in: view)
            let point = pan.location(in: view)
            let travel = pan.translation(in: view)
            let start = CGPoint(x: point.x - travel.x, y: point.y - travel.y)
            // A pull may start sideways and turn down without a second touch.
            return target.contains(start) && velocity.y >= -abs(velocity.x) * 0.25
        }

        @objc private func drag(_ pan: UIPanGestureRecognizer) {
            guard let player, let window = pan.view?.window else { return }
            if pan.state == .began {
                guard player.transitionCoordinator == nil, let card = player.presentationController?.containerView,
                      card !== window, card.transform.isIdentity else { return }
                let point = pan.location(in: card)
                let travel = pan.translation(in: card)
                anchor = CGPoint(x: point.x - travel.x - card.bounds.midX, y: point.y - travel.y - card.bounds.midY)
                self.card = card
                clipped = card.clipsToBounds
                originalRadius = card.layer.cornerRadius
                card.clipsToBounds = true
            }
            guard let card, card.bounds.height > 0 else { return }
            let delta = pan.translation(in: window)
            let height = card.bounds.height
            if pan.state == .began || pan.state == .changed {
                let down = max(0, delta.y)
                let scale = 1 - min(0.33, down / height * 0.62)
                card.transform = CGAffineTransform(translationX: delta.x * 0.65 + anchor.x * (1 - scale),
                                                   y: down + anchor.y * (1 - scale))
                    .scaledBy(x: scale, y: scale)
                card.layer.cornerRadius = max(originalRadius, min(50, down))
                return
            }
            self.card = nil
            let velocity = pan.velocity(in: window).y
            let commit = pan.state == .ended && delta.y > 12 && delta.y + velocity * 0.17 > height * 0.25
            if commit {
                // UIKit asks for the alignment rect after the container's model
                // transform resets. Save where the finger actually left the art.
                if let target = PlayerCoverZoom.coverRect(in: player), let view = player.viewIfLoaded {
                    let shown = view.layer.presentation()
                    let base = window.layer.presentation()
                    PlayerCoverZoom.cover?.flight?.releaseFrame = if let shown, let base {
                        shown.convert(target, to: base)
                    } else {
                        view.convert(target, to: window)
                    }
                }
                player.dismiss(animated: true)
            }
            let clipped = self.clipped
            UIView.animate(withDuration: commit ? 0.38 : 0.3, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
                card.transform = .identity
                card.layer.cornerRadius = self.originalRadius
            } completion: { finished in
                if finished { card.clipsToBounds = clipped }
            }
        }
    }

    final class Controller: UIViewController {
        private let artworkPan = ArtworkPan()

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            var host: UIViewController = self
            while let parent = host.parent { host = parent }
            if host.presentingViewController != nil { artworkPan.install(on: host) }
        }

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
