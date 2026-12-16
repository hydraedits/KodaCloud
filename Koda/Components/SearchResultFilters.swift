import SwiftUI

#if os(iOS)
/// Submitted results use native glass buttons; editing sources keep their segmented bar.
struct SearchResultFilters: View {
    let titles: [String]
    @Binding var selection: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glass

    var body: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(titles.indices, id: \.self) { index in
                        filter(index)
                            .accessibilityAddTraits(index == selection ? .isSelected : [])
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .frame(height: 36)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: selection)
    }

    @ViewBuilder private func filter(_ index: Int) -> some View {
        if index == selection {
            Button { selection = index } label: {
                Text(titles[index]).font(.scaled(.body).weight(.semibold)).lineLimit(1).fixedSize()
            }
            .buttonStyle(.glassProminent).tint(.accentColor)
            .buttonBorderShape(.capsule).controlSize(.small)
            .frame(height: 36)
            .glassEffectID(index, in: glass)
        } else {
            Button { selection = index } label: {
                Text(titles[index]).font(.scaled(.body)).foregroundStyle(.primary)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 12).frame(height: 36).contentShape(.capsule)
            }
            .buttonStyle(.plain)
        }
    }
}
#endif
