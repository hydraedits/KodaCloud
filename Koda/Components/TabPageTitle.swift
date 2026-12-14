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

    /// Give pushed lists their own large-title content instead of inheriting a tab's title slot.
    func libraryPageTitle(_ title: String, expanded: Bool = true) -> some View {
        navigationTitle(title)
            .toolbarTitleDisplayMode(expanded ? .large : .inline)
            .toolbar {
                if expanded {
                    ToolbarItem(placement: .largeTitle) {
                        Text(title).font(.scaled(.largeTitle).bold())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
    }

    func tabRootTitle(_ title: String) -> some View {
        tabRootTitle(title) {
            Text(title).font(.scaled(.largeTitle).bold()).accessibilityAddTraits(.isHeader)
        }
    }
}
#endif
