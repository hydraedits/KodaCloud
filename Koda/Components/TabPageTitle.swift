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
    }

    /// Browsing has no compact replacement title. Selection keeps its actionable count.
    func libraryPageTitle(_ title: String, expanded: Bool = true) -> some View {
        navigationTitle(expanded ? "" : title)
            .toolbarTitleDisplayMode(.inline)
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
