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

    private static weak var navigation: UIViewControllerTransitionCoordinator?
    private static weak var stack: UINavigationController?
    private static var pendingOpen: UIUpdateLink?

    enum Motion { case opening, returning(CoverZoom?), slide }
    private static var motion = Motion.slide

    static func noteNavigation(_ transition: UIViewControllerTransitionCoordinator, in nav: UINavigationController, motion: Motion) {
        // Both pages report the same transition. On a pop the outgoing page
        // knows which cover to follow, even if the parent appeared first.
        if navigation === transition {
            if case .returning = motion { self.motion = motion }
            return
        }
        self.motion = motion
        navigation = transition
        stack = nav
        if let pendingOpen {
            pendingOpen.isEnabled = false
            self.pendingOpen = nil
            openingSince = nil
        }
    }

    // Presenting the player takes a still of the tabs and can force the
    // current navigation to its endpoint. Defer only an overlapping tap.
    // A replacement transition invalidates the request, as does cancelling
    // the gesture that was still in progress when the user tapped.
    static func whenReady(_ present: @escaping @MainActor () -> Void) {
        guard let transition = navigation, let nav = stack,
              let window = thumbnail?.window, nav.viewIfLoaded?.window === window,
              nav.transitionCoordinator === transition else { present(); return }
        let reversing = transition.isCancelled
        guard let destination = transition.viewController(forKey: reversing ? .from : .to),
              pendingOpen == nil else { return }
        openingSince = CACurrentMediaTime()
        let link = UIUpdateLink(view: window)
        pendingOpen = link
        let finish: @MainActor () -> Void = { [weak link, weak nav, weak window] in
            guard let link, pendingOpen === link else { return }
            link.isEnabled = false
            pendingOpen = nil
            openingSince = nil
            guard let window, let nav, nav.viewIfLoaded?.window === window,
                  thumbnail?.window === window, transition.isCancelled == reversing, !transition.isInteractive,
                  destination === nav.topViewController, nav.presentedViewController == nil else { return }
            present()
        }
        // UIKit completion also handles an absent or replaced zoom layer.
        guard transition.animate(alongsideTransition: nil, completion: { _ in finish() }) else {
            finish()
            return
        }
        // Standard slides run inside the stack. Zooms use a separate moving
        // layer whose spring can run long after the visible movement ends.
        guard !reversing else { return }
        let landing: CoverZoom?
        switch motion {
        case .slide, .returning(nil): return
        case .returning(let cover): landing = cover
        case .opening: landing = nil
        }
        weak var card: CALayer?
        var checkedPreviousFrame = false
        link.addAction(to: .beforeCATransactionCommit) { [weak window] _, _ in
            MainActor.assumeIsolated {
                guard let window, !transition.isCancelled else {
                    finish()
                    return
                }
                guard !transition.isInteractive else { return }
                if let landing {
                    guard let target = landing.returnTarget, target.window === window else { return }
                    let end = target.convert(target.bounds, to: window)
                    if card == nil { card = PlayerArtworkFlight.zoomCard(in: window, returningTo: end) }
                    guard let shown = card?.presentation(), let base = window.layer.presentation() else { return }
                    if end.insetBy(dx: -3, dy: -3).contains(shown.convert(shown.bounds, to: base)) { finish() }
                    return
                }
                if card == nil {
                    card = PlayerArtworkFlight.zoomCard(in: window)
                    // A tap may beat the zoom's first commit, or land after the
                    // visible movement while UIKit is still finishing the push.
                    if card == nil && checkedPreviousFrame { finish(); return }
                    checkedPreviousFrame = true
                }
                guard let shown = card?.presentation(), let base = window.layer.presentation() else { return }
                let frame = shown.convert(shown.bounds, to: base)
                // Leave the long, barely visible spring tail to UIKit.
                if frame.contains(window.bounds.insetBy(dx: 3, dy: 3)) { finish() }
            }
        }
        link.requiresContinuousUpdates = true
        link.isEnabled = true
    }

    fileprivate static var openingSince: CFTimeInterval?

    /// Returns once the player isn't opening. A page that has just been opened itself waits here
    /// before it shows what it loaded: laying out an album's songs held the main thread through
    /// half the player's opening, and the cover, placed frame by frame, stood still meanwhile.
    /// The player is over the page by then, so nobody sees it wait.
    static func openingFinished() async {
        while let since = openingSince, CACurrentMediaTime() - since < 1.2, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    static func rememberThumbnail(_ flight: PlayerArtworkFlight, artwork: URL?) {
        flight.finishLanding()
        flight.artwork = artwork
        openingSince = CACurrentMediaTime()
        sourceWindow = thumbnail?.window
        guard let thumbnail, let window = sourceWindow else { return }
        flight.noteLayers(in: window)
        sourceBounds = window.bounds
        origin = thumbnail.convert(thumbnail.bounds, to: window)
        bar = barFrame(around: thumbnail, in: window)
    }

    private static func barFrame(around thumbnail: UIView, in window: UIWindow) -> CGRect {
        barViews(around: thumbnail, in: window).frame
    }

    /// The outermost view of the mini-player, its glass included.
    fileprivate static func barView(in window: UIWindow) -> UIView? {
        guard let thumbnail, thumbnail.window === window else { return nil }
        return barViews(around: thumbnail, in: window).outermost
    }

    private static func barViews(around thumbnail: UIView, in window: UIWindow) -> (outermost: UIView, frame: CGRect) {
        var bar = thumbnail.convert(thumbnail.bounds, to: window)
        var outermost = thumbnail
        var next = thumbnail.superview
        while let outer = next, outer !== window {
            let frame = outer.convert(outer.bounds, to: window)
            // Past the bar come the views that fill the screen.
            guard frame.height <= 80, frame.width < window.bounds.width else { break }
            bar = bar.union(frame)
            outermost = outer
            next = outer.superview
        }
        return (outermost, bar)
    }

    /// Where the player closes to, measured as it does: the bar may have moved since it opened.
    static func landing(in window: UIWindow) -> (thumbnail: CGRect, bar: CGRect)? {
        guard let thumbnail, thumbnail.window === window else { return nil }
        let spot = thumbnail.convert(thumbnail.bounds, to: window)
        guard spot.width > 0, window.bounds.intersects(spot) else { return nil }
        return (spot, barFrame(around: thumbnail, in: window))
    }

    fileprivate static weak var thumbnail: PlayerZoomMarker?
    fileprivate static weak var cover: PlayerZoomMarker?
    /// The progress and volume bars, whose touches the card leaves alone.
    static let bars = NSHashTable<UIView>.weakObjects()
    /// The zoom set last, so SwiftUI's own is replaced once, not on every update.
    private static weak var ours: UIViewController.Transition?

    /// Call with the presented player once SwiftUI has given it its zoom.
    static func lineUp(_ player: UIViewController) {
        guard let given = player.preferredTransition, given !== ours else { return }
        let options = UIViewController.Transition.ZoomOptions()
        options.alignmentRectProvider = { context in
            let controller = context.zoomedViewController
            guard let rect = coverRect(in: controller) else { return nil }
            guard controller.isBeingPresented else { return rect }
            cover?.flight?.open(controller, target: rect)
            return openingRect(in: controller) ?? rect
        }
        // Closing is `PlayerCard`'s.
        options.interactiveDismissShouldBegin = { _ in false }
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
    /// The travelling cover is on screen in place of the player's and the mini-player's own.
    private(set) var isMoving = false
    /// The card is closing up into the mini-player, whose title and buttons it carries.
    var isLanding = false
    /// Closes the player at once, without a transition of its own. Set by the view presenting it.
    @ObservationIgnored var dismiss: @MainActor () -> Void = {}
    /// The mini-player's title and buttons, for the card to carry; the flag is whether it is inline.
    @ObservationIgnored var line: @MainActor (Bool) -> AnyView = { _ in AnyView(EmptyView()) }
    @ObservationIgnored weak var card: PlayerCard?
    @ObservationIgnored weak var landingCard: UIView?
    enum FullArt { case none, tall, side }
    /// The album's tall loop, in place of the square cover.
    @ObservationIgnored var fullArt = FullArt.none
    /// The square cover is a moving one. Kept apart from the tall loop: the square one says it has
    /// stopped just after the tall one has taken its place, and in one flag that turned both off,
    /// which laid a second, still cover over the moving one as soon as the card was pulled.
    @ObservationIgnored var showsSquareLoop = false
    /// The player's cover is a moving one, which a still would visibly stop.
    private var showsMotion: Bool { fullArt != .none || showsSquareLoop }
    /// The player's background, for the closing card.
    @ObservationIgnored var palette = Palette.fallback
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
    @ObservationIgnored private var cover: Cover?

    /// Moves the cover with the card while the player opens.
    @ObservationIgnored private var follower: UIUpdateLink?
    @ObservationIgnored private weak var lastCoordinator: AnyObject?
    /// The player covers the screen, give or take the last points of its spring.
    @ObservationIgnored private(set) var hasOpened = true
    /// Run once it does: a close asked for while it was still opening.
    @ObservationIgnored var whenOpen: (() -> Void)?

    /// The cover on its own, the outer view casting the shadow while the image clips its corners,
    /// as `floatingArtwork` does. Scaling the pair keeps their proportions.
    @MainActor
    final class Cover {
        let view: UIView
        let picture: UIImageView
        let size: CGSize
        let radius: CGFloat
        fileprivate(set) var shadow: Float

        init(_ image: UIImage, artwork: URL, size: CGSize, factor: CGFloat) {
            let compact = size.width < 90
            self.size = size
            radius = compact ? 8 : 18 * factor
            shadow = compact ? 0.25 : 0.35
            view = UIView(frame: CGRect(origin: .zero, size: size))
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            picture = UIImageView(image: image)
            picture.contentMode = .scaleAspectFill
            picture.clipsToBounds = true
            if ArtworkView.isLetterboxed(image, url: artwork) {
                picture.layer.contentsRect = CGRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75)
            }
            picture.layer.cornerCurve = .continuous
            picture.layer.cornerRadius = radius
            picture.frame = view.bounds
            view.addSubview(picture)
            // A known outline avoids offscreen alpha sampling while the image scales.
            view.layer.shadowPath = UIBezierPath(roundedRect: view.bounds, cornerRadius: radius).cgPath
            view.layer.shadowColor = UIColor.black.cgColor
            view.layer.shadowRadius = (compact ? 8 : 30) * factor
            view.layer.shadowOffset = CGSize(width: 0, height: (compact ? 4 : 18) * factor)
            view.layer.shadowOpacity = shadow
        }

        /// Its place at the mini-player's thumbnail; inside an animation, the way there.
        func land(on spot: CGRect) {
            let scale = spot.width / size.width
            view.center = CGPoint(x: spot.midX, y: spot.midY)
            view.transform = CGAffineTransform(scaleX: scale, y: scale)
            picture.layer.cornerRadius = (spot.width * 0.23).rounded() / scale
            let fade = CABasicAnimation(keyPath: "shadowOpacity")
            fade.fromValue = shadow
            fade.toValue = 0
            fade.duration = 0.2
            view.layer.shadowOpacity = 0
            view.layer.add(fade, forKey: "shadowOpacity")
        }
    }

    private func makeCover(size: CGSize) -> Cover? {
        guard let artwork, let image = ImagePipeline.shared.cachedAtAnySize(artwork) ?? retainedCover else { return nil }
        retainedCover = image
        return Cover(image, artwork: artwork, size: size, factor: PlayerCoverZoom.cover?.scale ?? 1)
    }

    /// Puts the cover in the card the finger is moving, over the player's own, so that it is
    /// already apart from the page when the card closes up.
    func carryCover(in stage: UIView, of player: UIViewController) {
        guard !showsMotion, !UIAccessibility.isReduceMotionEnabled, let view = player.viewIfLoaded,
              let place = PlayerCoverZoom.coverRect(in: player), let cover = makeCover(size: place.size) else { return }
        stop()
        cover.view.center = view.convert(CGPoint(x: place.midX, y: place.midY), to: stage)
        stage.addSubview(cover.view)
        self.cover = cover
        isMoving = true
    }

    /// The card went back up: the player shows its own cover again, and then the copy goes.
    func putCoverBack() {
        guard let cover else { return }
        isMoving = false
        let id = flightID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.flightID == id, self.cover === cover, !self.isMoving else { return }
            self.stop()
        }
    }

    /// The part of the player that a moving cover closes up from. A tall loop is not the
    /// thumbnail's shape, so a square of it goes: the one below the buttons at the top.
    func loopRect(in player: UIViewController) -> CGRect? {
        guard let view = player.viewIfLoaded else { return nil }
        switch fullArt {
        case .side: return nil
        case .tall:
            let width = view.bounds.width
            let top = min(view.safeAreaInsets.top + 44, width / MotionArtwork.Shape.tall.aspect - width)
            return CGRect(x: 0, y: top, width: width, height: width)
        case .none: return showsSquareLoop ? PlayerCoverZoom.coverRect(in: player) : nil
        }
    }

    /// Moves the carried cover out over the closing card, where it stands. A moving cover sets off
    /// as the frame it had reached and turns into the still one on the way.
    func launchCover(from player: UIViewController, over card: UIView, offset: CGFloat) -> Cover? {
        let loop = loopRect(in: player)
        guard let window = card.window, let view = player.viewIfLoaded,
              let place = loop ?? PlayerCoverZoom.coverRect(in: player) else { return nil }
        let isNew = cover == nil || !isMoving
        guard let cover = isNew ? makeCover(size: place.size) : cover else { return nil }
        if isNew { stop() }
        var frame: UIView?
        if isNew, let loop, let shown = view.resizableSnapshotView(from: loop, afterScreenUpdates: false, withCapInsets: .zero) {
            shown.frame = cover.picture.bounds
            cover.picture.addSubview(shown)
            // Its shadow, if it has one, is in the picture of the page.
            cover.shadow = 0
            cover.view.layer.shadowOpacity = 0
            if fullArt == .tall { cover.picture.layer.cornerRadius = 0 }
            frame = shown
        }
        flightID += 1
        self.cover = cover
        UIView.performWithoutAnimation {
            let center = view.convert(CGPoint(x: place.midX, y: place.midY), to: player.presentationController?.containerView)
            cover.view.center = CGPoint(x: center.x, y: center.y + offset)
            window.insertSubview(cover.view, aboveSubview: card)
        }
        isMoving = true
        if let frame {
            UIView.animate(withDuration: 0.16, delay: 0.02, options: [.curveLinear]) { frame.alpha = 0 }
        } else if isNew {
            cover.view.alpha = 0
            UIView.animate(withDuration: 0.08) { cover.view.alpha = 1 }
        }
        return cover
    }

    /// The real mini-player, out of sight while the card stands in for it.
    @ObservationIgnored private weak var coveredBar: UIView?

    /// Hides the real mini-player behind an empty mask until the card makes way for it.
    ///
    /// iOS has the bar's glass hidden while the player is up. It brings it back a moment after the
    /// player has gone and grows it to its size, none of which the app can see happen. Left in
    /// sight, that was a bare page under the title, then glass popping in, and the title twice, a
    /// few points apart. The card has glass of its own instead, and one takes the other's place.
    func coverBar(in window: UIWindow) {
        guard let bar = PlayerCoverZoom.barView(in: window), bar.layer.mask == nil else { return }
        bar.layer.mask = CALayer()
        coveredBar = bar
    }

    /// The card has reached the mini-player, or a new opening needs it out of the way.
    func finishLanding(_ landed: UIView? = nil) {
        guard let card = landingCard, landed == nil || landed === card else { return }
        landingCard = nil
        isLanding = false
        let cover = self.cover
        self.cover = nil
        isMoving = false
        flightID += 1
        let bar = coveredBar
        coveredBar = nil
        func clear() {
            bar?.layer.mask = nil
            card.removeFromSuperview()
            cover?.view.removeFromSuperview()
        }
        // Out of the way at once for an opening, which would take the page's picture in this card
        // for the one it is to follow.
        guard landed != nil else { return clear() }
        // The mini-player draws its own again first, still out of sight.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { clear() }
    }

    /// A still of the tabs, shown in their place while the card grows over them.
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
        flightID += 1
        stopFollowing()
        cover?.view.removeFromSuperview()
        cover = nil
        isMoving = false
    }

    private func arrive() {
        hasOpened = true
        PlayerCoverZoom.openingSince = nil
        guard let next = whenOpen else { return }
        whenOpen = nil
        next()
    }

    /// The finger has the card before the last of the opening's spring has run.
    func finishOpening() {
        guard follower != nil else { return }
        stop()
    }

    fileprivate func open(_ player: UIViewController, target: CGRect) {
        guard let coordinator = player.transitionCoordinator, lastCoordinator !== coordinator,
              coordinator.viewController(forKey: .to) === player else { return }
        lastCoordinator = coordinator
        hasOpened = false
        whenOpen = nil
        // Whatever becomes of the cover, the card can be pulled once the player is there.
        coordinator.animate(alongsideTransition: nil) { [weak self, weak coordinator] _ in
            guard let self, self.lastCoordinator === coordinator else { return }
            self.arrive()
        }
        let small = PlayerCoverZoom.origin
        guard !UIAccessibility.isReduceMotionEnabled, let view = player.viewIfLoaded,
              let window = view.window, window === PlayerCoverZoom.sourceWindow,
              window.bounds == PlayerCoverZoom.sourceBounds else { return }
        let large = view.convert(target, to: window)
        guard small.width > 0, large.width > small.width, window.bounds.intersects(small),
              let cover = makeCover(size: large.size) else { return }
        stop()
        self.cover = cover
        let id = flightID
        let moving = cover.view, picture = cover.picture
        let thumbRadius = (small.width * 0.23).rounded()
        // iOS moves the card itself, a frame at a time, on a spring it doesn't share. The
        // cover is placed from the card's own progress just before each frame is drawn, as in
        // Music, where it never leaves its place in the card. On a curve of its own the cover
        // started late at the foot of the card and then rushed to catch it up.
        let barTop = PlayerCoverZoom.bar.minY
        weak var card: CALayer?
        var isGrowing = false
        var framesWaited = 0
        var leftAlone: CFTimeInterval?
        func place(_ progress: CGFloat) {
            func between(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * progress }
            let scale = between(small.width, large.width) / large.width
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            moving.center = CGPoint(x: between(small.midX, large.midX), y: between(small.midY, large.midY))
            moving.transform = CGAffineTransform(scaleX: scale, y: scale)
            moving.layer.shadowOpacity = cover.shadow * Float(min(max(progress, 0), 1))
            // The radius is inside the scaled view: keep the corner as seen between the two.
            picture.layer.cornerRadius = max(between(thumbRadius, cover.radius), 0) / scale
            CATransaction.commit()
        }
        place(0)
        window.addSubview(moving)
        isMoving = true
        let link = UIUpdateLink(view: moving)
        link.addAction(to: .beforeCATransactionCommit) { [weak self, weak window] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.flightID == id, let window else { return }
                if card == nil, leftAlone == nil { card = Self.zoomCard(in: window, excluding: self.earlier) }
                var progress: CGFloat?
                if let shown = card?.presentation(), let base = window.layer.presentation() {
                    // A frame after the card first moves, when the bar has left the tabs for it.
                    if isGrowing { self.restTabs(in: window) }
                    isGrowing = true
                    // Past 1 for a moment as the spring settles, as the card is.
                    progress = max(1 - shown.convert(shown.bounds, to: base).minY / barTop, 0)
                } else if let leftAlone {
                    let time = (CACurrentMediaTime() - leftAlone) * 14
                    progress = 1 - (1 + time) * exp(-time)
                } else if !isGrowing {
                    // No card to follow: arrive on much the same spring regardless. Counted in
                    // frames, as building the player can hold up the first one, and a cover
                    // that set off by the clock then jumped back to the card.
                    framesWaited += 1
                    if framesWaited > 24 { leftAlone = CACurrentMediaTime() }
                }
                guard let progress else { return }
                place(progress)
                // Within a point or two of the top: from here the finger may have it.
                if progress > 0.997, !self.hasOpened { self.arrive() }
            }
        }
        link.requiresContinuousUpdates = true
        link.preferredFrameRateRange = .init(minimum: 80, maximum: 120, preferred: 120)
        link.isEnabled = true
        follower = link
        // The card can still be settling by a few points. Reveal the live cover once it is still.
        let registered = coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self, self.flightID == id else { return }
            self.stop()
        }
        if !registered { stop() }
    }

    /// What was in the window over the tabs before the player: an album still growing out of its
    /// cover does so in a card just like the player's.
    @ObservationIgnored private let earlier = NSHashTable<CALayer>.weakObjects()

    fileprivate func noteLayers(in window: UIWindow) {
        earlier.removeAllObjects()
        let tabs = window.rootViewController?.viewIfLoaded?.layer
        func note(_ layer: CALayer, depth: Int) {
            guard layer !== tabs, depth < 10 else { return }
            earlier.add(layer)
            for child in layer.sublayers ?? [] { note(child, depth: depth + 1) }
        }
        note(window.layer, depth: 0)
    }

    /// UIKit draws the moving card above the tabs. On entry its model fills
    /// the window. On return its model matches the source cover, even when
    /// the animation itself runs on an ancestor of the card.
    fileprivate static func zoomCard(in window: UIWindow, returningTo target: CGRect? = nil,
                                     excluding earlier: NSHashTable<CALayer>? = nil) -> CALayer? {
        guard let base = window.layer.presentation() else { return nil }
        let tabs = window.rootViewController?.viewIfLoaded?.layer
        func find(_ layer: CALayer, depth: Int) -> CALayer? {
            guard layer !== tabs, !layer.isHidden, depth < 10 else { return nil }
            if let target {
                let end = layer.convert(layer.bounds, to: window.layer)
                if abs(end.width - target.width) < 2, abs(end.height - target.height) < 2,
                   abs(end.midX - target.midX) < 2, abs(end.midY - target.midY) < 2 { return layer }
            } else if layer.bounds.size == window.bounds.size, earlier?.contains(layer) != true, let shown = layer.presentation() {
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
}

/// Behind the mini-player's thumbnail, Now Playing's cover or one of its bars, to be found by.
fileprivate final class PlayerZoomMarker: UIView {
    enum Role { case thumbnail, cover, bar }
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
        case .bar: PlayerCoverZoom.bars.add(self)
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
    let flight: PlayerArtworkFlight

    func makeUIViewController(context: Context) -> Controller { Controller(flight: flight) }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.lineUp() }

    final class Controller: UIViewController {
        private let card = PlayerCard()
        private let flight: PlayerArtworkFlight

        init(flight: PlayerArtworkFlight) {
            self.flight = flight
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
            // Before it opens, so that a finger can take the card as soon as it arrives.
            var host: UIViewController = self
            while let outer = host.parent { host = outer }
            if host.presentingViewController != nil { card.install(on: host, flight: flight) }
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
    let isLanding = false
    var showsMotion = false
}
#endif

/// See `PlayerCoverZoom.openingFinished`. Nothing to wait for on the Mac.
@MainActor func playerOpeningFinished() async {
    #if os(iOS)
    await PlayerCoverZoom.openingFinished()
    #endif
}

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

    /// A bar that is dragged along: a finger on it never moves the player's card.
    func keepsPlayerStill() -> some View {
        #if os(iOS)
        background { PlayerZoomMarkerView(role: .bar).allowsHitTesting(false).accessibilityHidden(true) }
        #else
        self
        #endif
    }
}
