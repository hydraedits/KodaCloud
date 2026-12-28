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
    }

    private weak var list: UICollectionView?
    private var sizes: NSKeyValueObservation?
    private var songsAbove = 0
    /// How high the song's row is.
    var header: CGFloat = 0
    /// How far below the top the song is to be, until a finger scrolls the page.
    private var wanted: CGFloat? = 0
    /// It has been put there: before that nothing is where it belongs.
    private var isReady = false

    /// The top of the song's row in the list. The rows above it that haven't been on screen are only
    /// as high as the list supposes, so it isn't theirs added up.
    private var song: CGFloat? {
        guard let list, list.numberOfSections > 0, songsAbove < list.numberOfItems(inSection: 0) else { return nil }
        return list.layoutAttributesForItem(at: IndexPath(item: songsAbove, section: 0))?.frame.minY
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

    /// The song stays where it is on the screen.
    func willChange(songsAbove count: Int) {
        if wanted == nil, let list, let song { wanted = song - list.contentOffset.y }
        // With History cleared from under it there is nothing left to hold it down there.
        if count == 0 { wanted = 0 }
        songsAbove = count
    }

    /// Scrolled, by a finger or by a song that is held at the edge.
    func letGo() { wanted = nil }

    /// At the song again, it stays there whatever becomes of the rows.
    func cameToRest() {
        if let list, let song, abs(song - list.contentOffset.y) < 1 { wanted = 0 }
    }

    private func settle() {
        guard let wanted, let list, list.numberOfSections > 0,
              list.numberOfItems(inSection: 0) >= songsAbove + 2, let song else { return }
        // Nor further down than there are songs above it: that is an empty screen.
        let offset = max(song - wanted, -list.adjustedContentInset.top)
        // Rows the list hasn't sized yet can leave it too short for that at first. It sizes them as
        // it gets there, and this is asked again.
        if list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height >= offset - 1 { isReady = true }
        if list.contentOffset.y != offset { list.contentOffset.y = offset }
    }

    func place(at offset: CGFloat, heading: CGFloat) -> Place {
        guard isReady, let song else { return Place() }
        let down = song - offset
        return Place(history: songsAbove > 0 ? min(max(down, 0), heading) : 0, isPastSong: down <= -header)
    }

    /// A flick stops at the song, whichever way it comes, and it isn't left half off the screen.
    fileprivate func landing(of proposed: CGFloat) -> CGFloat {
        guard isReady, songsAbove > 0, let list, let song else { return proposed }
        let now = list.contentOffset.y
        if (now > song + 1 && proposed < song) || (now < song - 1 && proposed > song) { return song }
        if abs(proposed - song) < header / 2 { return song }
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
    let scroll: QueueScroll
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
