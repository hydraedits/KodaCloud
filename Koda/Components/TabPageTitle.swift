import SwiftUI

/// Root tabs show one leading title at the top and no compact replacement after scrolling.
private struct TabPageTitle: ViewModifier {
    let title: String
    @State private var atTop = true

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .navigationTitle(atTop ? title : "")
            .toolbarTitleDisplayMode(title.isEmpty ? .inline : .inlineLarge)
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentOffset.y + $0.contentInsets.top < 16
            } action: { _, value in
                atTop = value
            }
        #else
        content.navigationTitle(title)
        #endif
    }
}

extension View {
    func tabPageTitle(_ title: String) -> some View {
        modifier(TabPageTitle(title: title))
    }
}
