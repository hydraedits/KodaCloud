import SwiftUI

/// A page header is part of its scroll content, including its controls.
struct TabPageHeader<Controls: View>: View {
    var title = ""
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if !title.isEmpty {
                Text(title).font(.scaled(.largeTitle).bold()).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            controls()
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 20)
        // Level with the toolbar large titles on Home, Radio and Library (`tabRootTitle`).
        .padding(.top, 4)
        .padding(.bottom, 8)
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
    /// A tab's own page title, as Music has it: large, in the top row beside the toolbar
    /// buttons, scrolling away with the page instead of shrinking into the middle of the bar.
    /// The bar stays shown, so going back to the tab slides rather than blurring the title.
    /// `title` still names the page for the back button and VoiceOver.
    func tabRootTitle<Title: View>(_ title: String, @ViewBuilder content: () -> Title) -> some View {
        navigationTitle(title)
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .largeTitle) {
                    content().frame(maxWidth: .infinity, alignment: .leading)
                }
            }
    }

    func libraryPageTitle(_ title: String, expanded: Bool = true, headingHeight: CGFloat = 52) -> some View {
        modifier(LibraryListTitle(title: title, expanded: expanded, headingHeight: headingHeight))
    }

    func tabRootTitle(_ title: String) -> some View {
        navigationTitle(title)
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar(.visible, for: .navigationBar)
    }
}

/// The heading travels with the list during push/pop, rather than changing toolbar title slots.
struct LibraryPageHeading: View {
    let title: String
    @Binding var height: CGFloat

    var body: some View {
        Text(title).font(.scaled(.largeTitle).bold())
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .onGeometryChange(for: CGFloat.self) { $0.size.height + 8 } action: { height = $0 }
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

private struct LibraryListTitle: ViewModifier {
    let title: String
    let expanded: Bool
    let headingHeight: CGFloat
    @State private var headingPassed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .navigationTitle(expanded && !headingPassed ? "" : title)
            .toolbarTitleDisplayMode(.inline)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > max(1, headingHeight)
            } action: { _, passed in
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { headingPassed = passed }
            }
    }
}
#endif
