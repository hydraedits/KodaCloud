import SwiftUI

/// A page header is part of its scroll content, including its controls.
struct TabPageHeader<Controls: View>: View {
    var title = ""
    var showsModeSelector = false
    var inNavigationBar = false
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            #if os(iOS)
            if showsModeSelector { ModeToggle() }
            #endif
            if !showsModeSelector && !title.isEmpty {
                Text(title).font(.scaled(.largeTitle).bold()).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            controls()
        }
        .frame(minHeight: 44)
        .padding(.horizontal, inNavigationBar ? 0 : 20)
        .padding(.top, inNavigationBar ? 0 : 4)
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
    /// The native bar stays present across navigation; the whole root row scrolls in its large-title slot.
    func tabRootHeader<Header: View>(@ViewBuilder header: () -> Header) -> some View {
        navigationTitle("")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .largeTitle) {
                    header().frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            // The bar is empty once the header scrolls away, so its edge effect would only blur a
            // band of nothing. Like Music, the blur covers the status bar and ends under the island.
            .modifier(StatusBarEdge())
    }

    /// Browsing has no compact replacement title. Selection keeps its actionable count.
    func libraryPageTitle(_ title: String, expanded: Bool = true) -> some View {
        navigationTitle(expanded ? "" : title)
            .toolbarTitleDisplayMode(.inline)
    }
}

/// Swaps the bar's tall edge effect for one as tall as the status bar, shown once content is under it.
private struct StatusBarEdge: ViewModifier {
    @State private var scrolled = false

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectHidden(true, for: .top)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 1 } action: { _, now in
                scrolled = now
            }
            .overlay(alignment: .top) {
                StatusBarEdgeEffect().opacity(scrolled ? 1 : 0).animation(.easeOut(duration: 0.2), value: scrolled)
            }
    }
}

/// A soft edge as tall as the status bar: content blurs and dims behind the clock, clearing just
/// below the Dynamic Island. It sits under the bar, so the header in the large-title slot is untouched.
struct StatusBarEdgeEffect: View {
    /// How far past the status bar the blur takes to clear.
    private static let fade: CGFloat = 14

    var body: some View {
        let height = Self.statusBarHeight + Self.fade
        let solid = Self.statusBarHeight * 0.6 / height
        VStack(spacing: 0) {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                                 .init(color: .black, location: solid),
                                                 .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                LinearGradient(colors: [Color(.systemBackground).opacity(0.7), .clear],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(height: height)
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
