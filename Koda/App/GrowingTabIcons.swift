#if os(iOS)
import SwiftUI
import UIKit

/// Sees touches come and go without taking any part in them. Nil once the finger has left.
private final class TouchWatcher: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let changed: (UITouch?) -> Void

    init(_ changed: @escaping (UITouch?) -> Void) {
        self.changed = changed
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { if let touch = touches.first { changed(touch) } }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { end() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { end() }

    private func end() {
        changed(nil)
        state = .failed
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Keeps the tab icons' colour in step with their labels when the tab is changed while the bar is
/// still growing back from its small form, and Search's from showing twice.
///
/// For the 0.9 s that takes, iOS shows two of the icons as live copies: the tab the bar had shrunk
/// to, copied from the tinted icon under the selection lens, and Search, copied from the plain one.
/// Changing tab meanwhile moves the lens but not the copies, so the old tab's icon stayed blue over
/// a white label, or Search's stayed white over a blue one, until the bar had finished (#49, #77).
/// The originals can take the colour that belongs in the copy meanwhile, and are kept out of sight.
/// Shrunk on Search, it is the other way round: Search is copied from the tinted icon, and the tab
/// before it from the plain one.
///
/// iOS hides the icons its copies stand for, all but the full bar's Search: that was there beside
/// the copy of it, as a second magnifying glass, each time the bar grew or shrank. It is hidden here.
///
/// Small, the bar is a round button either side of the mini-player. iOS dims the icon of the one
/// that is touched and lights its glass up white, and gives it its colour only once the bar is on
/// its way back. The colour comes with the touch here, and the light is turned down (#77).
///
/// iOS sets these colours again as the bar grows and shrinks. What is put back afterwards is always
/// the last it had set: an older one left Search blue with another tab open, and as a second icon
/// when the bar grew.
///
/// The colour an icon is drawn in is a filter on its layer. Under the lens iOS sets that by the
/// icon's tint; on the plain ones it doesn't, so they are given the filter of a tinted one.
///
/// The views are iOS's own. If one isn't found where iOS 27 has it, nothing is changed.
@MainActor
final class GrowingTabIcons {
    private weak var bar: UITabBar?
    private var selection: NSKeyValueObservation?
    private var growth: UIUpdateLink?
    /// An icon given another colour: the filters it wears now, and iOS's own to put back.
    private struct Painted {
        let icon: UIImageView
        var own: [Any]?
        var filters: [Any]?

        private var layer: CALayer? { GrowingTabIcons.wrapper(of: icon) }

        init(_ icon: UIImageView, own: [Any]? = nil) {
            self.icon = icon
            self.own = own ?? GrowingTabIcons.wrapper(of: icon)?.filters
        }

        mutating func wear(_ filters: [Any]) {
            if self.filters != nil, !isWorn { own = layer?.filters }
            layer?.filters = filters
            self.filters = filters
        }

        /// iOS has given it others since: those are right.
        func takeOff() { if isWorn { layer?.filters = own } }

        private var isWorn: Bool {
            guard let filters else { return false }
            return Self.colors(of: layer?.filters) == Self.colors(of: filters)
        }

        private static func colors(of filters: [Any]?) -> [NSObject?] {
            (filters ?? []).map {
                guard let filter = $0 as? NSObject, "\(type(of: filter))" == "CAFilter" else { return nil }
                return filter.value(forKey: "inputColorMatrix") as? NSObject
            }
        }
    }
    private var changed: [Painted] = []
    /// The icons taken away from under a copy of the same colour.
    private var covered: [UIImageView] = []
    private var cover: UIUpdateLink?
    /// The tab other than Search that was last open: the small bar's left button.
    private var left = 0
    private var press: UIUpdateLink?
    private var pressed: Painted?

    /// Follows the bar's own selection. The app's comes only once the new tab's page is built,
    /// a quarter of a second after the lens and the labels have changed.
    func watch() async {
        // The bar comes a moment after the app's first page.
        while bar == nil, !Task.isCancelled {
            if let bar = Self.bar() { follow(bar) } else { try? await Task.sleep(for: .milliseconds(200)) }
        }
    }

    private func follow(_ bar: UITabBar) {
        self.bar = bar
        bar.addGestureRecognizer(TouchWatcher { [weak self, weak bar] touch in
            if let bar { self?.touched(touch, in: bar) }
        })
        selection = bar.observe(\.selectedItem, options: [.old]) { [weak self] bar, change in
            MainActor.assumeIsolated {
                guard let self, let items = bar.items, let old = change.oldValue ?? nil, let index = items.firstIndex(of: old) else { return }
                if index != items.count - 1 { self.left = index }
                self.showAll(in: bar)
                self.tabChanged(from: index, in: bar)
            }
        }
        // Only along with what is drawn anyway, until there is something to put back.
        let link = UIUpdateLink(view: bar)
        link.addAction(to: .beforeCATransactionCommit) { [weak self, weak bar] _, _ in
            MainActor.assumeIsolated { if let bar { self?.coverCopied(in: bar) } }
        }
        link.isEnabled = true
        cover = link
    }

    /// A finger came down on the bar, or, with nil, left it.
    private func touched(_ touch: UITouch?, in bar: UITabBar) {
        guard let touch else {
            let selected = bar.selectedItem
            // Slid off, or already the open tab: nothing changes, and the bar may stay small.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak bar] in
                if let bar, bar.selectedItem === selected { self?.endPress() }
            }
            return
        }
        guard Self.isSmall(bar) else { return }
        var view = touch.view
        while let outer = view, !(outer is UIControl), outer !== bar { view = outer.superview }
        guard let button = view as? UIControl, let icon = Self.icon(of: button) else { return }
        endPress()
        guard let selected = bar.selectedItem.flatMap({ bar.items?.firstIndex(of: $0) }),
              let tinted = Self.rows(in: bar).first(where: { $0.first?.tintColor == bar.tintColor }), tinted.indices.contains(selected),
              let blue = Self.icon(of: tinted[selected]).flatMap(Self.wrapper)?.filters else { return }
        pressed = Painted(icon)
        pressed?.wear(blue)
        // Looked after each frame: iOS dims the button and lights the glass up a little later still.
        let link = UIUpdateLink(view: bar)
        link.addAction(to: .beforeCATransactionCommit) { [weak self, weak bar, weak button] _, _ in
            MainActor.assumeIsolated {
                guard let self, let bar, let button, Self.isSmall(bar) else { self?.endPress(); return }
                Self.dimLight(on: button, in: bar)
            }
        }
        link.requiresContinuousUpdates = true
        link.isEnabled = true
        press = link
    }

    private static func dimLight(on button: UIControl, in bar: UITabBar) {
        if button.alpha < 1 {
            UIView.performWithoutAnimation { button.alpha = 1 }
            button.layer.removeAnimation(forKey: "opacity")
        }
        // Among the layers alone: no view has it for a subview.
        var layer: CALayer? = button.layer
        while let outer = layer?.superlayer, outer !== bar.layer {
            if let glow = outer.sublayers?.first(where: { ($0.delegate as? UIView).map { "\(type(of: $0))" } == "GlowContainerView" }), glow.opacity != 0.2 {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                glow.opacity = 0.2
                CATransaction.commit()
            }
            layer = outer
        }
    }

    private func endPress() {
        press?.isEnabled = false
        press = nil
        // One the growing bar has taken over is put back when that is done.
        if let pressed, !changed.contains(where: { $0.icon === pressed.icon }) { pressed.takeOff() }
        pressed = nil
    }

    private func tabChanged(from old: Int, in bar: UITabBar) {
        // A second change before the bar is done: the copy is still of the tab it had shrunk to.
        guard growth == nil, Self.isGrowing(bar) || Self.isSmall(bar) else { return }
        update(bar, old: old)
        // On screen now, with the lens: building the new tab's page comes next and holds up
        // everything else that has changed by a third of a second.
        CATransaction.flush()
        // Before each frame is drawn: iOS puts its own colour back halfway through, and the tab can
        // be changed again meanwhile.
        let started = CACurrentMediaTime()
        var hasGrown = Self.isGrowing(bar)
        let link = UIUpdateLink(view: bar)
        link.addAction(to: .beforeCATransactionCommit) { [weak self, weak bar] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let bar else { self.finish(); return }
                let isGrowing = Self.isGrowing(bar)
                hasGrown = hasGrown || isGrowing
                // From one of the small bar's buttons, it starts to grow a moment later.
                guard isGrowing || !hasGrown, CACurrentMediaTime() - started < (hasGrown ? 2.5 : 1) else { self.finish(); return }
                self.update(bar, old: old)
            }
        }
        link.requiresContinuousUpdates = true
        link.isEnabled = true
        growth = link
    }

    private func finish() {
        for painted in changed { restore(painted) }
        changed = []
        growth?.isEnabled = false
        growth = nil
    }

    private func update(_ bar: UITabBar, old: Int) {
        // The tabs are there twice, tinted under the lens and plain around it.
        let rows = Self.rows(in: bar)
        guard let tinted = rows.first(where: { $0.first?.tintColor == bar.tintColor }),
              let plain = rows.first(where: { $0.first?.tintColor != bar.tintColor }),
              tinted.count == plain.count, tinted.count == bar.items?.count, tinted.indices.contains(old),
              let label = plain.first?.tintColor,
              let selected = bar.selectedItem.flatMap({ bar.items?.firstIndex(of: $0) }) else { return }
        let blue = Self.icon(of: tinted[selected]).flatMap(Self.wrapper)?.filters
        paint(tinted[old], selected == old ? nil : label)
        let last = plain.count - 1
        paint(plain[last], selected == last ? bar.tintColor : nil, blue)
        if plain.indices.contains(left) { paint(plain[left], selected == left ? bar.tintColor : nil, blue) }
        // Search's copy starts as one of the small bar's own button.
        if let small = Self.smallSearch(in: bar) { paint(small, selected == last ? bar.tintColor : nil, blue) }
        coverCopied(in: bar)
    }

    /// Search always. The other copied tab only once its copy has had to change colour, with the
    /// tab: until then iOS hides the right one itself.
    ///
    /// The colours add up on the glass: with an icon showing under the copy of it, the new tab's
    /// was a pale cyan until the copy was gone. A copy doesn't take on the opacity of the layer it
    /// is made from, which is how iOS hides the ones it knows of.
    private func coverCopied(in bar: UITabBar) {
        var icons: [UIImageView] = []
        if Self.isGrowing(bar) {
            let rows = Self.rows(in: bar).filter { $0.count == bar.items?.count }
            icons = rows.compactMap { $0.last.flatMap(Self.icon) }
            if growth != nil, let selected = bar.selectedItem.flatMap({ bar.items?.firstIndex(of: $0) }), selected == left {
                icons += rows.compactMap { Self.icon(of: $0[selected]) }
            }
        } else if covered.isEmpty { return }
        UIView.performWithoutAnimation {
            for icon in covered where !icons.contains(icon) { icon.alpha = 1 }
            for icon in icons where icon.alpha != 0 { icon.alpha = 0 }
        }
        covered = icons
        if icons.isEmpty { showAll(in: bar) }
        // Nothing need be drawn when the bar is done, and they have to come back then.
        if cover?.requiresContinuousUpdates == icons.isEmpty { cover?.requiresContinuousUpdates = !icons.isEmpty }
    }

    /// At rest every tab is in sight. One that isn't was left hidden, and stayed so in both modes
    /// until the app was started again: Search was an empty lens once it was open (#49).
    private func showAll(in bar: UITabBar) {
        guard !Self.isGrowing(bar), !Self.isSmall(bar) else { return }
        for button in Self.rows(in: bar).joined() {
            if button.isHidden { button.isHidden = false }
            for view in [button] + button.subviews {
                var layer: CALayer? = view.layer
                while let hidden = layer, hidden !== button.superview?.layer {
                    if hidden.opacity == 0 { hidden.opacity = 1 }
                    layer = hidden.superlayer
                }
            }
        }
    }

    private func paint(_ button: UIControl, _ color: UIColor?, _ filters: [Any]? = nil) {
        guard let icon = Self.icon(of: button) else { return }
        let index = changed.firstIndex { $0.icon === icon }
        guard let color else {
            if let index {
                restore(changed[index])
                changed.remove(at: index)
            }
            return
        }
        if index == nil {
            changed.append(Painted(icon, own: pressed?.icon === icon ? pressed?.own : nil))
            icon.tintColor = color
        }
        // Each time: iOS puts its own back halfway through.
        if let filters { changed[index ?? changed.count - 1].wear(filters) }
    }

    private func restore(_ painted: Painted) {
        painted.icon.tintColor = nil
        painted.takeOff()
    }

    /// The round button at the small bar's right, which stays in the bar out of sight.
    private static func smallSearch(in bar: UITabBar) -> UIControl? {
        func button(in view: UIView) -> UIControl? {
            if let control = view as? UIControl, icon(of: control) != nil { return control }
            return view.subviews.lazy.compactMap { button(in: $0) }.first
        }
        return bar.subviews.first { "\(type(of: $0))" == "_UITabBarAuxiliaryView" }.flatMap { button(in: $0) }
    }

    /// The layer iOS puts around an icon to colour it. There isn't always one, and what is around
    /// the icon then is its whole tab: hidden for the icon, that took Search's label along, and
    /// stayed away for good once the icon had been given a layer to be shown by instead (#49).
    private static func wrapper(of icon: UIImageView) -> CALayer? {
        icon.layer.superlayer.flatMap { $0 === icon.superview?.layer ? nil : $0 }
    }

    private static func icon(of button: UIControl) -> UIImageView? {
        button.subviews.lazy.compactMap { $0 as? UIImageView }.first
    }

    /// iOS moves the picture of a bar that grows or shrinks out of the bar, and leaves this in its place.
    private static func isGrowing(_ bar: UITabBar) -> Bool {
        bar.subviews.contains { "\(type(of: $0))" == "_UIReparentingView" }
    }

    /// The bar is a round button either side of the mini-player, and at rest. The view that holds
    /// the right one is never hidden, only the button's glass in it.
    private static func isSmall(_ bar: UITabBar) -> Bool {
        guard !isGrowing(bar), let right = bar.subviews.first(where: { "\(type(of: $0))" == "_UITabBarAuxiliaryView" }) else { return false }
        return right.subviews.contains { !$0.isHidden }
    }

    /// Each row of two or more tab buttons, in the order of the tabs. iOS doesn't always keep them
    /// in it: when the tabs change with the app's mode, the tinted row had Search first, which left
    /// Search white and Library without an icon.
    private static func rows(in view: UIView) -> [[UIControl]] {
        let buttons = view.subviews.compactMap { $0 as? UIControl }
        if buttons.count > 1 {
            let isMirrored = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
            return [buttons.sorted { isMirrored ? $0.center.x > $1.center.x : $0.center.x < $1.center.x }]
        }
        return view.subviews.flatMap { rows(in: $0) }
    }

    private static func bar() -> UITabBar? {
        UIApplication.shared.connectedScenes.lazy
            .flatMap { ($0 as? UIWindowScene)?.windows ?? [] }
            .compactMap { bar(in: $0) }.first
    }

    private static func bar(in view: UIView) -> UITabBar? {
        if let bar = view as? UITabBar { return bar }
        for child in view.subviews { if let bar = bar(in: child) { return bar } }
        return nil
    }
}
#endif
