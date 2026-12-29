import SwiftUI

#if os(iOS)
import UIKit

/// Where the phone's queue page is scrolled to. It rests with the song playing at the top, below the
/// songs played before it. SwiftUI's list can't be told to begin there, nor to stay where it is as
/// a song is added above, so this asks the `UICollectionView` it is made of. Without one, the page
/// begins at the oldest song and scrolls as any list does.
@MainActor
final class QueueScroll {
    /// What the page draws differently on the way.
    struct Place: Equatable {
        /// How much of the "History" heading has come down.
        var history: CGFloat = 0
        /// The song has gone off the top, and the toggles stay there.
        var isPastSong = false
        /// How much of the queue is still to come below what is in sight, up to `fade`.
        var below = fade
        /// How far the songs have gone up under the heading over them, up to `topFade`.
        var above: CGFloat = 0

        /// How far the last rows in sight fade out.
        static let fade: CGFloat = 36
        /// The first ones, under a heading, over less, as in Music.
        static let topFade: CGFloat = 12
    }

    private weak var list: UICollectionView?
    private var sizes: NSKeyValueObservation?
    /// The rows before the song's: History's, with room for its heading.
    private var rowsAbove = 0
    /// What that is about to be, and how many rows the list has once it is. Until then the list is
    /// still the one it was: counted ahead of it, the song was taken to be a row further down, and
    /// History's heading flashed over it with every skip.
    private var coming: (rowsAbove: Int, rows: Int)?
    private var changes = 0
    private var last = Place()
    /// How high the song's row is.
    var header: CGFloat = 0
    /// And the toggles with "Up Next".
    var bar: CGFloat = 0
    /// How far below the top the song is to be, until a finger scrolls the page.
    private var wanted: CGFloat? = 0
    /// The rows are closing up over one that was taken out.
    private(set) var closesUp = false
    private var slide: CADisplayLink?
    /// The list goes somewhere by itself during a slide: with rows that changed it puts those in sight
    /// back where they were, after it has said how long it is now. That was to be seen for a frame, so
    /// before each one is sent off the list does what it has to and is put in its place after that.
    /// Not by observing its layer: that calls while the layer is locked, SwiftUI's drawing thread waits
    /// for the layer with SwiftUI locked, and moving the list needs SwiftUI. The app stood still.
    private var lastWord: UIUpdateLink?
    /// What is left to do once the slide is over, or was cut short.
    private var afterSlide: () -> Void = {}
    /// How many rows the list had when a song further on in it was picked: until they have changed
    /// it still is the old queue.
    private var rowsBefore: Int?
    /// The page is on its way back to the song from further on in the queue.
    private(set) var comesDown = false
    /// What is added to the end of the list meanwhile.
    private var room: CGFloat = 0
    /// How often the page was put in its place since the main thread last had nothing else to do.
    private var corrections = 0
    /// It is being put in its place once more after that, and not again after this.
    private var isLastTry = false
    /// Told where the page is when that changes without it being scrolled.
    var moved: (Place) -> Void = { _ in }
    private var lastBelow: CGFloat = 0
    private var lastHeading: CGFloat = 0
    private var lastOffset: CGFloat = 0
    /// It has been put there: before that nothing is where it belongs.
    private var isReady = false

    /// The top of the song's row in the list. The rows above it that haven't been on screen are only
    /// as high as the list supposes, so it isn't theirs added up.
    private var song: CGFloat? {
        guard let list, list.numberOfSections > 0, rowsAbove < list.numberOfItems(inSection: 0) else { return nil }
        return list.layoutAttributesForItem(at: IndexPath(item: rowsAbove, section: 0))?.frame.minY
    }

    func attach(_ list: UICollectionView) {
        guard list !== self.list else { return }
        self.list = list
        wanted = 0
        isReady = false
        sizes = list.observe(\.contentSize) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.settle() }
        }
        QueueLanding.install(on: list, for: self)
        settle()
    }

    /// How far below the top of the page the song is; less than nothing once it has gone off it.
    var down: CGFloat? {
        guard isReady, let list, let song else { return nil }
        return song - list.contentOffset.y
    }

    /// The song stays where it is on the screen. Unless `holdsSong`: when a song is taken out by hand,
    /// what is under it closes up, the one playing with it, as in any list.
    func willChange(rowsAbove count: Int, holdsSong: Bool = true) {
        if holdsSong {
            if wanted == nil, let list, let song { wanted = song - list.contentOffset.y }
            // With History cleared from under it there is nothing left to hold it down there.
            if count == 0 { wanted = 0 }
        } else {
            closesUp = true
            if count == 0 { (last.history, last.above) = (0, 0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.closesUp = false
                self?.cameToRest()
            }
        }
        guard let list, list.numberOfSections > 0, isReady else { return rowsAbove = count }
        coming = (count, list.numberOfItems(inSection: 0) + count - rowsAbove)
        changes += 1
        let change = changes
        // The queue can change along with it, and then there is another number of rows.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.changes == change, self.coming != nil else { return }
            self.arrive()
            self.settle()
        }
    }

    private func arrive() {
        guard let coming else { return }
        rowsAbove = coming.rowsAbove
        self.coming = nil
        // Without this the heading of a History that has gone lay over the song.
        DispatchQueue.main.async { [weak self] in
            self?.follow()
        }
    }

    /// Scrolled, by a finger or by a song that is held at the edge.
    func letGo() {
        endSlide()
        wanted = nil
    }

    /// At the song again, it stays there whatever becomes of the rows.
    func cameToRest() {
        if let list, let song, abs(song - list.contentOffset.y) < 1 { wanted = 0 }
    }

    /// Whether this place in the window is where a heading lies over the rows.
    func isUnderHeading(_ point: CGPoint) -> Bool {
        guard let list else { return false }
        return list.convert(point, from: nil).y - list.contentOffset.y < (last.isPastSong ? bar : last.history)
    }

    /// As far down as the song can be and still be in sight whole, with `foot` of the page behind the controls.
    func lowestSong(over foot: CGFloat) -> CGFloat { (list?.bounds.height ?? 0) - foot - header }

    /// Back to where the page rests, at once: for when it is out of sight.
    func returnToSong() {
        guard let list else { return }
        endSlide()
        list.setContentOffset(list.contentOffset, animated: false)
        wanted = 0
        settle()
    }

    /// A song of the page was picked, and is about to play: the page goes to it. Left alone, the list
    /// keeps the rows in sight where they are as those before them go, and the song came to be
    /// halfway down with History over it. Music cuts to it. Here, from further on in the queue, it
    /// comes down over its songs from just off the top, and from History the page goes up to it.
    func comeToSong(glides: Bool) {
        endSlide()
        guard let list, let down, abs(down) >= 1 else { return wanted = 0 }
        list.setContentOffset(list.contentOffset, animated: false)
        rowsBefore = down < 0 ? list.numberOfItems(inSection: 0) : nil
        comesDown = down < 0
        // A short queue is only just long enough for the song to be at the top, and from any further on
        // the list went there by itself first.
        if comesDown {
            room = header
            list.contentInset.bottom += room
        }
        // From History past all of its songs, as in Music, and the further the longer. A hundred of them
        // would be a blur: no more than two pages of them go by.
        let from = min(max(down, -header), 2 * list.bounds.height)
        let over = 0.55 + 0.35 * min(1, max(0, from) / (2 * list.bounds.height))
        slide(from: glides ? from : 0, over: glides ? over : 0.1, speed: 7.7 / over, waits: true) {}
        // Along with the new song, in one go.
        if !comesDown { settle() }
    }

    /// On its way by itself. The rows are left as they are meanwhile.
    var isSliding: Bool { slide != nil }

    /// The page slides up until the song is at the top, and then `done`. As Music's does, measured
    /// frame by frame; the list's own way there goes by the clock, and left out its first half when
    /// the app was still busy with the alert before it.
    func slideToSong(done: @escaping () -> Void) {
        endSlide()
        guard let list, let down, abs(down) >= 1 else { return done() }
        list.setContentOffset(list.contentOffset, animated: false)
        list.isUserInteractionEnabled = false
        slide(from: down, over: 0.4, speed: 24, done: done)
    }

    /// The song goes from `down` below the top to the top, quickly at first and then ever slower.
    /// One that `waits` sets off when the app is done with the new song, which takes it a few frames.
    private func slide(from down: CGFloat, over duration: Double, speed: Double, waits: Bool = false, done: @escaping () -> Void) {
        wanted = down
        afterSlide = done
        if let list {
            let lastWord = UIUpdateLink(view: list)
            lastWord.addAction(to: .beforeCATransactionCommit) { [weak self, weak list] _, _ in
                guard let self, let list else { return }
                guard self.slide != nil else { return }
                list.window?.layoutIfNeeded()
                self.settle()
            }
            lastWord.requiresContinuousUpdates = true
            lastWord.isEnabled = true
            self.lastWord = lastWord
        }
        var time = 0.0, waited = 0.0
        var inTime = waits ? 0 : 2, last: CFTimeInterval?
        let link = CADisplayLink(target: Ticker { [weak self] link in
            guard let self, let list = self.list else { return link.invalidate() }
            let step = min(link.targetTimestamp - link.timestamp, 1.0 / 60)
            if let before = self.rowsBefore {
                waited += step
                guard waited > 0.1 || list.numberOfItems(inSection: 0) != before else { return }
                self.rowsBefore = nil
            }
            if inTime < 2 {
                let since = last.map { link.timestamp - $0 } ?? .infinity
                last = link.timestamp
                inTime = since < step * 1.5 ? inTime + 1 : 0
                waited += step
                if inTime < 2, waited < 0.2 { return }
                inTime = 2
            }
            // With rows that changed it can be on its way somewhere itself.
            if list.isScrollAnimating { list.stopScrollingAndZooming() }
            time += step
            let left = time < duration ? (1 + speed * time) * exp(-speed * time) : 0
            self.wanted = down * left
            self.settle()
            self.follow()
            if left == 0 { self.endSlide() }
        }, selector: #selector(Ticker.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        slide = link
    }

    /// The headings go along. SwiftUI doesn't say where the list is on every frame of the way, and
    /// History's stayed there with the song going under it.
    private func follow() {
        guard let list else { return }
        moved(place(at: list.contentOffset.y, heading: lastHeading, below: lastBelow + lastOffset - list.contentOffset.y))
    }

    private func endSlide() {
        guard let slide else { return }
        slide.invalidate()
        self.slide = nil
        lastWord?.isEnabled = false
        lastWord = nil
        rowsBefore = nil
        comesDown = false
        list?.contentInset.bottom -= room
        room = 0
        list?.isUserInteractionEnabled = true
        let done = afterSlide
        afterSlide = {}
        done()
    }

    private final class Ticker: NSObject {
        let action: (CADisplayLink) -> Void
        init(_ action: @escaping (CADisplayLink) -> Void) { self.action = action }
        @objc func tick(_ link: CADisplayLink) { action(link) }
    }

    private func settle() {
        guard let list, list.numberOfSections > 0 else { return }
        let rows = list.numberOfItems(inSection: 0)
        if let rowsBefore, rows == rowsBefore { return }
        if let coming {
            guard rows == coming.rows else { return }
            arrive()
        }
        guard let wanted, rows >= rowsAbove + 2, let song else { return }
        // Nor further down than there are songs above it: that is an empty screen.
        let scale = max(1, list.traitCollection.displayScale)
        let offset = (max(song - wanted, -list.adjustedContentInset.top) * scale).rounded() / scale
        // Rows the list hasn't sized yet can leave it too short for that at first. It sizes them as
        // it gets there, and this is asked again.
        if list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height >= offset - 1 { isReady = true }
        // The list only goes to whole pixels, and lays its rows out again each time it is told to go
        // anywhere, which brings it here again: asked for a place in between, it went round until
        // UIKit put an end to the app. So as near as it gets is there, and it isn't asked for ever.
        guard abs(list.contentOffset.y - offset) > 0.5 / scale, corrections < 8 else { return }
        if corrections == 0 {
            let isLastTry = isLastTry
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.corrections = 0
                guard !isLastTry else { return }
                self.isLastTry = true
                self.settle()
                self.isLastTry = false
            }
        }
        corrections += 1
        list.contentOffset.y = offset
    }

    /// `below` is how far the end of the queue is under the last of it that can be in sight.
    func place(at offset: CGFloat, heading: CGFloat, below: CGFloat) -> Place {
        lastBelow = below
        lastHeading = heading
        lastOffset = offset
        guard coming == nil else { return last }
        guard isReady, let list, let song else { return Place() }
        // Pulled on past its end, or its top, the page looks the way it does there. With anything
        // drawn differently SwiftUI lays the list out again, and UIKit then puts it back at its
        // end, under the finger: it jumped back and forth instead of stretching.
        let top = -list.adjustedContentInset.top
        let end = max(top, list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)
        let held = min(max(offset, top), end), below = below + offset - held, offset = held
        let down = song - offset
        let history = rowsAbove > 0 ? min(max(down, 0), heading) : 0
        let isPastSong = down <= -header
        // Nothing fades that is where it rests, nor the song itself as History comes down over it.
        let under = isPastSong ? -down - header : min(offset - top, down - heading)
        last = Place(history: history, isPastSong: isPastSong, below: min(max(below, 0), Place.fade),
                     above: isPastSong || history > 0 ? min(max(under, 0), Place.topFade) : 0)
        return last
    }

    /// A flick stops at the song, whichever way it comes, and it isn't left half off the screen.
    fileprivate func landing(of proposed: CGFloat) -> CGFloat {
        guard isReady, rowsAbove > 0, let list, let song else { return proposed }
        let now = list.contentOffset.y, top = -list.adjustedContentInset.top
        if (now > song + 1 && proposed < song) || (now < song - 1 && proposed > song) { return song }
        // A History of a song or two is all there or not at all.
        let isShort = song - top < header * 1.5
        if abs(proposed - song) < (isShort ? min(header, song - top) / 2 : header / 2) { return song }
        if isShort, proposed < song { return top }
        if proposed > song, proposed < song + header { return song + header }
        return proposed
    }
}

/// SwiftUI's lists take no `scrollTargetBehavior`, so this stands before the list's own delegate, to
/// which everything goes on as it came, and only has a say in where a flick ends.
private final class QueueLanding: NSObject, UICollectionViewDelegate {
    private weak var scroll: QueueScroll?
    private nonisolated(unsafe) weak var own: (any UICollectionViewDelegate)?
    private static let key = malloc(1)!

    static func install(on list: UICollectionView, for scroll: QueueScroll) {
        if let landing = list.delegate as? QueueLanding {
            landing.scroll = scroll
            return
        }
        guard let own = list.delegate else { return }
        let landing = QueueLanding()
        landing.scroll = scroll
        landing.own = own
        // The list doesn't hold its delegate, and this is nobody else's.
        objc_setAssociatedObject(list, key, landing, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        list.delegate = landing
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        own?.scrollViewWillEndDragging?(scrollView, withVelocity: velocity, targetContentOffset: targetContentOffset)
        if let scroll { targetContentOffset.pointee.y = scroll.landing(of: targetContentOffset.pointee.y) }
    }

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || own?.responds(to: selector) == true
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        own?.responds(to: selector) == true ? own : super.forwardingTarget(for: selector)
    }
}

/// In a row, for the list around it.
struct QueueListFinder: UIViewRepresentable {
    let scroll: QueueScroll?
    /// In the row of the song playing.
    var isSong = false

    func makeUIView(context: Context) -> Finder {
        let view = Finder()
        view.scroll = scroll
        view.isUserInteractionEnabled = false
        if isSong { Finder.song = view }
        return view
    }

    func updateUIView(_ view: Finder, context: Context) { view.scroll = scroll }

    final class Finder: UIView {
        weak var scroll: QueueScroll?
        fileprivate static weak var song: Finder?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, let list = QueueGrip.list(of: self) { scroll?.attach(list) }
        }
    }

    /// A finger on the song at the top of the page, where a pull brings the player down: in the
    /// list under it a pull brings up History.
    static func isSong(under touch: UITouch, in list: UIScrollView) -> Bool {
        guard let song = Finder.song, song.window != nil, song.isDescendant(of: list),
              song.bounds.contains(touch.location(in: song)) else { return false }
        return abs(song.convert(song.bounds, to: list).minY - list.contentOffset.y) < 2
    }
}
#endif
