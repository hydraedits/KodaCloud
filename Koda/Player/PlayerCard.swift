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
/// in one spring animation, so the cover cannot come away from its card.
@MainActor
final class PlayerCard: NSObject, UIGestureRecognizerDelegate {
    /// Music's card was at 7, 23, 47, 65, 78, 87 and 92 % of its way in successive thirtieths of a
    /// second: a critically damped spring of this response.
    private static let response = 0.37
    /// The fastest start, in distances a second, that such a spring takes without overshooting.
    private static let fastestStart = 2 * CGFloat.pi / CGFloat(response) * 0.95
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
    private var liftTime: CFTimeInterval = 0
    private(set) var isClosing = false
    /// Where the card was when the finger caught it, on its way back up.
    private var caught: CGFloat = 0
    private var motion = 0
    /// Made as the card is picked up, so that letting go has nothing left to build.
    private var line: UIHostingController<AnyView>?
    /// The same in white, in the light appearance: the player's card is dark until it is glass.
    private var darkLine: UIHostingController<AnyView>?
    private var fill: UIView?

    private weak var touchedScroll: UIScrollView?
    private var touchTime: TimeInterval = 0

    func install(on player: UIViewController, flight: PlayerArtworkFlight) {
        guard self.player !== player, let view = player.viewIfLoaded else { return }
        self.player = player
        self.flight = flight
        flight.card = self
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    // MARK: Which touches move the card

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let view = player?.viewIfLoaded else { return false }
        touchTime = touch.timestamp
        touchedScroll = nil
        // The progress and volume bars keep the finger that lands on them.
        for bar in PlayerCoverZoom.bars.allObjects where bar.window != nil && bar.isDescendant(of: view) {
            if bar.bounds.contains(touch.location(in: bar)) { return false }
        }
        var next = touch.view
        while let inner = next, inner !== view {
            if let scroll = inner as? UIScrollView, scroll.isScrollEnabled,
               scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height {
                touchedScroll = scroll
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
        let isAtTop = scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 0.5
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
            guard isLifted || lift() else {
                // Caught while still opening: the pull counts from when the player arrives.
                pan.setTranslation(.zero, in: window)
                return
            }
            let offset = caught + pan.translation(in: window).y
            // Pushed up past the top it stays there, and comes down with the finger again at once.
            if offset < 0 { pan.setTranslation(CGPoint(x: 0, y: -caught), in: window) }
            move(to: max(offset, 0))
        case .ended, .cancelled, .failed:
            let speed = pan.state == .ended ? pan.velocity(in: window).y : 0
            guard isLifted else {
                if speed > 500 { flight?.whenOpen = { [weak self] in _ = self?.close(speed: speed) } }
                return
            }
            let offset = stage?.transform.ty ?? 0
            let landing = offset + speed * 0.17
            if speed > -100, offset > 4, landing > window.bounds.height * 0.25 {
                if !close(speed: speed) { settle(speed: speed) }
            } else {
                settle(speed: speed)
            }
        default: break
        }
    }

    private func lift() -> Bool {
        guard let player, let view = player.viewIfLoaded, let window = view.window, let flight,
              flight.hasOpened, let container = player.presentationController?.containerView, container !== window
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
                let line = UIHostingController(rootView: flight.line(landing.thumbnail.width < 28))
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
        // The colours at the very top of the page, above its controls: what is left of the card
        // once the controls have faded.
        let strip = CGRect(x: 0, y: 0, width: view.bounds.width, height: max(view.safeAreaInsets.top - 8, 12))
        fill = view.resizableSnapshotView(from: strip, afterScreenUpdates: false, withCapInsets: .zero)

        let dim = UIView(frame: window.bounds)
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.backgroundColor = .black
        dim.alpha = Self.dimming
        dim.isUserInteractionEnabled = false
        window.insertSubview(dim, belowSubview: top)
        self.dim = dim

        stage.layer.cornerCurve = .continuous
        stage.layer.cornerRadius = Self.radius(of: view)
        stage.clipsToBounds = true
        return true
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
            guard !flight.hasOpened else { return false }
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
            flight?.dismiss()
            return
        }
        let size = view.bounds.size
        let offset = stage.transform.ty
        let card = UIView(frame: CGRect(origin: CGPoint(x: 0, y: offset), size: size))
        card.isUserInteractionEnabled = false
        card.accessibilityElementsHidden = true
        card.clipsToBounds = true
        card.layer.cornerCurve = .continuous
        card.layer.cornerRadius = stage.layer.cornerRadius

        func pin(_ part: UIView, scale: CGFloat = 1) {
            part.layer.anchorPoint = .zero
            part.layer.position = .zero
            part.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        // Closed within a second of opening, the card is down before UIKit has finished with the
        // opening, and until then it keeps the mini-player hidden, glass and all: the card stands
        // in for it, on glass of its own.
        let opening = player.transitionCoordinator
        let glass = opening == nil ? nil : UIVisualEffectView(effect: nil)
        if let glass {
            glass.frame = card.bounds
            glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            glass.cornerConfiguration = .capsule()
            card.addSubview(glass)
        }
        let fill = self.fill
        if let fill {
            fill.frame = card.bounds
            fill.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            card.addSubview(fill)
        }
        still.frame = card.bounds
        pin(still)
        card.addSubview(still)
        window.addSubview(card)

        let landing = UIAccessibility.isReduceMotionEnabled ? nil : PlayerCoverZoom.landing(in: window)
        let line = self.line?.view, darkLine = self.darkLine?.view
        if let landing {
            for line in [line, darkLine].compactMap({ $0 }) {
                line.frame = CGRect(origin: .zero, size: landing.bar.size)
                pin(line, scale: size.width / landing.bar.width)
                line.alpha = 0
                card.addSubview(line)
            }
        }
        let cover = landing.flatMap { _ in flight.launchCover(from: player, over: card, offset: offset) }
        player.presentationController?.containerView?.isHidden = true
        picture?.removeFromSuperview()
        picture = nil
        let dim = self.dim
        self.dim = nil

        let end = landing?.bar.minY ?? size.height
        let animator = {
            guard let landing else {
                if UIAccessibility.isReduceMotionEnabled { card.alpha = 0 } else { card.frame.origin.y = size.height }
                return
            }
            card.frame = landing.bar
            card.layer.cornerRadius = landing.bar.height / 2
            still.transform = CGAffineTransform(scaleX: landing.bar.width / size.width, y: landing.bar.width / size.width)
            line?.transform = .identity
            darkLine?.transform = .identity
            cover?.land(on: landing.thumbnail)
        }
        flight.isLanding = landing != nil && line != nil
        var isDown = false, isGone = opening == nil
        UIView.animate(springDuration: Self.response, bounce: 0, initialSpringVelocity: Self.start(speed, over: end - offset),
                       options: [.allowUserInteraction]) {
            animator()
        } completion: { [weak flight] _ in
            isDown = true
            if isGone { flight?.finishLanding(card) }
        }
        flight.landingCard = card
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) { dim?.alpha = 0 } completion: { _ in
            dim?.removeFromSuperview()
        }
        if landing != nil {
            UIView.animate(withDuration: 0.07, delay: 0, options: [.curveLinear]) { (darkLine ?? line)?.alpha = 1 }
            UIView.animate(withDuration: 0.12, delay: 0.02, options: [.curveLinear]) { still.alpha = 0 }
            UIView.animate(withDuration: 0.2, delay: 0.17, options: [.curveLinear]) {
                fill?.alpha = 0
                glass?.effect = UIGlassEffect()
                if let darkLine {
                    darkLine.alpha = 0
                    line?.alpha = 1
                }
            }
        }

        // The player goes at once, under its picture, so the tabs answer straight away. Next turn:
        // the motion is on its way to the screen before SwiftUI takes the page apart.
        guard let opening, opening.animate(alongsideTransition: nil, completion: { [weak flight] _ in
            DispatchQueue.main.async {
                flight?.dismiss()
                // Time for the mini-player to be back on the screen.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    isGone = true
                    if isDown { flight?.finishLanding(card) }
                }
            }
        }) else {
            isGone = true
            DispatchQueue.main.async { flight.dismiss() }
            return
        }
    }
}
#endif
