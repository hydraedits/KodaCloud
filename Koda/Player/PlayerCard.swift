import SwiftUI

#if os(iOS)
import UIKit

/// Now Playing's swipe down, as Music's (#77).
///
/// Measured from screen recordings of Music on an iPhone. The player is one rigid card, as wide as
/// the screen: it goes down exactly as far as the finger does, and never sideways, smaller or
/// tilted. The page behind it stays where it is and brightens. Let go, the card closes up into the
/// mini-player on one spring, carrying the cover to the thumbnail.
///
/// UIKit's zoom has its own idea of all three (it shrinks the page and lets it wander after the
/// finger) and turns down pulls it doesn't think are vertical, so it only opens the player.
/// Here nothing follows anything: during a pull a single view moves, and on release every part is
/// in the same two spring animations, one for the way down and one for the size, so the cover
/// cannot come away from its card.
@MainActor
final class PlayerCard: NSObject, UIGestureRecognizerDelegate {
    /// Measured from the mini-player's title in every frame of a recording of Music. Let go of
    /// slowly, its card is on a critically damped spring of this response, within a tenth of a point.
    private static let response = 0.345
    /// The fastest start, in distances a second, that such a spring takes without overshooting.
    private static let fastestStart = 2 * CGFloat.pi / CGFloat(response) * 0.95
    /// Flicked down, Music's card keeps the finger's speed on a spring of the same response with
    /// this much bounce (a damping of 0.80): it went 9 points past its place and came back.
    private static let bounce: CGFloat = 0.2
    /// The finger's speeds between which that bounce comes in.
    private static let flick: ClosedRange<CGFloat> = 700...1500
    /// How long the card takes to be down, within a point or two, any bounce included.
    private static let landed = 0.42
    /// How dark Music makes the page behind an open player.
    private static let dimming: CGFloat = 0.4

    private weak var player: UIViewController?
    private weak var flight: PlayerArtworkFlight?
    /// What the finger moves: the view the player is presented in, with nothing else in it, or
    /// `picture` in its place.
    private weak var stage: UIView?
    /// The page as a still. The opening is over to the eye in a third of a second, but UIKit keeps
    /// its transition for a whole one, and until then what is on screen is its own copy of the
    /// page, which doesn't move with the view it is in: the cover went down and the page stayed.
    private var picture: UIView?
    private var dim: UIView?
    private var isLifted = false
    /// Asks for 120 Hz from when the card is picked up until it is down or has landed. iOS gives a
    /// finger that only for about half a second and then goes to 60, unless something asks: on the
    /// owner's iPhone 14 Pro Max 9 % of the frames of a fast pull came at 120 without this and 86 %
    /// with it, and the spring back up was at 60 too (#77).
    private var fullRate: UIUpdateLink?
    private var liftTime: CFTimeInterval = 0
    private(set) var isClosing = false
    /// Where the card was when the finger caught it, on its way back up.
    private var caught: CGFloat = 0
    private var motion = 0
    /// Made as the card is picked up, so that letting go has nothing left to build.
    private var line: UIHostingController<AnyView>?
    /// The same in white, in the light appearance: the player's card is dark until it is glass.
    private var darkLine: UIHostingController<AnyView>?
    private var fill: UIHostingController<MeshBackground>?

    private weak var touchedScroll: UIScrollView?
    /// On the song at the top of the queue, whose list goes on above it.
    private var isOnQueueSong = false
    private var touchTime: TimeInterval = 0
    /// How far down the screen the finger came down.
    private var touchY: CGFloat = 0

    func install(on player: UIViewController, flight: PlayerArtworkFlight) {
        guard self.player !== player, let view = player.viewIfLoaded else { return }
        self.player = player
        self.flight = flight
        let pan = CardPan(target: self, action: #selector(drag))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    /// SwiftUI's own gesture on the row of buttons at the foot of the player begins the moment a
    /// finger lands there, buttons or not, which ruled the pull out before it had moved: every
    /// swipe from there did nothing. Only UIKit's scrolling and long presses rule it out now.
    /// A pull that begins still cancels the button under it.
    private final class CardPan: UIPanGestureRecognizer {
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool {
            (other is UIPanGestureRecognizer || other is UILongPressGestureRecognizer) && super.canBePrevented(by: other)
        }
    }

    // MARK: Which touches move the card

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // A finger that comes down before the card has arrived has nothing to pull, however long it stays.
        guard let view = player?.viewIfLoaded, flight?.hasSettled == true else { return false }
        touchTime = touch.timestamp
        touchY = touch.location(in: nil).y
        touchedScroll = nil
        isOnQueueSong = false
        // The progress and volume bars keep the finger that lands on them.
        for bar in PlayerCoverZoom.bars.allObjects where bar.window != nil && bar.isDescendant(of: view) {
            if bar.bounds.contains(touch.location(in: bar)) { return false }
        }
        // And so do the lines that move a song in the queue.
        if touch.view is QueueGrip.GripView { return false }
        var next = touch.view
        while let inner = next, inner !== view {
            if let scroll = inner as? UIScrollView, scroll.isScrollEnabled,
               scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height {
                touchedScroll = scroll
                isOnQueueSong = QueueListFinder.isSong(under: touch, in: scroll)
                break
            }
            next = inner.superview
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let player, !isClosing, player.presentedViewController == nil,
              let pan = recognizer as? UIPanGestureRecognizer else { return false }
        // Off the lists nothing else wants the finger, so whichever way it sets off it has the
        // card, which waits for it to turn down. Judging the first few points instead is what
        // left some swipes doing nothing.
        guard let scroll = touchedScroll else { return true }
        let velocity = pan.velocity(in: pan.view)
        let isAtTop = isOnQueueSong || scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 0.5
        // A row held first is being moved, not the card.
        let wasHeld = ProcessInfo.processInfo.systemUptime - touchTime > 0.4
        return isAtTop && !wasHeld && velocity.y > abs(velocity.x)
    }

    /// Lyrics and the queue scroll once it is clear that the card isn't being pulled.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other === touchedScroll?.panGestureRecognizer
    }

    // MARK: Following the finger

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        guard let window = pan.view?.window, !isClosing else { return }
        switch pan.state {
        case .began, .changed:
            if pan.state == .began {
                // From where the finger is now, not from where it came down.
                pan.setTranslation(.zero, in: window)
                if isLifted { catchCard() }
            }
            guard isLifted || lift() else { return pan.setTranslation(.zero, in: window) }
            let offset = caught + pan.translation(in: window).y
            // Pushed up past the top it stays there, and comes down with the finger again at once.
            if offset < 0 { pan.setTranslation(CGPoint(x: 0, y: -caught), in: window) }
            move(to: max(offset, 0))
        case .ended, .cancelled, .failed:
            guard isLifted else { return }
            let speed = pan.state == .ended ? pan.velocity(in: window).y : 0
            // Where the finger got to. If the app was busy as it came down, a quick flick is over
            // before the card has been drawn anywhere else, and went for nothing.
            if pan.state == .ended { move(to: max(caught + pan.translation(in: window).y, 0)) }
            let offset = stage?.transform.ty ?? 0
            let landing = offset + speed * 0.17
            // A finger that came down low has little screen left to pull through: a swipe from the
            // buttons at the foot of the player ran out of it and sprang back.
            let height = window.bounds.height
            let enough = max(min(height * 0.25, (height - touchY) * 0.5), 40)
            if speed > -100, offset > 4, landing > enough {
                if !close(speed: speed) { settle(speed: speed) }
            } else {
                settle(speed: speed)
            }
        default: break
        }
    }

    private func lift() -> Bool {
        guard let player, let view = player.viewIfLoaded, let window = view.window, let flight,
              flight.hasSettled, let container = player.presentationController?.containerView, container !== window
        else { return false }
        flight.finishOpening()
        var top: UIView = container
        while let outer = top.superview, outer !== window { top = outer }
        var stage = container
        if player.transitionCoordinator != nil, let still = view.snapshotView(afterScreenUpdates: false) {
            let picture = UIView(frame: window.bounds)
            picture.isUserInteractionEnabled = false
            picture.accessibilityElementsHidden = true
            picture.addSubview(still)
            window.insertSubview(picture, aboveSubview: top)
            // Out of sight behind an empty mask, where it can still be touched.
            container.layer.mask = CALayer()
            self.picture = picture
            stage = picture
        }
        self.stage = stage
        isLifted = true
        liftTime = CACurrentMediaTime()
        caught = 0
        motion += 1
        flight.carryCover(in: stage, of: player)
        if let landing = PlayerCoverZoom.landing(in: window) {
            func draw(_ style: UIUserInterfaceStyle) -> UIHostingController<AnyView> {
                let line = UIHostingController(rootView: flight.line(Self.isInline(landing.bar, in: window)))
                line.safeAreaRegions = []
                line.overrideUserInterfaceStyle = style
                line.view.backgroundColor = .clear
                line.view.frame = CGRect(origin: .zero, size: landing.bar.size)
                line.view.layoutIfNeeded()
                return line
            }
            let style = window.traitCollection.userInterfaceStyle
            line = draw(style)
            darkLine = style == .light ? draw(.dark) : nil
        }
        // What is left of the card once the controls have faded: the background, drawn afresh. A
        // strip of the page stretched over it turned the card one flat colour, and with a tall
        // loop that was the colour of the art's top edge.
        let fill = UIHostingController(rootView: MeshBackground(palette: flight.palette, isAnimating: false))
        fill.safeAreaRegions = []
        fill.view.backgroundColor = .clear
        fill.view.frame = view.bounds
        fill.view.layoutIfNeeded()
        self.fill = fill

        // In the app's window, where the card goes as it closes (`closeUp`).
        let page = PlayerCoverZoom.sourceWindow ?? window
        let dim = UIView(frame: page.bounds)
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.backgroundColor = .black
        dim.alpha = Self.dimming
        dim.isUserInteractionEnabled = false
        if page === window { window.insertSubview(dim, belowSubview: top) } else { page.addSubview(dim) }
        self.dim = dim

        stage.layer.cornerCurve = .continuous
        stage.layer.cornerRadius = Self.radius(of: view)
        stage.clipsToBounds = true

        let rate = UIUpdateLink(view: window)
        rate.addAction { _, _ in }
        rate.requiresContinuousUpdates = true
        rate.preferredFrameRateRange = .init(minimum: 80, maximum: 120, preferred: 120)
        rate.isEnabled = true
        fullRate = rate
        return true
    }

    /// Whether this mini-player is the small one between the tab bar's buttons, each as wide as it is tall.
    private static func isInline(_ bar: CGRect, in window: UIWindow) -> Bool { bar.width < window.bounds.width - 2.5 * bar.height }

    private func endFullRate() {
        fullRate?.isEnabled = false
        fullRate = nil
    }

    /// The screen's own corners, as nearly as can be told: none to speak of on a phone with a Home button.
    private static func radius(of view: UIView) -> CGFloat {
        min(view.safeAreaInsets.top, view.bounds.width / 8)
    }

    private func move(to offset: CGFloat) {
        guard let stage else { return }
        stage.transform = CGAffineTransform(translationX: 0, y: offset)
        dim?.alpha = Self.dimming * (1 - min(1, offset / (stage.bounds.height * 0.65)))
    }

    /// The finger is back on a card that was returning to the top.
    private func catchCard() {
        guard let stage else { return }
        motion += 1
        caught = max(0, stage.layer.presentation()?.affineTransform().ty ?? stage.transform.ty)
        stage.layer.removeAllAnimations()
        dim?.layer.removeAllAnimations()
        move(to: caught)
    }

    private static func start(_ speed: CGFloat, over distance: CGFloat) -> CGFloat {
        abs(distance) < 1 ? 0 : min(max(speed / distance, 0), fastestStart)
    }

    private func settle(speed: CGFloat) {
        guard let stage else { return }
        motion += 1
        let id = motion
        UIView.animate(springDuration: Self.response, bounce: 0,
                       initialSpringVelocity: Self.start(speed, over: -stage.transform.ty),
                       options: [.allowUserInteraction]) {
            self.move(to: 0)
        } completion: { [weak self] _ in
            guard let self, self.motion == id, !self.isClosing else { return }
            self.putDown()
        }
    }

    private func putDown() {
        isLifted = false
        endFullRate()
        stage?.layer.cornerRadius = 0
        stage?.clipsToBounds = false
        if let picture {
            player?.presentationController?.containerView?.layer.mask = nil
            // The page draws its own cover again before the picture goes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { picture.removeFromSuperview() }
            self.picture = nil
        }
        dim?.removeFromSuperview()
        dim = nil
        line = nil
        darkLine = nil
        fill = nil
        flight?.putCoverBack()
    }

    // MARK: Closing up into the mini-player

    /// Closes the player from wherever its card is. False if it can't be closed this way just
    /// now, as with a sheet over it.
    func close(speed: CGFloat = 0) -> Bool {
        guard let player, let flight, player.viewIfLoaded?.window != nil, player.presentedViewController == nil
        else { return false }
        guard !isClosing else { return true }
        guard isLifted || lift() else {
            guard !flight.hasSettled else { return false }
            flight.whenOpen = { [weak self] in _ = self?.close(speed: speed) }
            return true
        }
        if stage?.layer.animationKeys()?.isEmpty == false { catchCard() }
        isClosing = true
        // The page is pictured below without its cover, which it takes a frame or two to hide.
        let wait = 0.034 - (CACurrentMediaTime() - liftTime)
        if wait > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { self.closeUp(speed: speed) }
        } else {
            closeUp(speed: speed)
        }
        return true
    }

    private func closeUp(speed: CGFloat) {
        guard let player, let view = player.viewIfLoaded, let window = view.window, let stage, let flight,
              let still = view.snapshotView(afterScreenUpdates: false) else {
            isClosing = false
            endFullRate()
            flight?.dismiss()
            return
        }
        let size = view.bounds.size
        let offset = stage.transform.ty
        // Only the place of Music's card bounces, never its size, so what goes down and what
        // closes up are two views: this one carries the card and the cover, and does the first.
        let carrier = UIView(frame: window.bounds)
        carrier.isUserInteractionEnabled = false
        carrier.accessibilityElementsHidden = true
        carrier.transform = CGAffineTransform(translationX: 0, y: offset)
        let card = UIView(frame: CGRect(origin: .zero, size: size))
        card.clipsToBounds = true
        card.layer.cornerCurve = .continuous
        card.layer.cornerRadius = stage.layer.cornerRadius

        func pin(_ part: UIView, scale: CGFloat = 1) {
            part.layer.anchorPoint = .zero
            part.layer.position = .zero
            part.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        // Music's card turns to glass while it is still taller than the bar. Without any, the tab
        // bar showed sharply through it for a moment, which looked like a flash.
        let glass = UIVisualEffectView(effect: nil)
        glass.frame = card.bounds
        glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        glass.cornerConfiguration = .capsule()
        card.addSubview(glass)
        // Everything on the card is in the glass. Text there is tinted by what is behind it, as the
        // mini-player's is: drawn over the glass instead, the artist and the E stayed grey until
        // the real ones took their place, and changed brightness in that one frame (#77).
        let content = glass.contentView
        // In the dark the mini-player's own glass comes out a shade darker than the same glass here.
        let shade = UIView(frame: card.bounds)
        shade.autoresizingMask = glass.autoresizingMask
        shade.backgroundColor = .black
        shade.alpha = 0
        content.addSubview(shade)
        let fill = self.fill?.view
        if let fill {
            fill.frame = card.bounds
            pin(fill)
            content.addSubview(fill)
        }
        still.frame = card.bounds
        pin(still)
        content.addSubview(still)
        carrier.addSubview(card)
        // In the app's window, not the player's: the card makes way for the real mini-player in one
        // frame, and changes in two windows can reach the screen a frame apart. In about one closing
        // in five there was no mini-player at all for that frame (#77).
        (PlayerCoverZoom.sourceWindow ?? window).addSubview(carrier)

        let landing = UIAccessibility.isReduceMotionEnabled ? nil : PlayerCoverZoom.landing(in: window)
        let line = self.line?.view, darkLine = self.darkLine?.view
        if let landing {
            for line in [line, darkLine].compactMap({ $0 }) {
                line.frame = CGRect(origin: .zero, size: landing.bar.size)
                pin(line, scale: size.width / landing.bar.width)
                line.alpha = 0
                content.addSubview(line)
            }
        }
        let loop = landing.flatMap { _ in flight.loopRect(in: player) }
        let cover = landing.flatMap { _ in flight.launchCover(from: player, in: carrier, leaving: stage) }
        // The page's picture has the moving cover in it. It goes from there as its copy sets off,
        // or there would be two.
        var hole: UIView?
        if var loop, cover != nil {
            // All of a tall loop, which its copy is only a square of: what was left above it had a hard edge.
            if flight.fullArt == .tall { loop = CGRect(x: 0, y: 0, width: size.width, height: loop.maxY) }
            let mask = UIView(frame: still.bounds), middle = UIView(frame: loop)
            let below = CGRect(x: 0, y: loop.maxY, width: size.width, height: max(size.height - loop.maxY, 0))
            let sides = [CGRect(x: 0, y: 0, width: size.width, height: loop.minY), below,
                         CGRect(x: 0, y: loop.minY, width: loop.minX, height: loop.height),
                         CGRect(x: loop.maxX, y: loop.minY, width: size.width - loop.maxX, height: loop.height)]
            for part in sides.map({ UIView(frame: $0) }) + [middle] {
                part.backgroundColor = .black
                mask.addSubview(part)
            }
            still.mask = mask
            hole = middle
        }
        // The player's window over it goes a frame later, for the same reason: the other way round
        // the page could be bare for a frame.
        let container = player.presentationController?.containerView
        let picture = self.picture
        self.picture = nil
        func uncover() {
            container?.isHidden = true
            picture?.removeFromSuperview()
        }
        if let fullRate, PlayerCoverZoom.sourceWindow != nil {
            var frames = 0
            fullRate.addAction(to: .beforeCATransactionCommit) { _, _ in
                frames += 1
                if frames == 2 { uncover() }
            }
        } else {
            uncover()
        }
        let dim = self.dim
        self.dim = nil

        let end = landing?.bar.minY ?? size.height
        func closeUp(into landing: (thumbnail: CGRect, bar: CGRect)) {
            card.frame = CGRect(x: landing.bar.minX, y: 0, width: landing.bar.width, height: landing.bar.height)
            card.layer.cornerRadius = landing.bar.height / 2
            let scale = CGAffineTransform(scaleX: landing.bar.width / size.width, y: landing.bar.width / size.width)
            still.transform = scale
            fill?.transform = scale
            for line in [line, darkLine].compactMap({ $0 }) {
                line.transform = .identity
                line.bounds.size = landing.bar.size
            }
            cover?.land(on: landing.thumbnail.offsetBy(dx: 0, dy: -landing.bar.minY))
        }
        flight.isLanding = landing != nil && line != nil
        if flight.isLanding { flight.coverBar() }
        let distance = end - offset
        let bounce = landing == nil ? 0 : Self.bounce * min(max((speed - Self.flick.lowerBound) / (Self.flick.upperBound - Self.flick.lowerBound), 0), 1)
        // Let go of just above the bar, a fast finger would throw the card off the screen.
        let start = bounce == 0 || distance < 1 ? Self.start(speed, over: distance)
            : min(speed, (distance + 60) * 2 * .pi / Self.response) / distance
        UIView.animate(springDuration: Self.response, bounce: bounce, initialSpringVelocity: start, options: [.allowUserInteraction]) {
            if landing == nil, UIAccessibility.isReduceMotionEnabled {
                carrier.alpha = 0
            } else {
                carrier.transform = CGAffineTransform(translationX: 0, y: end)
            }
        }
        UIView.animate(springDuration: Self.response, bounce: 0, options: [.allowUserInteraction]) {
            if let landing { closeUp(into: landing) }
        }
        flight.landingCard = carrier
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) { dim?.alpha = 0 } completion: { _ in
            dim?.removeFromSuperview()
        }
        if landing != nil {
            UIView.animate(withDuration: 0.07, delay: 0, options: [.curveLinear]) { (darkLine ?? line)?.alpha = 1 }
            UIView.animate(withDuration: 0.12, delay: 0.02, options: [.curveLinear]) { still.alpha = 0 }
            if flight.fullArt == .tall {
                UIView.animate(withDuration: 0.08, delay: 0, options: [.curveLinear]) { hole?.alpha = 0 }
            } else {
                // Its copy is exactly over it.
                hole?.alpha = 0
            }
            // Ready behind the colours before they clear, which Music's do from 0.09 s to 0.27 s.
            UIView.animate(withDuration: 0.08, delay: 0, options: [.curveLinear]) { glass.effect = UIGlassEffect() }
            if window.traitCollection.userInterfaceStyle == .dark {
                UIView.animate(withDuration: 0.25, delay: 0.12, options: [.curveLinear]) { shade.alpha = 0.08 }
            }
            UIView.animate(withDuration: 0.18, delay: 0.09, options: [.curveLinear]) {
                fill?.alpha = 0
            }
            // White to black in the light appearance, quickly and as the card is halfway from dark
            // to light. Faded along with it the title was grey on grey, all but gone for a tenth
            // of a second (#77).
            if let darkLine {
                UIView.animate(withDuration: 0.05, delay: 0.16, options: [.curveLinear]) {
                    darkLine.alpha = 0
                    line?.alpha = 1
                }
            }
        }

        // The player goes only once the card is down. iOS puts the mini-player's glass back as it
        // leaves, and no mask of ours hides that: gone at once, an empty second pill waited at the
        // foot of the screen and showed through the card's glass (#77). The page answers all the
        // same, as `PlayerWindow` lets touches through once the player is hidden.
        //
        // That glass is seen in the very frame the card goes. The two are drawn alike, but one
        // over the other is a third brighter: with the card cleared over the real bar instead, the
        // pill lit up for a quarter of a second, and taking hold of it pulled the two apart.
        //
        // Closed within a second of opening, it has to wait for UIKit to finish with the opening too.
        var hasLeft = false, turn = 0
        func leave() {
            guard !hasLeft else { return }
            hasLeft = true
            guard flight.prepareBar(under: carrier) else { return }
            let hidden = PlayerCoverZoom.hiddenGlass()
            // iOS shows it again whenever it gets to it, often after this frame's turn below: the card
            // then left a frame late, or several with the app busy, and the pill and its text lit up
            // by half for that long. Clear until the card is taken away, it can come back at any time.
            flight.clearGlass(hidden)
            flight.dismiss()
            guard let rate = fullRate else { return flight.finishLanding(carrier) }
            var frames = 0
            rate.addAction(to: .beforeCATransactionCommit) { [weak flight] link, _ in
                guard let flight, flight.landingCard === carrier else { return link.isEnabled = false }
                frames += 1
                // The title and cover take a frame to be drawn.
                guard frames > 20 || (frames > 1 && (hidden.isEmpty || hidden.contains { !$0.isHidden })) else { return }
                link.isEnabled = false
                flight.finishLanding(carrier)
            }
        }
        func land() {
            turn += 1
            let mine = turn
            DispatchQueue.main.asyncAfter(deadline: .now() + (landing == nil ? 0 : Self.landed)) { [weak player] in
                guard turn == mine else { return }
                if player?.transitionCoordinator?.animate(alongsideTransition: nil, completion: { _ in
                    DispatchQueue.main.async { leave() }
                }) != true { leave() }
            }
        }
        // The page answers already while the card comes down, and scrolling it, or a tap on Home or
        // Search, moves or reshapes the mini-player. The card came down where it had been and then
        // jumped to it (#77), so it goes on to the new place from wherever it is.
        if var goal = landing {
            let lines = [self.line, self.darkLine].compactMap { $0 }
            fullRate?.addAction { [weak flight, weak window] link, _ in
                guard let flight, let window, flight.landingCard === carrier else { return link.isEnabled = false }
                guard let now = PlayerCoverZoom.landing(in: window),
                      abs(now.bar.minY - goal.bar.minY) + abs(now.bar.minX - goal.bar.minX) + abs(now.bar.width - goal.bar.width) > 1 else { return }
                let wasInline = Self.isInline(goal.bar, in: window), isInline = Self.isInline(now.bar, in: window)
                goal = now
                UIView.animate(springDuration: Self.response, bounce: 0, options: [.allowUserInteraction]) {
                    carrier.transform = CGAffineTransform(translationX: 0, y: now.bar.minY)
                    closeUp(into: now)
                }
                if isInline != wasInline {
                    withAnimation(.smooth(duration: 0.25)) { lines.forEach { $0.rootView = flight.line(isInline) } }
                }
                if !hasLeft { land() }
            }
        }
        land()
    }
}
#endif
