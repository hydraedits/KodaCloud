import SwiftUI
#if os(iOS)
import UIKit

/// Drawn to match the system search scope bar (as on Liked Songs): one Liquid Glass capsule,
/// with a darker pill sliding under the selected title. Plain buttons keep every tap reliable.
struct NativeSearchSegments: View {
    let titles: [String]
    @Binding var selection: Int
    @ScaledMetric(relativeTo: .subheadline) private var fontSize: CGFloat = 15
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 36
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var thumb

    /// Each segment is at least as wide as its title, as in the system scope bar; spare width is shared.
    private func titleWidth(_ index: Int) -> CGFloat {
        ceil((titles[index] as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: fontSize)]).width) + 24
    }

    private var minimumWidth: CGFloat {
        titles.indices.reduce(6) { $0 + titleWidth($1) }
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(titles.indices, id: \.self) { index in
                        segment(index)
                    }
                }
                .padding(3)
                .frame(width: max(geometry.size.width, minimumWidth), height: height)
            }
            .scrollDisabled(minimumWidth <= geometry.size.width)
            .scrollIndicators(.hidden)
        }
        .frame(height: height)
        .glassEffect(.regular.interactive(), in: .capsule)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: selection)
    }

    private func segment(_ index: Int) -> some View {
        Button { selection = index } label: {
            Text(titles[index])
                .font(.system(size: fontSize))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: titleWidth(index), maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if index == selection {
                        // Black in dark mode and white in light mode, like the system scope thumb.
                        Capsule().fill(Color(uiColor: .systemBackground).opacity(0.55))
                            .matchedGeometryEffect(id: "thumb", in: thumb)
                    }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(index == selection ? .isSelected : [])
    }
}
#endif
