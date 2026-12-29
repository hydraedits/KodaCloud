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
    /// The app's window, which the mini-player is in. Now Playing has its own over it.
    private(set) static weak var sourceWindow: UIWindow?
    fileprivate static var sourceBounds: CGRect = .zero
    fileprivate static var origin: CGRect = .zero
    /// The bar the thumbnail sits in, which the card grows out of.
    fileprivate static var bar: CGRect = .zero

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
        guard let thumbnail, let window = thumbnail.window else {
            // A link can start the first song and open the player before there is a mini-player.
            sourceWindow = UIApplication.shared.connectedScenes.lazy
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            (sourceBounds, origin, bar) = (.zero, .zero, .zero)
            return
        }
        sourceWindow = window
        flight.noteLayers(in: window)
        flight.pageIsScrolling = isScrolling(in: window.rootViewController?.viewIfLoaded)
        sourceBounds = window.bounds
        origin = thumbnail.convert(thumbnail.bounds, to: window)
        bar = barFrame(around: thumbnail, in: window)
    }

    /// A page there is still scrolling, from a finger or the flick it was given.
    private static func isScrolling(in view: UIView?) -> Bool {
        guard let view, !view.isHidden, view.window != nil else { return false }
        if let scroll = view as? UIScrollView, scroll.isDragging || scroll.isDecelerating { return true }
        return view.subviews.contains { isScrolling(in: $0) }
    }

    private static func barFrame(around thumbnail: UIView, in window: UIWindow) -> CGRect {
        barViews(around: thumbnail, in: window).frame
    }

    /// The outermost view of the mini-player, its glass included.
    fileprivate static func barView() -> UIView? {
        guard let thumbnail, let window = thumbnail.window else { return nil }
        return barViews(around: thumbnail, in: window).outermost
    }

    /// The mini-player as it is on screen, glass and all, for its menu to lift a copy of.
    static func pill() -> (view: UIView, frame: CGRect)? {
        guard let thumbnail, let window = thumbnail.window else { return nil }
        let bar = barViews(around: thumbnail, in: window)
        return (bar.outermost, bar.frame)
    }

    /// Where the mini-player is drawn right now. Its glass swells under a finger, by some 3 %.
    static func pressedPill() -> (scale: CGFloat, center: CGPoint)? {
        guard let thumbnail, let window = thumbnail.window, let base = window.layer.presentation(),
              let shown = thumbnail.layer.presentation(), thumbnail.bounds.width > 0 else { return nil }
        let rest = thumbnail.convert(thumbnail.bounds, to: window)
        let now = shown.convert(shown.bounds, to: base)
        let bar = barFrame(around: thumbnail, in: window)
        let scale = now.width / rest.width
        return (scale, CGPoint(x: now.midX + (bar.midX - rest.midX) * scale, y: now.midY + (bar.midY - rest.midY) * scale))
    }

    /// The tabs as they were when a finger last came down on the mini-player.
    ///
    /// Taking a picture waits for the renderer, 10 to 240 ms when that is busy. It used to be taken
    /// as the card set off, and iOS moves that card itself, a frame at a time: held up there, the
    /// player jumped from the mini-player to most of its size (#77). Nothing moves yet when a finger
    /// comes down, and the renderer is idle.
    fileprivate static var picture: UIView?
    private static var pictureTaken = 0

    /// A finger is on the mini-player, and may be about to open the player.
    static func fingerDown() {
        picture = nil
        pictureTaken += 1
        guard !UIAccessibility.isReduceMotionEnabled, openingSince == nil, let thumbnail, let window = thumbnail.window,
              let root = window.rootViewController, let tabs = root.viewIfLoaded, tabs.superview != nil, tabs.alpha == 1,
              !isScrolling(in: tabs), !PlayerArtworkFlight.isMoving(root),
              let page = tabBarController(in: root)?.selectedViewController?.viewIfLoaded, page.window != nil,
              let all = tabs.snapshotView(afterScreenUpdates: false), let under = page.snapshotView(afterScreenUpdates: false)
        else { return }
        let picture = UIView(frame: tabs.frame)
        picture.isUserInteractionEnabled = false
        picture.accessibilityElementsHidden = true
        // The mini-player leaves for the card, so where it is the page shows instead.
        under.frame = page.convert(page.bounds, to: tabs)
        picture.addSubview(under)
        let hole = UIBezierPath(rect: tabs.bounds)
        hole.append(UIBezierPath(rect: window.convert(barFrame(around: thumbnail, in: window), to: tabs).insetBy(dx: -2, dy: -2)))
        let mask = CAShapeLayer()
        mask.path = hole.cgPath
        mask.fillRule = .evenOdd
        all.layer.mask = mask
        picture.addSubview(all)
        self.picture = picture
        let mine = pictureTaken
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if pictureTaken == mine { self.picture = nil }
        }
    }

    private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
        if let tabs = controller as? UITabBarController { return tabs }
        return controller.children.lazy.compactMap { tabBarController(in: $0) }.first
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

    /// What iOS keeps hidden over the mini-player while the player is up: its glass, which is drawn
    /// with the tab bar's, in a layer a few levels out from the mini-player's own views.
    static func hiddenGlass() -> [CALayer] {
        guard let thumbnail, let window = thumbnail.window else { return [] }
        var group: UIView = thumbnail
        while !group.subviews.contains(where: { $0 is UITabBar }) {
            guard let outer = group.superview, outer !== window else { return [] }
            group = outer
        }
        let bar = barFrame(around: thumbnail, in: window)
        func hidden(in layer: CALayer, depth: Int) -> [CALayer] {
            guard depth < 6, !(layer.delegate is UITabBar) else { return [] }
            return (layer.sublayers ?? []).flatMap { part -> [CALayer] in
                guard part.isHidden else { return hidden(in: part, depth: depth + 1) }
                let place = part.convert(part.bounds, to: window.layer)
                return place.insetBy(dx: -1, dy: -1).contains(bar) && place.height < window.bounds.height / 2 ? [part] : []
            }
        }
        for outer in [group.superview, group.superview?.superview].compactMap({ $0 }) where outer !== window {
            let found = hidden(in: outer.layer, depth: 0)
            if !found.isEmpty { return found }
        }
        return []
    }

    /// Where the player closes to, measured as it does: the bar may have moved since it opened.
    /// The two windows are the same size, so a place in one is the same place in the other.
    static func landing(in player: UIWindow) -> (thumbnail: CGRect, bar: CGRect)? {
        guard let thumbnail, let window = thumbnail.window, window.bounds == player.bounds else { return nil }
        let spot = thumbnail.convert(thumbnail.bounds, to: window)
        guard spot.width > 0, window.bounds.intersects(spot) else { return nil }
        return (spot, barFrame(around: thumbnail, in: window))
    }

    fileprivate static weak var thumbnail: PlayerZoomMarker?
    fileprivate static weak var cover: PlayerZoomMarker?
    /// The one that scrolls with the queue, in place of `cover` while it is shown.
    fileprivate static weak var queueCover: PlayerZoomMarker?
    /// The progress and volume bars, whose touches the card leaves alone.
    static let bars = NSHashTable<UIView>.weakObjects()

    /// The player's zoom, out of the mini-player's thumbnail.
    static func zoom() -> UIViewController.Transition {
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
        return .zoom(options: options) { _ in thumbnail?.card }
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

    /// The song in the queue shows its cover, a still one, wherever the page is scrolled to.
    fileprivate static var showsQueueCover: Bool { queueCover?.isShown == true && queueCover?.window != nil }

    /// Where the closing card takes the cover from. History pulled down over the song leaves it
    /// further down than its place at rest, and further on in the queue it is out of sight. Then it
    /// has nowhere to come from, and appears on the way from as near as the page goes.
    fileprivate static func closingRect(in player: UIViewController) -> (rect: CGRect, isInSight: Bool)? {
        guard let rest = coverRect(in: player) else { return nil }
        guard showsQueueCover, let queueCover, let view = player.viewIfLoaded, queueCover.isDescendant(of: view),
              let list = QueueGrip.list(of: queueCover) else { return (rest, true) }
        let rect = queueCover.convert(queueCover.bounds, to: view)
        let page = list.convert(CGRect(x: 0, y: list.contentOffset.y, width: list.bounds.width, height: list.bounds.height - queueCover.foot), to: view)
        if rect.minY >= page.minY, rect.maxY <= page.maxY { return (rect, true) }
        return (CGRect(x: rect.minX, y: min(max(rect.minY, rest.minY), page.maxY - rect.height), width: rect.width, height: rect.height), false)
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
    /// The card is gone from the player's window, and nothing is left in it.
    @ObservationIgnored var hasLanded: @MainActor () -> Void = {}
    /// The mini-player's title and buttons, for the card to carry; the flag is whether it is inline.
    @ObservationIgnored var line: @MainActor (Bool) -> AnyView = { _ in AnyView(EmptyView()) }
    @ObservationIgnored private(set) var card: PlayerCard?

    /// Gives a new player the card that closes it.
    func install(on player: UIViewController) {
        let card = PlayerCard()
        card.install(on: player, flight: self)
        self.card = card
    }

    @ObservationIgnored weak var landingCard: UIView?
    enum FullArt { case none, tall, side }
    /// The album's tall loop, in place of the square cover.
    @ObservationIgnored var fullArt = FullArt.none
    /// The square cover is a moving one. Kept apart from the tall loop: the square one says it has
    /// stopped just after the tall one has taken its place, and in one flag that turned both off,
    /// which laid a second, still cover over the moving one as soon as the card was pulled.
    @ObservationIgnored var showsSquareLoop = false
    /// The player's cover is a moving one, which a still would visibly stop.
    private var showsMotion: Bool { fullArt != .none || showsSquareLoop && !PlayerCoverZoom.showsQueueCover }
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
    /// The card has come to rest too, and can be closed. Music's can't be sent back while it is
    /// still arriving either: opening and closing in quick turns ran one animation into the other (#77).
    @ObservationIgnored private(set) var hasSettled = true
    /// Run once it has: a close the app itself asked for, as a link does, while it was still opening.
    @ObservationIgnored var whenOpen: (() -> Void)?

    /// The cover on its own: `body` casts the shadow while the image clips its corners, as
    /// `floatingArtwork` does. Scaling the pair keeps their proportions. `view` is what travels.
    @MainActor
    final class Cover {
        let view: UIView
        private let body: UIView
        let picture: UIImageView
        let size: CGSize
        /// How much smaller than its place the player drew its cover when this copy was made.
        private let factor: CGFloat
        let radius: CGFloat
        fileprivate(set) var shadow: Float

        init(_ image: UIImage, artwork: URL, size: CGSize, factor: CGFloat) {
            let compact = size.width < 90
            self.size = size
            self.factor = factor
            radius = compact ? 8 : 18 * factor
            shadow = compact ? 0.25 : 0.35
            view = UIView(frame: CGRect(origin: .zero, size: size))
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            body = UIView(frame: view.bounds)
            view.addSubview(body)
            picture = UIImageView(image: image)
            picture.contentMode = .scaleAspectFill
            picture.clipsToBounds = true
            picture.layer.minificationFilter = .trilinear
            if ArtworkView.isLetterboxed(image, url: artwork) {
                picture.layer.contentsRect = CGRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75)
            }
            picture.layer.cornerCurve = .continuous
            picture.layer.cornerRadius = radius
            picture.frame = view.bounds
            body.addSubview(picture)
            // A known outline avoids offscreen alpha sampling while the image scales.
            body.layer.shadowPath = UIBezierPath(roundedRect: view.bounds, cornerRadius: radius).cgPath
            body.layer.shadowColor = UIColor.black.cgColor
            body.layer.shadowRadius = (compact ? 8 : 30) * factor
            body.layer.shadowOffset = CGSize(width: 0, height: (compact ? 4 : 18) * factor)
            body.layer.shadowOpacity = shadow
        }

        /// How much of the shadow shows.
        func shade(_ part: CGFloat) { body.layer.shadowOpacity = shadow * Float(min(max(part, 0), 1)) }

        /// Pause makes the player's cover smaller and play makes it larger, on this same spring.
        /// Pressed while the copy was up, only the hidden one did, and the cover jumped to the
        /// other size when it came back. Inside `view`, it leaves the way to the place alone.
        func resize(to scale: CGFloat) {
            let change = { self.body.transform = CGAffineTransform(scaleX: scale / self.factor, y: scale / self.factor) }
            if UIAccessibility.isReduceMotionEnabled { change() } else {
                UIView.animate(springDuration: 0.3, bounce: 0, animations: change)
            }
        }

        /// Its place at the mini-player's thumbnail; inside an animation, the way there.
        func land(on spot: CGRect) {
            let scale = spot.width / size.width
            view.center = CGPoint(x: spot.midX, y: spot.midY)
            view.transform = CGAffineTransform(scaleX: scale, y: scale)
            body.transform = .identity
            picture.layer.cornerRadius = (spot.width * 0.23).rounded() / scale
            let fade = CABasicAnimation(keyPath: "shadowOpacity")
            fade.fromValue = shadow
            fade.toValue = 0
            fade.duration = 0.2
            body.layer.shadowOpacity = 0
            body.layer.add(fade, forKey: "shadowOpacity")
        }
    }

    /// The player draws its cover at another size: play or pause was pressed.
    fileprivate func coverResized(to scale: CGFloat) {
        guard isMoving, landingCard == nil else { return }
        cover?.resize(to: scale)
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
              let (place, isInSight) = PlayerCoverZoom.closingRect(in: player), isInSight,
              let cover = makeCover(size: place.size) else { return }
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
        // The page's own cover brings its shadow back in this same frame. With the copy's still
        // there the two added up, and the shadow darkened for a moment and then let go (#77).
        UIView.performWithoutAnimation { cover.shade(0) }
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
        case .none: return showsMotion ? PlayerCoverZoom.coverRect(in: player) : nil
        }
    }

    /// Moves the carried cover out over the closing card, onto the view that takes both down. A
    /// moving cover sets off as the frame it had reached and turns into the still one on the way.
    /// The page goes a frame after it, and keeps a copy on `stage` until then.
    func launchCover(from player: UIViewController, in carrier: UIView, leaving stage: UIView) -> Cover? {
        let loop = loopRect(in: player)
        guard let view = player.viewIfLoaded,
              let (place, isInSight) = loop.map({ ($0, true) }) ?? PlayerCoverZoom.closingRect(in: player) else { return nil }
        let isNew = cover == nil || !isMoving
        guard let cover = isNew ? makeCover(size: place.size) : cover else { return nil }
        if isNew { stop() }
        var frame: UIView?
        if isNew, let loop, let shown = view.resizableSnapshotView(from: loop, afterScreenUpdates: false, withCapInsets: .zero) {
            shown.frame = cover.picture.bounds
            cover.picture.addSubview(shown)
            // Its shadow, if it has one, is in the picture of the page.
            cover.shadow = 0
            cover.shade(0)
            if fullArt == .tall { cover.picture.layer.cornerRadius = 0 }
            frame = shown
        }
        if loop == nil, isInSight, let left = makeCover(size: cover.size) {
            left.view.center = view.convert(CGPoint(x: place.midX, y: place.midY), to: player.presentationController?.containerView)
            stage.addSubview(left.view)
        }
        flightID += 1
        self.cover = cover
        UIView.performWithoutAnimation {
            cover.view.center = view.convert(CGPoint(x: place.midX, y: place.midY), to: player.presentationController?.containerView)
            carrier.addSubview(cover.view)
        }
        isMoving = true
        if let frame {
            UIView.animate(withDuration: 0.16, delay: 0.02, options: [.curveLinear]) { frame.alpha = 0 }
        } else if isNew {
            cover.view.alpha = 0
            UIView.animate(withDuration: isInSight ? 0.08 : 0.2) { cover.view.alpha = 1 }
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
    func coverBar() {
        guard let bar = PlayerCoverZoom.barView(), bar.layer.mask == nil else { return }
        bar.layer.mask = CALayer()
        coveredBar = bar
    }

    @ObservationIgnored private var clearedGlass: [(layer: CALayer, opacity: Float)] = []

    /// Keeps the mini-player's own glass from being seen until `finishLanding`, even once iOS shows it.
    func clearGlass(_ glass: [CALayer]) {
        guard clearedGlass.isEmpty else { return }
        clearedGlass = glass.map { ($0, $0.opacity) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glass.forEach { $0.opacity = 0 }
        CATransaction.commit()
    }

    /// Draws the real mini-player's title and cover again, still behind the mask, so that they are
    /// there in the frame that takes the card away. False if a new opening has it already.
    func prepareBar(under card: UIView) -> Bool {
        guard landingCard === card else { return false }
        isLanding = false
        isMoving = false
        return true
    }

    /// The card has reached the mini-player, or a new opening needs it out of the way.
    func finishLanding(_ landed: UIView? = nil) {
        guard let card = landingCard, landed == nil || landed === card else { return }
        landingCard = nil
        isLanding = false
        isMoving = false
        flightID += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            coveredBar?.layer.mask = nil
            coveredBar = nil
            for (layer, opacity) in clearedGlass { layer.opacity = opacity }
            clearedGlass = []
            card.removeFromSuperview()
            cover?.view.removeFromSuperview()
        }
        CATransaction.commit()
        cover = nil
        hasLanded()
    }

    /// A still of the tabs, shown in their place while the card grows over them.
    @ObservationIgnored private var still: UIView?
    @ObservationIgnored private weak var restingTabs: UIView?
    /// The page under the player was scrolling as it opened.
    @ObservationIgnored fileprivate var pageIsScrolling = false

    private func stopFollowing() {
        follower?.isEnabled = false
        follower = nil
        wakeTabs()
    }

    /// The card is glass over everything behind it, so each frame of the opening drew the whole
    /// page and its own glass bars again underneath. That was more than an iPhone 14 Pro Max could
    /// do at 120 Hz: the display showed about 33 of 80 frames late, against 0 to 5 over a still.
    /// The app's own clocks ran on time throughout, so only the display's times show it (#77).
    ///
    /// A page still being opened or closed there, or scrolling, has to be seen to carry on, so it
    /// gets no still.
    /// The picture was taken as the finger came down (`PlayerCoverZoom.fingerDown`), never here.
    /// Without one, as when a link opens the player, the tabs are only hidden once the card covers
    /// the screen: the glass goes on being drawn over them for most of a second.
    private func restTabs(covered: CGFloat) {
        guard restingTabs == nil, let root = PlayerCoverZoom.sourceWindow?.rootViewController,
              let tabs = root.viewIfLoaded, tabs.superview != nil, tabs.alpha == 1 else { return }
        if covered < 1 {
            guard !pageIsScrolling, !Self.isMoving(root), let picture = PlayerCoverZoom.picture else { return }
            PlayerCoverZoom.picture = nil
            UIView.performWithoutAnimation { tabs.superview?.insertSubview(picture, aboveSubview: tabs) }
            still = picture
        }
        UIView.performWithoutAnimation { tabs.alpha = 0 }
        restingTabs = tabs
    }

    /// A page is being opened or closed there, which a still would stop.
    fileprivate static func isMoving(_ controller: UIViewController) -> Bool {
        (controller as? UINavigationController)?.transitionCoordinator != nil || controller.children.contains(where: isMoving)
    }

    private func wakeTabs() {
        guard let tabs = restingTabs else { return }
        UIView.performWithoutAnimation {
            tabs.alpha = 1
            still?.removeFromSuperview()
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
    }

    private func settle() {
        guard !hasSettled else { return }
        hasSettled = true
        guard let next = whenOpen else { return }
        whenOpen = nil
        next()
    }

    /// The card is taken, or its cover sent to the corner, while UIKit still counts the opening as
    /// running, which it does for a while after the card has come to rest.
    func finishOpening() {
        guard follower != nil else { return }
        stop()
    }

    fileprivate func open(_ player: UIViewController, target: CGRect) {
        guard let coordinator = player.transitionCoordinator, lastCoordinator !== coordinator,
              coordinator.viewController(forKey: .to) === player else { return }
        lastCoordinator = coordinator
        hasOpened = false
        hasSettled = false
        whenOpen = nil
        // Whatever becomes of the cover, the card can be pulled once the player is there.
        coordinator.animate(alongsideTransition: nil) { [weak self, weak coordinator] _ in
            guard let self, self.lastCoordinator === coordinator else { return }
            self.arrive()
            self.settle()
        }
        let small = PlayerCoverZoom.origin
        guard !UIAccessibility.isReduceMotionEnabled, let view = player.viewIfLoaded else { return }
        // Whether or not there is a cover to fly, and from the page's very first frame.
        Self.holdBack(view, for: 0.15)
        guard let window = view.window, window.bounds == PlayerCoverZoom.sourceBounds else { return }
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
        var last: CGFloat = 0
        var framesStill = 0
        var framesJoined = 0
        func place(_ progress: CGFloat, in card: CGRect? = nil) {
            func between(_ from: CGFloat, _ to: CGFloat, _ progress: CGFloat) -> CGFloat { from + (to - from) * progress }
            func center(_ progress: CGFloat) -> CGPoint {
                CGPoint(x: between(small.midX, large.midX, progress), y: between(small.midY, large.midY, progress))
            }
            func scale(_ progress: CGFloat) -> CGFloat { between(small.width, large.width, progress) / large.width }
            // The radius is inside the scaled view: keep the corner as seen between the two.
            func radius(_ progress: CGFloat) -> CGFloat { max(between(thumbRadius, cover.radius, progress), 0) / scale(progress) }
            var middle = center(progress), size = scale(progress)
            // Opened on the queue or lyrics, the cover ends at the card's edge, not across it. The
            // card is narrower than the screen on its way, so straight there was outside it: the
            // small cover joins its place in the card early on and rides up with that.
            if let card, large.width < 90, window.bounds.width > 0 {
                let part = card.width / window.bounds.width
                let joined = min(max(progress / 0.35, 0), 1)
                let share = joined * joined * (3 - 2 * joined)
                middle.x = between(middle.x, card.minX + large.midX * part, share)
                middle.y = between(middle.y, card.minY + large.midY * part, share)
                size = between(size, part, share)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            moving.center = middle
            moving.transform = CGAffineTransform(scaleX: size, y: size)
            cover.shade(progress)
            picture.layer.cornerRadius = radius(progress)
            CATransaction.commit()
        }
        place(0)
        // Until the card is seen to set off, below.
        Self.holdBack(view, for: 0.6)
        window.addSubview(moving)
        isMoving = true
        let link = UIUpdateLink(view: moving)
        link.addAction(to: .beforeCATransactionCommit) { [weak self] _, _ in
            MainActor.assumeIsolated {
                // iOS grows the card in the mini-player's window, over its pages.
                guard let self, self.flightID == id, let window = PlayerCoverZoom.sourceWindow else { return }
                if card == nil, leftAlone == nil { card = self.zoomCard(in: window) }
                var progress: CGFloat?
                var frame: CGRect?
                if let shown = card?.presentation(), let base = window.layer.presentation() {
                    frame = shown.convert(shown.bounds, to: base)
                    // A frame after the card first moves, when the bar has left the tabs for it.
                    if isGrowing { self.restTabs(covered: 1 - shown.convert(shown.bounds, to: base).minY / barTop) } else { Self.holdBack(view, for: 0.1) }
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
                    if framesWaited > 24 {
                        leftAlone = CACurrentMediaTime()
                        view.layer.removeAnimation(forKey: "holdBack")
                    }
                }
                guard let progress else { return }
                place(progress, in: frame)
                // In its place in the card, and the card's page is no longer faint: the page's own
                // small cover takes over. iOS puts the card on screen by a way of its own, now and
                // then a frame ahead of this, and next to the title that showed as a dip.
                if frame != nil, large.width < 90, framesJoined > 0 || progress > 0.62 {
                    framesJoined += 1
                    if framesJoined == 1 { self.isMoving = false }
                    // The page draws it in the frame after.
                    if framesJoined == 3 { moving.isHidden = true }
                }
                // Within a point or two of the top.
                if progress > 0.997, !self.hasOpened { self.arrive() }
                // It swings some eight points past it first. Down to a point or two and all but
                // still, the finger may have it.
                framesStill = abs(progress - 1) < 0.002 && abs(progress - last) < 0.0004 ? framesStill + 1 : 0
                last = progress
                if framesStill >= 3 { self.settle() }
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

    /// What was in the app's window over the tabs before the player: an album still growing out of
    /// its cover does so in a card just like the player's.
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

    /// Keeps the player's own page out of sight as the card sets off.
    ///
    /// iOS shows a copy of the page in the card, in the window below, and hides the page itself.
    /// But the hiding reaches the screen on its own, a frame or two after the page if the app is
    /// busy: the whole player showed for up to 30 ms before it grew out of the mini-player (#77).
    /// Held back only once the card was seen to move, it could still show in the frame before.
    ///
    /// Only the page may be held back, not the views around it: the card is drawn from those, and
    /// hiding them left the cover to fly alone for 0.1 s before a nearly full-size player popped in.
    private static func holdBack(_ page: UIView, for duration: Double) {
        let hold = CABasicAnimation(keyPath: "opacity")
        hold.fromValue = 0
        hold.toValue = 0
        hold.duration = duration
        page.layer.add(hold, forKey: "holdBack")
    }

    /// The card the player is growing in: the outermost layer over the tabs that already fills the
    /// window in the model but is still being drawn smaller. The player's own view is no guide, as
    /// iOS shows a copy of it in the card. Nil until the card first moves.
    private func zoomCard(in window: UIWindow) -> CALayer? {
        guard let base = window.layer.presentation() else { return nil }
        let tabs = window.rootViewController?.viewIfLoaded?.layer
        func find(_ layer: CALayer, depth: Int) -> CALayer? {
            guard layer !== tabs, !layer.isHidden, depth < 10 else { return nil }
            if layer.bounds.size == window.bounds.size, !earlier.contains(layer), let shown = layer.presentation() {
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
    enum Role { case thumbnail, cover, queueCover, bar }
    let role: Role
    var scale: CGFloat = 1
    /// For the queue's: whether it is the one on show, and how much of its list is under the controls.
    var isShown = false
    var foot: CGFloat = 0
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
        case .queueCover: PlayerCoverZoom.queueCover = self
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
    var isShown = false
    var foot: CGFloat = 0

    func makeUIView(context: Context) -> PlayerZoomMarker { PlayerZoomMarker(role: role) }
    func updateUIView(_ marker: PlayerZoomMarker, context: Context) {
        let resized = marker.scale != scale && marker.window != nil
        marker.scale = scale
        marker.flight = flight
        marker.isShown = isShown
        marker.foot = foot
        if resized, role == .cover { flight?.coverResized(to: scale) }
    }
}

#else
@MainActor final class PlayerArtworkFlight {
    var showsSquareLoop = false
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

    /// The same in the queue, where it scrolls with the song. `foot` is how much of the queue's page
    /// the controls are over.
    func playerZoomQueueCover(isShown: Bool, foot: CGFloat) -> some View {
        #if os(iOS)
        background { PlayerZoomMarkerView(role: .queueCover, isShown: isShown, foot: foot).allowsHitTesting(false).accessibilityHidden(true) }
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
