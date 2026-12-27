import KodaCore
import SwiftUI

#if os(iOS)
import UIKit

/// The layer behind the mini-player that a finger lands on.
///
/// Held, it shows the song's menu as Music does: the pill itself turns into the song's card over
/// the menu, as wide as the menu is, and back again. A tap on the card opens the song's album (#77).
///
/// SwiftUI's `contextMenu` lifts the view it is on, and the mini-player's glass isn't in any: iOS
/// draws it with the tab bar's. So the menu is SwiftUI's, rows and all, but the interaction that
/// shows it is our own. It passes everything on to SwiftUI's, and only says what is lifted: a copy
/// of the whole pill, with the real one out of sight meanwhile.
struct MiniPlayerHold: UIViewRepresentable {
    let song: Song?
    let isInline: Bool
    let open: () -> Void
    @Environment(AppModel.self) private var model

    func makeUIView(context: Context) -> Layer { Layer() }

    func updateUIView(_ layer: Layer, context: Context) {
        let model = model, song = song, isInline = isInline, open = open
        layer.host.rootView = AnyView(Color.clear.contentShape(.rect).contextMenu {
            if let song { SongMenuItems(song: song) }
        } preview: {
            if let song { MiniPlayerCard(song: song) }
        }.appEnvironment(model))
        layer.pill = { AnyView(MiniPlayerLine(isInline: isInline, showsCover: true).appEnvironment(model)) }
        layer.openCard = {
            guard let song else { return }
            // An upload has no album to go to.
            guard let album = song.album else { return open() }
            model.open(.album(AlbumSummary(id: album.id, title: album.title, artistLine: song.artistLine,
                                           artists: song.artists, artwork: song.artwork)))
        }
    }

    final class Layer: UIView, UIContextMenuInteractionDelegate {
        /// Where SwiftUI keeps its menu.
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        var pill: () -> AnyView = { AnyView(EmptyView()) }
        var openCard: () -> Void = {}
        private var copy: UIHostingController<AnyView>?
        private weak var copyPill: UIView?
        private weak var coveredPill: UIView?
        private var isShown = false

        init() {
            super.init(frame: .zero)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.view.frame = bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(host.view)
            addInteraction(UIContextMenuInteraction(delegate: self))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        private var menu: (interaction: UIContextMenuInteraction, delegate: any UIContextMenuInteractionDelegate)? {
            func find(in view: UIView) -> UIContextMenuInteraction? {
                view.interactions.lazy.compactMap { $0 as? UIContextMenuInteraction }.first
                    ?? view.subviews.lazy.compactMap(find).first
            }
            guard let found = find(in: host.view), let delegate = found.delegate else { return nil }
            return (found, delegate)
        }

        /// Should SwiftUI keep its menu elsewhere one day, it is left to show it itself.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard bounds.contains(point), isUserInteractionEnabled, !isHidden else { return nil }
            return menu == nil ? super.hitTest(point, with: event) : self
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesBegan(touches, with: event)
            PlayerCoverZoom.fingerDown()
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesEnded(touches, with: event)
            letGo(after: 0.25)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesCancelled(touches, with: event)
            // By the menu, more often than not, which takes a third of a second to say so.
            letGo(after: 0.8)
        }

        /// Let go before the menu came: nobody says so but the touch itself.
        private func letGo(after delay: Double) {
            guard let pill = coveredPill else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !self.isShown, self.coveredPill === pill else { return }
                self.showPill()
            }
        }

        /// The finger swipes instead, and the titles slide in the real pill.
        static func swipeBegan() {
            guard let current, !current.isShown else { return }
            current.showPill()
        }
        private static weak var current: Layer?

        private func showPill() {
            UIView.performWithoutAnimation {
                coveredPill?.alpha = 1
                copyPill?.alpha = 0
            }
            coveredPill = nil
            copy = nil
        }

        /// Puts the real pill back once the copy has come to rest over it.
        ///
        /// iOS drops the copy in on a spring of its own that goes a few points too far and returns.
        /// Swapped on the way, the pill jumped. iOS says it is done only most of a second later, when
        /// the page may be scrolling and the pill on its way to its small form.
        private func takeOver() {
            landing?.isEnabled = false
            guard let pill = coveredPill, window != nil else { return showPill() }
            let start = CACurrentMediaTime()
            var rest = CGRect.null, stillSince = start
            var wasSeen = false, hasSetOff = false
            let link = UIUpdateLink(view: self)
            link.addAction { [weak self, weak pill] link, _ in
                guard let self, !self.isShown, self.coveredPill === pill else { return link.isEnabled = false }
                let now = CACurrentMediaTime()
                // iOS has the copy fall only a moment after it has said that the menu goes. Should it
                // move the copy some other way one day, that takes it half a second.
                var isDone = wasSeen || now - start > 0.5
                if let shown = self.fallingCopy() {
                    hasSetOff = hasSetOff || wasSeen && abs(shown.minY - rest.minY) > 0.15
                    wasSeen = true
                    if abs(shown.minY - rest.minY) > 0.15 || abs(shown.width - rest.width) > 0.15 || rest.isNull {
                        rest = shown
                        stillSince = now
                    }
                    isDone = hasSetOff && now - stillSince > 0.06 || now - start > 1
                }
                guard isDone else { return }
                link.isEnabled = false
                self.showPill()
            }
            link.requiresContinuousUpdates = true
            link.isEnabled = true
            landing = link
        }
        private var landing: UIUpdateLink?

        /// Where the copy is on its way down. iOS shows it through a view of its own, the first of
        /// two (the menu is the other), and the copy itself never moves.
        private func fallingCopy() -> CGRect? {
            guard let window, let base = window.layer.presentation() else { return nil }
            func find(in view: UIView, named name: String, depth: Int) -> UIView? {
                if "\(type(of: view))" == name { return view }
                return depth == 0 ? nil : view.subviews.lazy.compactMap { find(in: $0, named: name, depth: depth - 1) }.first
            }
            guard let morph = window.subviews.lazy.filter({ "\(type(of: $0))" == "_UIMorphAnimationContainerView" })
                    .compactMap({ find(in: $0, named: "MagicMorphView", depth: 10) }).first,
                  let shown = morph.layer.presentation() else { return nil }
            return shown.convert(shown.bounds, to: base)
        }

        /// The whole pill, drawn afresh, where the real one is: `pressed`, as large as the finger on
        /// it has made it. At its size at rest, it shrank for a moment before it rose (#77).
        private func lifted(pressed: Bool) -> UITargetedPreview? {
            guard let bar = PlayerCoverZoom.pill(), let window, let stage = window.rootViewController?.view else { return nil }
            let copy = UIHostingController(rootView: pill())
            copy.safeAreaRegions = []
            copy.view.backgroundColor = .clear
            let view = UIView(frame: CGRect(origin: .zero, size: bar.frame.size))
            let glass = UIVisualEffectView(effect: UIGlassEffect())
            glass.frame = view.bounds
            glass.cornerConfiguration = .capsule()
            view.addSubview(glass)
            copy.view.frame = view.bounds
            glass.contentView.addSubview(copy.view)
            copy.view.layoutIfNeeded()
            self.copy = copy
            copyPill = view
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(roundedRect: view.bounds, cornerRadius: view.bounds.height / 2)
            let now = pressed ? PlayerCoverZoom.pressedPill() : nil
            let place = window.convert(now?.center ?? CGPoint(x: bar.frame.midX, y: bar.frame.midY), to: stage)
            let size = now?.scale ?? 1
            return UITargetedPreview(view: view, parameters: parameters,
                                     target: UIPreviewTarget(container: stage, center: place, transform: CGAffineTransform(scaleX: size, y: size)))
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard let menu else { return nil }
            return menu.delegate.contextMenuInteraction(menu.interaction, configurationForMenuAtLocation: location)
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                    highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
            guard let preview = lifted(pressed: true) else { return nil }
            if let bar = PlayerCoverZoom.pill()?.view {
                coveredPill = bar
                Self.current = self
                UIView.performWithoutAnimation { bar.alpha = 0 }
            }
            return preview
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                    dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? { lifted(pressed: false) }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                    animator: (any UIContextMenuInteractionAnimating)?) {
            isShown = true
            guard let menu else { return }
            menu.delegate.contextMenuInteraction?(menu.interaction, willDisplayMenuFor: configuration, animator: animator)
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                    animator: (any UIContextMenuInteractionAnimating)?) {
            isShown = false
            if animator == nil { showPill() } else { takeOver() }
            guard let menu else { return }
            menu.delegate.contextMenuInteraction?(menu.interaction, willEndFor: configuration, animator: animator)
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
                                    animator: any UIContextMenuInteractionCommitAnimating) {
            animator.preferredCommitStyle = .dismiss
            animator.addCompletion { [weak self] in self?.openCard() }
        }
    }
}

/// The song over its menu, as Music has it: a little wider than the menu, a much larger cover than
/// the pill's, small text, and a chevron to its album.
private struct MiniPlayerCard: View {
    let song: Song

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(artwork: song.artwork, size: 72, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title).font(.scaled(.subheadline).weight(.semibold)).lineLimit(1)
                Text(song.artistLine).font(.scaled(.footnote)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.scaled(.footnote).weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(width: 290)
    }
}
#endif
