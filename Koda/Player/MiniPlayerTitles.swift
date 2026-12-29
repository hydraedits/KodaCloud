import KodaCore
import SwiftUI

#if os(iOS)
import UIKit

/// The mini-player's title with those of the songs either side, which slide under a finger as in
/// Music while the cover stays where it is.
///
/// Drawn by Core Animation rather than SwiftUI: letting go starts the next song, and swapping the
/// audio held the main thread for long enough to drop frames out of SwiftUI's slide (#77). This
/// one is handed over whole before the song is changed, and runs on whatever the app is doing.
struct MiniPlayerTitles: UIViewRepresentable {
    struct Songs: Equatable {
        var before: Song?
        var current: Song?
        var after: Song?
    }

    let songs: Songs
    let slide: MiniPlayerSlide
    /// Now Playing is over it.
    let isCovered: Bool

    /// How far the soft edges reach out on both sides of the titles.
    static let fade: CGFloat = 8

    func makeUIView(context: Context) -> TitleStrip {
        let strip = TitleStrip()
        slide.strip = strip
        return strip
    }

    func updateUIView(_ strip: TitleStrip, context: Context) {
        slide.strip = strip
        strip.show(songs)
        strip.isCovered = isCovered
    }
}

/// Ties the finger on the bar to the titles in it.
@MainActor
final class MiniPlayerSlide {
    fileprivate(set) weak var strip: TitleStrip?
}

final class TitleStrip: UIView {
    private struct Cell {
        var song: Song?
        let view: TitleView
    }

    /// Holds the titles a width apart, each at a place of its own that it keeps when the song
    /// beside becomes the current one: only the rail moves, and nothing jumps over.
    private let rail = UIView()
    private var cells: [Int: Cell] = [:]
    private var place = 0
    private var offset: CGFloat = 0
    /// Where the titles were when the finger took them.
    private var caught: CGFloat = 0
    private var motion = 0
    /// The slide has been let go of but the player hasn't been told yet.
    private var isChanging = false
    private var latest: MiniPlayerTitles.Songs?
    /// The titles either side are in sight only while they slide. Always there, the next one showed
    /// beside the play button as the pill grew, before its own place had moved out (#77).
    private var isSliding = false { didSet { showNeighbours() } }
    private let edges = SoftEdges(start: MiniPlayerTitles.fade, end: MiniPlayerTitles.fade)
    /// Without it iOS lets a finger's 120 Hz go after about half a second.
    private var fullRate: UIUpdateLink?

    private var stride: CGFloat { bounds.width }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        rail.layer.anchorPoint = .zero
        addSubview(rail)
        mask = edges
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ songs: MiniPlayerTitles.Songs) {
        latest = songs
        guard !isChanging else { return }
        set(songs.before, at: place - 1, hides: true)
        set(songs.current, at: place, hides: false)
        set(songs.after, at: place + 1, hides: true)
        for key in cells.keys where abs(key - place) > 1 { cells.removeValue(forKey: key)?.view.removeFromSuperview() }
        showNeighbours()
    }

    private func showNeighbours() {
        for (key, cell) in cells { cell.view.isHidden = key != place && !isSliding }
        pace()
    }

    /// Only the title in the middle scrolls, and one that slides out of it carries on until it is gone.
    private func pace() {
        guard !isSliding else { return }
        for (key, cell) in cells { cell.view.pace.runs = key == place && !isStill }
    }

    private var isStill = false { didSet { if isStill != oldValue { pace() } } }

    /// Now Playing's card comes back down with the title at its start, so that is where this one has
    /// to be. It goes there once the card is over it.
    var isCovered = false {
        didSet {
            guard isCovered != oldValue else { return }
            guard isCovered else { return isStill = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                if let self, self.isCovered { self.isStill = true }
            }
        }
    }

    /// For a copy of the pill, whose title goes on scrolling as this one does.
    func paceForCopy() -> TitlePace { TitlePace(following: cells[place]?.view.pace) }

    private func set(_ song: Song?, at place: Int, hides: Bool) {
        // With no song at all the bar still says so.
        guard song != nil || !hides else {
            cells.removeValue(forKey: place)?.view.removeFromSuperview()
            return
        }
        if var cell = cells[place] {
            if cell.song != song {
                cell.view.show(song)
                cell.song = song
                cells[place] = cell
            }
        } else {
            let view = TitleView()
            view.show(song)
            cells[place] = Cell(song: song, view: view)
            UIView.performWithoutAnimation {
                rail.addSubview(view)
                lay(view, at: place)
            }
        }
        cells[place]?.view.accessibilityElementsHidden = hides
    }

    private func lay(_ view: UIView, at place: Int) {
        let fade = MiniPlayerTitles.fade
        view.frame = CGRect(x: CGFloat(place) * stride + fade, y: 0, width: max(stride - 2 * fade, 0), height: bounds.height)
        // Now, in iOS's own animation if there is one.
        view.layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard edges.frame != bounds else { return }
        edges.frame = bounds
        edges.layoutIfNeeded()
        for (place, cell) in cells { lay(cell.view, at: place) }
        move(to: offset)
    }

    private func move(to offset: CGFloat) {
        self.offset = offset
        rail.transform = CGAffineTransform(translationX: offset - CGFloat(place) * stride, y: 0)
    }

    // MARK: Under the finger

    func take() {
        motion += 1
        isSliding = true
        let shown = rail.layer.presentation()?.affineTransform().tx ?? rail.transform.tx
        rail.layer.removeAllAnimations()
        caught = shown + CGFloat(place) * stride
        move(to: caught)
        guard fullRate == nil else { return }
        let rate = UIUpdateLink(view: self)
        rate.addAction { _, _ in }
        rate.requiresContinuousUpdates = true
        rate.preferredFrameRateRange = .init(minimum: 80, maximum: 120, preferred: 120)
        rate.isEnabled = true
        fullRate = rate
    }

    func drag(by distance: CGFloat) {
        let wanted = caught + distance
        // With nothing to show on that side they give a little and hold.
        move(to: hasNeighbour(wanted) ? min(max(wanted, -stride), stride) : wanted * 0.3)
    }

    private func hasNeighbour(_ offset: CGFloat) -> Bool { cells[place + (offset > 0 ? -1 : 1)] != nil }

    /// Lets the titles go. `change` is given whether it goes back and whether there was a title to
    /// slide in, once the slide is on its way.
    func letGo(distance: CGFloat, speed: CGFloat, change: @escaping (_ isBack: Bool, _ hadNeighbour: Bool) -> Void) {
        let far = caught + distance + speed * 0.17
        let isBack = far > 0
        let goes = abs(far) > stride * 0.5 && (offset == 0 || isBack == (offset > 0))
        let hadNeighbour = hasNeighbour(far)
        if goes, hadNeighbour {
            // The same picture, counted from the place it goes to.
            let step = isBack ? -1 : 1
            place += step
            offset += CGFloat(step) * stride
        }
        motion += 1
        let id = motion
        let start = abs(offset) < 1 ? 0 : min(max(speed / -offset, 0), 20)
        UIView.animate(springDuration: 0.35, bounce: 0, initialSpringVelocity: start, options: [.allowUserInteraction]) {
            self.move(to: 0)
        } completion: { [weak self] _ in
            guard let self, self.motion == id else { return }
            self.isSliding = false
            self.fullRate?.isEnabled = false
            self.fullRate = nil
        }
        guard goes else { return }
        isChanging = true
        // On its way to the display before the song changes.
        CATransaction.flush()
        DispatchQueue.main.async { [weak self] in
            change(isBack, hadNeighbour)
            guard let self else { return }
            self.isChanging = false
            // The new songs come with the bar's next update; this is for a change that made none.
            DispatchQueue.main.async { if let latest = self.latest { self.show(latest) } }
        }
    }
}

/// A song's title and artist, each on a line of its own (`MiniPlayerTitle`, in UIKit).
///
/// The width they have changes with the tab bar's, and it is Core Animation that takes them there.
/// SwiftUI works out each step on the main thread, and in between, the title on the screen can be
/// back where the last change began: a page being built, as when the tab is changed just after the
/// bar has grown, left it cut off at the small bar's width for half a second (#77).
private final class TitleView: UIView {
    let pace = TitlePace()
    private let title: LineView
    private let artist: LineView

    init() {
        title = LineView(.title, pace: pace)
        artist = LineView(.artist, pace: pace)
        super.init(frame: .zero)
        addSubview(title)
        addSubview(artist)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: TitleView, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ song: Song?) {
        title.show(MiniPlayerTitle.title(of: song), badge: song?.isExplicit == true)
        artist.show(song.map(MiniPlayerTitle.artist))
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let heights = [title, artist].map { $0.measure() }
        let pixel = 1 / max(traitCollection.displayScale, 1)
        var y = ((bounds.height - heights.reduce(0, +)) / 2 / pixel).rounded() * pixel
        for (line, height) in zip([title, artist], heights) {
            line.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
            line.layoutIfNeeded()
            y += height
        }
    }
}

/// One line that fades out at the end of its space, with its badge always in sight. The text is
/// laid out once, whole, and only what covers its end and the badge move (`FadingLine`).
private final class LineView: UIView {
    private let ticker = TickerLine()
    /// The text's own, as the badge isn't covered with it.
    private let space = UIView()
    private let cover = SoftEdges(start: 0, end: FadingLineMetrics.fade)
    private var text: AnyView?
    private var badge: (UIView & UIContentView)?
    private var whole = CGSize.zero

    init(_ part: TitlePace.Part, pace: TitlePace) {
        super.init(frame: .zero)
        ticker.keep(part, of: pace)
        addSubview(space)
        space.addSubview(ticker)
        space.mask = cover
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ text: (some View)?, badge hasBadge: Bool = false) {
        self.text = text.map { AnyView($0.lineLimit(1).fixedSize()) }
        ticker.show(self.text ?? AnyView(EmptyView()))
        badge?.removeFromSuperview()
        badge = nil
        guard hasBadge, let text else { return }
        // On the text's baseline.
        let view = UIHostingConfiguration {
            HStack(alignment: .lastTextBaseline, spacing: 0) {
                text.hidden().fixedSize().frame(width: 0).clipped()
                ExplicitBadge().font(MiniPlayerTitle.titleFont)
            }
        }.margins(.all, 0).makeContentView()
        view.backgroundColor = .clear
        addSubview(view)
        badge = view
    }

    /// Its height; none without a text.
    func measure() -> CGFloat {
        guard let text else { return 0 }
        whole = UIHostingController(rootView: text).sizeThatFits(in: CGSize(width: CGFloat.infinity, height: .infinity))
        return whole.height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let fade = FadingLineMetrics.fade, gap = FadingLineMetrics.gap
        let badgeSize = badge?.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize) ?? .zero
        let room = bounds.width - (badge == nil ? 0 : badgeSize.width + gap)
        // Without a badge up to the end of the space: a line still on its way there has its copy behind it.
        let shown = max(badge == nil ? room : min(whole.width + fade, room), 0)
        space.frame = bounds
        // Letters reach out past their line, and those that scroll away fade out under the soft
        // edge of the titles.
        cover.frame = CGRect(x: -MiniPlayerTitles.fade, y: -4, width: shown + MiniPlayerTitles.fade, height: bounds.height + 8)
        cover.layoutIfNeeded()
        badge?.frame = CGRect(x: min(whole.width + gap, bounds.width - badgeSize.width), y: 0, width: badgeSize.width, height: bounds.height)
        badge?.layoutIfNeeded()
        UIView.performWithoutAnimation {
            ticker.frame = CGRect(origin: .zero, size: whole)
            ticker.layoutIfNeeded()
            ticker.fit(overflows: room < whole.width - 1)
        }
    }
}

/// Lets what it masks fade in and out at the ends. Made of views, so that it keeps up with the pill
/// as iOS animates its width; a mask of its own layer was at the new width at once.
private final class SoftEdges: UIView {
    private final class Fade: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }

        init(_ colors: [UIColor]) {
            super.init(frame: .zero)
            guard let layer = layer as? CAGradientLayer else { return }
            layer.startPoint = CGPoint(x: 0, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 0.5)
            layer.colors = colors.map(\.cgColor)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }

    private let leading = Fade([.clear, .black])
    private let middle = UIView()
    private let trailing = Fade([.black, .clear])
    private let start: CGFloat
    private let end: CGFloat

    init(start: CGFloat, end: CGFloat) {
        self.start = start
        self.end = end
        super.init(frame: .zero)
        middle.backgroundColor = .black
        for part in [leading, middle, trailing] { addSubview(part) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let start = min(start, bounds.width / 2), end = min(end, bounds.width - start)
        leading.frame = CGRect(x: 0, y: 0, width: start, height: bounds.height)
        middle.frame = CGRect(x: start, y: 0, width: bounds.width - start - end, height: bounds.height)
        trailing.frame = CGRect(x: bounds.width - end, y: 0, width: end, height: bounds.height)
    }
}

/// Swipe the song left for the next one, right for the one before, or the bar up for Now
/// Playing, as with Music's mini-player.
struct MiniPlayerSwipe: UIGestureRecognizerRepresentable {
    let slide: MiniPlayerSlide
    let open: () -> Void
    let change: (_ isBack: Bool, _ hadNeighbour: Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isSideways = false
        var hasOpened = false
        weak var slide: MiniPlayerSlide?
        let tap = UIImpactFeedbackGenerator(style: .light)

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let strip = slide?.strip else { return false }
            let move = pan.velocity(in: pan.view)
            guard abs(move.x) > abs(move.y) else { return move.y < 0 }
            // From the song: the buttons are only to be pressed.
            let start = pan.location(in: strip).x - pan.translation(in: strip).x
            return start < strip.bounds.width
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.slide = slide
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { context.coordinator.slide = slide }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard let strip = slide.strip else { return }
        let state = context.coordinator
        let move = pan.translation(in: pan.view?.window)
        switch pan.state {
        case .began:
            MiniPlayerHold.Layer.swipeBegan()
            let speed = pan.velocity(in: pan.view?.window)
            state.isSideways = abs(speed.x) > abs(speed.y)
            state.hasOpened = false
            if state.isSideways {
                pan.setTranslation(.zero, in: pan.view?.window)
                strip.take()
                state.tap.prepare()
            }
        case .changed:
            if state.isSideways {
                strip.drag(by: move.x)
            } else if !state.hasOpened, move.y < -Self.lift {
                // Once, and then not again until the finger is lifted.
                state.hasOpened = true
                open()
            }
        case .ended, .cancelled, .failed:
            guard state.isSideways else { return }
            state.isSideways = false
            let speed = pan.state == .ended ? pan.velocity(in: pan.view?.window).x : 0
            strip.letGo(distance: pan.state == .ended ? move.x : 0, speed: speed) { isBack, hadNeighbour in
                state.tap.impactOccurred()
                change(isBack, hadNeighbour)
            }
        default: break
        }
    }

    /// How far up a finger goes to open Now Playing.
    private static let lift: CGFloat = 18
}
#endif
