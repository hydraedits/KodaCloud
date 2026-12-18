import SwiftUI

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
    fileprivate static weak var thumbnail: PlayerZoomMarker?
    fileprivate static weak var cover: PlayerZoomMarker?
    /// The zoom set last, so SwiftUI's own is replaced once, not on every update.
    private static weak var ours: UIViewController.Transition?

    /// Call with the presented player once SwiftUI has given it its zoom.
    static func lineUp(_ player: UIViewController) {
        guard let given = player.preferredTransition, given !== ours else { return }
        let options = UIViewController.Transition.ZoomOptions()
        options.alignmentRectProvider = { coverRect(in: $0.zoomedViewController) }
        let zoom = UIViewController.Transition.zoom(options: options) { _ in thumbnail?.card }
        // SwiftUI may have chosen something other than a zoom, such as for Reduce Motion.
        guard type(of: given) == type(of: zoom) else { return }
        player.preferredTransition = zoom
        ours = zoom
    }

    /// The cover as drawn: paused, the big cover is shown smaller than its place.
    private static func coverRect(in player: UIViewController) -> CGRect? {
        guard let view = player.viewIfLoaded, let cover, cover.window != nil,
              cover.isDescendant(of: view), cover.bounds.height > 0 else { return nil }
        let rect = cover.convert(cover.bounds, to: view)
        let inset = (1 - cover.scale) / 2
        return rect.insetBy(dx: rect.width * inset, dy: rect.height * inset)
    }
}

/// Behind the mini-player's thumbnail or Now Playing's cover, for the zoom to find.
fileprivate final class PlayerZoomMarker: UIView {
    enum Role { case thumbnail, cover }
    let role: Role
    var scale: CGFloat = 1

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

    func makeUIView(context: Context) -> PlayerZoomMarker { PlayerZoomMarker(role: role) }
    func updateUIView(_ marker: PlayerZoomMarker, context: Context) { marker.scale = scale }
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

        func lineUp(from start: UIViewController? = nil) {
            guard var top = start ?? parent else { return }
            while let outer = top.parent { top = outer }
            PlayerCoverZoom.lineUp(top)
        }
    }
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
    func playerZoomCover(scale: CGFloat) -> some View {
        #if os(iOS)
        background { PlayerZoomMarkerView(role: .cover, scale: scale).allowsHitTesting(false).accessibilityHidden(true) }
        #else
        self
        #endif
    }
}
