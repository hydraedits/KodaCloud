#if os(iOS)
import SwiftUI
import UIKit

/// Keeps the tab icons' colour in step with their labels when the tab is changed while the bar is
/// still growing back from its small form.
///
/// For the 0.9 s that takes, iOS shows two of the icons as live copies: the tab the bar had shrunk
/// to, copied from the tinted icon under the selection lens, and Search, copied from the plain one.
/// Changing tab meanwhile moves the lens but not the copies, so the old tab's icon stayed blue over
/// a white label, or Search's stayed white over a blue one, until the bar had finished (#49, #77).
/// The originals are out of sight meanwhile, so they can take the colour that belongs in the copy.
///
/// The views are iOS's own. If one isn't found where iOS 27 has it, nothing is changed.
@MainActor
final class GrowingTabIcons {
    private weak var bar: UITabBar?
    private var selection: NSKeyValueObservation?
    private var task: Task<Void, Never>?
    private var changed: [UIImageView] = []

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
        selection = bar.observe(\.selectedItem, options: [.old]) { [weak self] bar, change in
            MainActor.assumeIsolated {
                guard let old = change.oldValue ?? nil, let index = bar.items?.firstIndex(of: old) else { return }
                self?.tabChanged(from: index, in: bar)
            }
        }
    }

    private func tabChanged(from old: Int, in bar: UITabBar) {
        // A second change before the bar is done: the copy is still of the tab it had shrunk to.
        guard task == nil, Self.isGrowing(bar) else { return }
        update(bar, old: old)
        // On screen now, with the lens: building the new tab's page comes next and holds up
        // everything else that has changed by a third of a second.
        CATransaction.flush()
        task = Task { [weak self, weak bar] in
            // It can be changed again meanwhile.
            for _ in 0..<120 {
                guard let self, let bar, Self.isGrowing(bar) else { break }
                self.update(bar, old: old)
                try? await Task.sleep(for: .milliseconds(12))
            }
            self?.finish()
        }
    }

    private func finish() {
        for icon in changed { icon.tintColor = nil }
        changed = []
        task = nil
    }

    private func update(_ bar: UITabBar, old: Int) {
        // The tabs are there twice, tinted under the lens and plain around it.
        let rows = Self.rows(in: bar)
        guard let tinted = rows.first(where: { $0.first?.tintColor == bar.tintColor }),
              let plain = rows.first(where: { $0.first?.tintColor != bar.tintColor }),
              tinted.count == plain.count, tinted.count == bar.items?.count, tinted.indices.contains(old),
              let search = plain.last, let label = plain.first?.tintColor,
              let selected = bar.selectedItem.flatMap({ bar.items?.firstIndex(of: $0) }) else { return }
        paint(tinted[old], selected == old ? nil : label)
        if old != plain.count - 1 { paint(search, selected == plain.count - 1 ? bar.tintColor : nil) }
    }

    private func paint(_ button: UIControl, _ color: UIColor?) {
        guard let icon = button.subviews.lazy.compactMap({ $0 as? UIImageView }).first else { return }
        if let color {
            guard icon.tintColor != color else { return }
            icon.tintColor = color
            if !changed.contains(icon) { changed.append(icon) }
        } else if let index = changed.firstIndex(of: icon) {
            icon.tintColor = nil
            changed.remove(at: index)
        }
    }

    /// iOS moves the growing bar's picture out of the bar, and leaves this in its place.
    private static func isGrowing(_ bar: UITabBar) -> Bool {
        bar.subviews.contains { "\(type(of: $0))" == "_UIReparentingView" }
    }

    /// Each row of two or more tab buttons, which iOS keeps in the order of the tabs.
    private static func rows(in view: UIView) -> [[UIControl]] {
        let buttons = view.subviews.compactMap { $0 as? UIControl }
        if buttons.count > 1 { return [buttons] }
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
