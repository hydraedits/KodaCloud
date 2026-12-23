import SwiftUI

/// A cover and the page that opens out of it, in one navigation stack.
struct CoverZoomID: Hashable {
    let route: Route
    let stack: Namespace.ID
}

#if os(iOS)
import UIKit

/// The zoom between a cover and its page, lined up on the page's own cover as Music does, so the
/// artwork travels between the two as one piece.
///
/// SwiftUI's `navigationTransition(.zoom)` fits the small cover to the whole page. The page's
/// large cover is another size in another place, so one faded into the other on the way, and
/// letting go of a slow swipe back showed both (#67). UIKit's zoom can be told which part of the
/// page the cover lines up with, but SwiftUI has no way to pass that on: the page sets UIKit's
/// zoom itself, over the one SwiftUI gave it.
@MainActor
final class CoverZoom {
    private let id: CoverZoomID
    private weak var activity: NavigationPageActivity?
    /// The cover this page opened from, to go back into the same one.
    private weak var source: CoverZoomSourceView?
    /// Where the touch that opened this page landed.
    private var origin = CGPoint.zero

    init(id: CoverZoomID, activity: NavigationPageActivity) {
        self.id = id
        self.activity = activity
    }

    /// Call as `page` is about to be pushed, once SwiftUI has given it its zoom.
    func lineUp(_ page: UIViewController) {
        guard let given = page.preferredTransition else { return }
        origin = LastTouch.location ?? .zero
        let options = UIViewController.Transition.ZoomOptions()
        options.alignmentRectProvider = { [weak self] in
            self?.coverRect(in: $0.zoomedViewController, from: $0.sourceView)
        }
        Self.allowBackWhileOpening(options)
        let zoom = UIViewController.Transition.zoom(options: options) { [weak self] in
            self?.sourceCard(for: $0.zoomedViewController)
        }
        // SwiftUI may have chosen something other than a zoom, such as for Reduce Motion.
        guard type(of: given) == type(of: zoom) else { return }
        page.preferredTransition = zoom
    }

    /// Lets a swipe that catches a page still opening go back for real, as it does in Music.
    ///
    /// UIKit treats SwiftUI's pages differently here: it only turns the opening around. The card
    /// is then not held to its cover, so it floated up to 140 pt behind when the page beneath was
    /// scrolled straight away (#67). This is UIKit's own switch for that, and it is private.
    /// Going back through public API mid-opening made the page jump to full size first. If iOS
    /// stops providing the switch it is skipped, and the page still goes back as SwiftUI does it.
    private static func allowBackWhileOpening(_ options: UIViewController.Transition.ZoomOptions) {
        let name = "_popPreemptsPushInSwiftUIEnabled"
        guard options.responds(to: NSSelectorFromString("set\(name):")) else { return }
        options.setValue(true, forKey: name)
    }

    var returnTarget: UIView? { source?.card }

    /// Keeps the page where it is as the Back button starts to close it.
    ///
    /// The page beneath waits a little smaller and grows back as this one closes. UIKit holds the
    /// closing card to its cover there from the first frame, so all of the difference that made to
    /// the cover's place showed at once: the page jumped up to 20 pt away from its cover, then
    /// slid back. This takes the same amount off the card for as long as there is any. A swipe
    /// back has no such jump: there the card follows the finger.
    func holdSteady(during transition: UIViewControllerTransitionCoordinator, in window: UIWindow) {
        let steady = SteadyCard()
        window.insertSubview(steady, at: 0)
        // Only here is the page beneath still small: UIKit is about to set it to its full size.
        let follows = transition.animate(alongsideTransition: { [weak self, weak steady] _ in
            guard let source = self?.source?.card else { return }
            steady?.follow(source)
        }, completion: { [weak steady] _ in steady?.finish() })
        if !follows { steady.finish() }
    }

    /// The page's cover, unless it has scrolled away or is another shape than `card` (a wide
    /// card opening a round portrait): then the whole page is fitted, as SwiftUI does.
    private func coverRect(in page: UIViewController, from card: UIView) -> CGRect? {
        guard let view = page.viewIfLoaded, let cover = activity?.cover, cover.isDescendant(of: view) else { return nil }
        var rect = cover.convert(cover.bounds, to: view)
        // Search hides the navigation bar that its pages show. A page opening there has the bar but
        // has not made room for it yet, so everything below it is about to move down.
        let top = view.safeAreaInsets.top
        if let stack = page.navigationController, !stack.isNavigationBarHidden, rect.minY >= top {
            rect.origin.y += max(0, stack.navigationBar.frame.maxY - top)
        }
        guard rect.height > 0, card.bounds.height > 0,
              view.bounds.intersection(rect).height > rect.height / 2,
              abs(rect.width / rect.height - card.bounds.width / card.bounds.height) < 0.05 else { return nil }
        return rect
    }

    /// The cover to open from and to go back into. The same album can show in two rows: the
    /// tapped one is nearest the touch, where SwiftUI takes whichever it finds first.
    private func sourceCard(for page: UIViewController) -> UIView? {
        let covers = CoverZoomSourceView.all.allObjects.filter { cover in
            cover.id == id && cover.isOnScreen && !(page.viewIfLoaded.map(cover.isDescendant(of:)) ?? false)
        }
        if source.map(covers.contains) != true {
            source = covers.min { $0.distance(to: origin) < $1.distance(to: origin) }
        }
        return source?.card
    }
}

/// Behind a cover that opens a page, to find that cover again when the zoom asks for it.
private struct CoverZoomSource: UIViewRepresentable {
    let id: CoverZoomID
    func makeUIView(context: Context) -> CoverZoomSourceView { CoverZoomSourceView(id: id) }
    func updateUIView(_ view: CoverZoomSourceView, context: Context) { view.id = id }
}

private final class CoverZoomSourceView: UIView {
    static let all = NSHashTable<CoverZoomSourceView>.weakObjects()
    var id: CoverZoomID

    init(id: CoverZoomID) {
        self.id = id
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        Self.all.add(self)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window { LastTouch.follow(window) }
    }

    /// The view SwiftUI's own zoom moves: the outermost one holding only this cover that is placed
    /// by its centre. The one around it is placed by its corner, and UIKit then set the card
    /// down beside its slot after a swipe back caught the opening halfway.
    var card: UIView {
        var card: UIView = self, view: UIView = self
        while let outer = view.superview, outer.bounds.size == bounds.size {
            if outer.layer.anchorPoint == CGPoint(x: 0.5, y: 0.5) { card = outer }
            view = outer
        }
        return card
    }

    /// On screen and showing. A list keeps the cells it has emptied, hidden where they last were,
    /// with their covers still in them. The card itself doesn't count: the zoom hides that one.
    var isOnScreen: Bool {
        guard let window, window.bounds.intersects(convert(bounds, to: window)) else { return false }
        return sequence(first: card, next: \.superview).dropFirst().allSatisfy { !$0.isHidden && $0.alpha > 0 }
    }

    func distance(to point: CGPoint) -> CGFloat {
        let frame = convert(bounds, to: nil)
        return hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
    }
}

/// Behind a page's own cover: the part of the page its zoom lines up with.
private struct CoverZoomTarget: UIViewRepresentable {
    @Environment(\.navigationPageActivity) private var page

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { page?.cover = view }
}

/// Takes the difference a smaller page beneath makes off the closing card (see `holdSteady`).
/// If UIKit ever builds its zoom another way, the card isn't found and is left alone.
private final class SteadyCard: UIView {
    private weak var source: UIView?
    private weak var card: UIView?
    /// Where the cover is drawn as the page starts to close.
    private var start = CGRect.zero
    /// The point the page beneath grows from.
    private var origin = CGPoint.zero
    private var link: UIUpdateLink?

    init() {
        super.init(frame: .zero)
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func follow(_ source: UIView) {
        guard let window else { return }
        self.source = source
        start = source.convert(source.bounds, to: window)
        setNeedsLayout()
    }

    /// UIKit makes the card once every page has been told, and draws it before anything put off
    /// until later could run. Layout comes between the two.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard card == nil, let source, let window else { return }
        let place = source.convert(source.bounds, to: window)
        guard place.width > 0, start.width < place.width * 0.999,
              let held = window.subviews.lazy.compactMap(\.subviews.first).last(where: {
                  $0.layer.animation(forKey: "match-position") != nil
                      && abs($0.center.x - place.midX) < 1 && abs($0.center.y - place.midY) < 1
              }),
              let card = held.subviews.first, card.transform.isIdentity else { return }
        self.card = card
        let scale = start.width / place.width
        origin = CGPoint(x: (start.midX - scale * place.midX) / (1 - scale), y: (start.midY - scale * place.midY) / (1 - scale))
        hold(scale: scale, place: place)
        let link = UIUpdateLink(view: window)
        link.addAction(to: .beforeCATransactionCommit) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.update() }
        }
        link.requiresContinuousUpdates = true
        link.isEnabled = true
        self.link = link
    }

    private func update() {
        guard let source, let window, let shown = source.layer.presentation(),
              let base = window.layer.presentation() else { return }
        let place = source.convert(source.bounds, to: window)
        guard place.width > 0 else { return }
        hold(scale: shown.convert(shown.bounds, to: base).width / place.width, place: place)
    }

    /// Worked out from the size of the page beneath, not from where its cover was last drawn:
    /// scrolling that page moves the cover too, and the card already follows that by itself.
    private func hold(scale: CGFloat, place: CGRect) {
        card?.transform = CGAffineTransform(translationX: (1 - scale) * (place.midX - origin.x),
                                            y: (1 - scale) * (place.midY - origin.y))
    }

    func finish() {
        link?.isEnabled = false
        card?.transform = .identity
        removeFromSuperview()
    }
}

/// Notes where each touch lands. It never recognizes anything, so it takes no touch from others.
private final class LastTouch: UIGestureRecognizer {
    private(set) static var location: CGPoint?

    static func follow(_ window: UIWindow) {
        guard !(window.gestureRecognizers ?? []).contains(where: { $0 is LastTouch }) else { return }
        let note = LastTouch()
        note.cancelsTouchesInView = false
        note.delaysTouchesEnded = false
        window.addGestureRecognizer(note)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        Self.location = touches.first?.location(in: nil)
        state = .failed
    }
}
#endif

extension View {
    /// Marks a cover that opens the page `id`, for that page's zoom to find.
    func coverZoomSource(_ id: CoverZoomID) -> some View {
        #if os(iOS)
        background { CoverZoomSource(id: id).allowsHitTesting(false).accessibilityHidden(true) }
        #else
        self
        #endif
    }

    /// Marks a page's own cover, which the cover it opened from turns into.
    func coverZoomTarget() -> some View {
        #if os(iOS)
        background { CoverZoomTarget().allowsHitTesting(false).accessibilityHidden(true) }
        #else
        self
        #endif
    }
}
