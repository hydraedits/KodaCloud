import SwiftUI

/// A page header is part of its scroll content, including its controls.
struct TabPageHeader<Controls: View>: View {
    var title = ""
    var showsModeSelector = false
    var inNavigationBar = false
    var topPadding: CGFloat = 4
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            #if os(iOS)
            if showsModeSelector { ModeToggle() }
            #endif
            if !showsModeSelector && !title.isEmpty {
                Text(title).font(.scaled(.largeTitle).bold()).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("root.title.\(title)")
            }
            Spacer(minLength: 0)
            controls()
        }
        .frame(minHeight: 44)
        .padding(.horizontal, inNavigationBar ? 0 : 20)
        .padding(.top, inNavigationBar ? 0 : topPadding)
        .padding(.bottom, inNavigationBar ? 0 : 8)
    }
}

struct RoundHeaderButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.scaled(.title3)).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .contentShape(.circle)
        .accessibilityLabel(title)
        .accessibilityIdentifier("header.action.\(title)")
    }
}

extension View {
    func scrollingTabRoot() -> some View {
        #if os(iOS)
        navigationTitle("").toolbar(.hidden, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: .top)
        #else
        self
        #endif
    }
}

#if os(iOS)
extension View {
    /// Keep controls in the interactive toolbar host, with the whole row following scroll.
    func tabRootHeader<Header: View>(@ViewBuilder header: () -> Header) -> some View {
        modifier(InteractiveTabRootHeader(header: header()))
    }

    /// Browsing has no compact replacement title. Selection keeps its actionable count.
    func libraryPageTitle(_ title: String, expanded: Bool = true) -> some View {
        navigationTitle(expanded ? "" : title)
            .toolbarTitleDisplayMode(.inline)
    }
}

/// The large-title toolbar slot can render controls without receiving their touches.
/// A principal item is interactive; moving its entire row preserves the scrolling
/// title/profile/Edit layout and leaves the native bar present across push and Back.
private struct InteractiveTabRootHeader<Header: View>: ViewModifier {
    let header: Header
    @State private var scrollOffset: CGFloat = 0
    @State private var restingOffset: CGFloat?
    @State private var hasInteracted = false
    @State private var rowHeight: CGFloat = 44
    @State private var pageWidth: CGFloat = 390

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 80 { pageWidth = $0 } }
            .navigationTitle("")
            .toolbarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Group {
                        if scrollOffset < rowHeight {
                            header
                        } else {
                            // UIKit's toolbar can retain hidden SwiftUI descendants in its
                            // accessibility tree. Remove the row once it has left the page,
                            // preserving its slot so returning to the top cannot jump.
                            Color.clear.frame(height: rowHeight).accessibilityHidden(true)
                        }
                    }
                        .frame(width: max(44, pageWidth - 40), alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeight = max(44, $0) }
                        .blur(radius: min(8, 8 * max(0, scrollOffset) / rowHeight))
                        .offset(y: -min(max(0, scrollOffset), rowHeight))
                        .frame(height: rowHeight, alignment: .top)
                        // Glass press/lift effects extend outside the resting layout bounds.
                        // Hide the row only once it has moved out, rather than cropping them.
                        .opacity(scrollOffset < rowHeight ? 1 : 0)
                        .allowsHitTesting(scrollOffset < rowHeight)
                        .accessibilityHidden(scrollOffset >= rowHeight)
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, value in
                // The first resting offset includes this container's native bar insets.
                // Only movement away from that resting position should move the header.
                if restingOffset == nil || !hasInteracted { restingOffset = value }
                scrollOffset = max(0, value - (restingOffset ?? value))
            }
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting { hasInteracted = true }
            }
            .onChange(of: pageWidth, initial: true) { _, _ in diagnoseHeader() }
            .onChange(of: scrollOffset >= rowHeight) { _, _ in diagnoseHeader() }
            .modifier(StatusBarEdge(progress: min(1, max(0, scrollOffset) / 32)))
    }

    private func diagnoseHeader() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["KODA_PROFILE_DIAGNOSTICS"] == "1" {
            print("ROOT_HEADER width=\(pageWidth) height=\(rowHeight) offset=\(scrollOffset) visible=\(scrollOffset < rowHeight)")
        }
        #endif
    }
}

/// Swaps the bar's tall edge effect for one as tall as the status bar, shown once content is under it.
private struct StatusBarEdge: ViewModifier {
    let progress: CGFloat

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectHidden(true, for: .top)
            .overlay(alignment: .top) {
                // Track scroll distance instead of switching a black dim on in one frame.
                StatusBarEdgeEffect().opacity(progress)
            }
    }
}

/// A soft edge as tall as the status bar, matched to Music: a lens-like blur that deepens steadily
/// towards the top of the screen, over a gentle dim. It sits under the bar, so the header in the
/// large-title slot is untouched.
struct StatusBarEdgeEffect: View {
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                // The filter never quite reaches no blur at its foot, so the last stretch fades
                // out rather than ending on a line.
                ProgressiveBlur(maxRadius: 10)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                                 .init(color: .black, location: 0.55),
                                                 .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                // Music dims the very top to a little under half, easing off with the blur.
                LinearGradient(stops: [.init(color: Color(.systemBackground).opacity(0.5), location: 0),
                                       .init(color: Color(.systemBackground).opacity(0.3), location: 0.35),
                                       .init(color: Color(.systemBackground).opacity(0.1), location: 0.7),
                                       .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(height: Self.statusBarHeight + 6)
            Spacer(minLength: 0)
        }
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static var statusBarHeight: CGFloat {
        UIApplication.shared.connectedScenes.lazy
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.safeAreaInsets.top }
            .first ?? 54
    }
}

/// A blur whose radius runs from `maxRadius` at the top to nothing at the bottom.
///
/// The owner's one approved exception to "no hacks": public materials only blur evenly (with a
/// tint), and fading one out reads as a hard band. This is the private Core Animation
/// `variableBlur` filter the system's own scroll edge effect is drawn with, set on a plain blur
/// view's backdrop. Every private step is checked: if iOS stops providing it, nothing is drawn,
/// rather than a crash or a flat blur.
private struct ProgressiveBlur: UIViewRepresentable {
    let maxRadius: CGFloat

    func makeUIView(context: Context) -> VariableBlurView { VariableBlurView(maxRadius: maxRadius) }
    func updateUIView(_ view: VariableBlurView, context: Context) {}
}

final class VariableBlurView: UIVisualEffectView {
    private let filter: NSObject?

    init(maxRadius: CGFloat) {
        filter = Self.makeFilter(radius: maxRadius)
        super.init(effect: UIBlurEffect(style: .regular))
        isUserInteractionEnabled = false
        if filter == nil { isHidden = true }
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        apply()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        apply()
    }

    /// UIKit can rebuild the backdrop's filters (trait changes), so this is reapplied as needed.
    private func apply() {
        guard let filter else { return }
        guard let backdrop = subviews.first,
              String(describing: type(of: backdrop.layer)).contains("Backdrop") else {
            isHidden = true
            return
        }
        if (backdrop.layer.filters?.first as? NSObject) !== filter { backdrop.layer.filters = [filter] }
        // The blur view's own tint and content layers would add the grey a material has.
        for view in subviews.dropFirst() where !view.isHidden { view.isHidden = true }
    }

    private static func makeFilter(radius: CGFloat) -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        guard let type = NSClassFromString("CAFilter") as? NSObject.Type, type.responds(to: make),
              let filter = type.perform(make, with: "variableBlur")?.takeUnretainedValue() as? NSObject,
              let mask = gradientMask() else { return nil }
        filter.setValue(radius, forKey: "inputRadius")
        filter.setValue(mask, forKey: "inputMaskImage")
        filter.setValue(true, forKey: "inputNormalizeEdges")
        return filter
    }

    /// How strongly each row is blurred: full at the top of the view, falling away quickly so the
    /// lower half is only lightly softened.
    private static func gradientMask() -> CGImage? {
        let rows = 64
        var pixels = [UInt8](repeating: 0, count: rows * 4)
        for row in 0..<rows {
            let t = Double(row) / Double(rows - 1)
            let eased = (1 - t) * (1 - t)
            pixels[row * 4 + 3] = UInt8((eased * 255).rounded())
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: 1, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The heading travels with the list during push/pop, rather than changing toolbar title slots.
struct LibraryPageHeading: View {
    let title: String

    var body: some View {
        Text(title).font(.scaled(.largeTitle).bold())
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

#endif
