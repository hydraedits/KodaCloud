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
        .padding(.top, 6)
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
