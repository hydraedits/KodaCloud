import SwiftUI

#if os(iOS)
import UIKit

/// Result categories keep their labels in place while one glass selection moves beneath them.
struct SearchResultFilters: View {
    let titles: [String]
    @Binding var selection: Int
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 36
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Music reserves the same title+24 pt segment width in both selection states.
    // Changing button style or intrinsic size on selection makes the whole row jump.
    private func width(_ index: Int) -> CGFloat {
        ceil((titles[index] as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: fontSize)]).width) + 24
    }

    var body: some View {
        GeometryReader { geometry in
            let available = max(0, geometry.size.width - 40)
            let minimum = titles.indices.reduce(CGFloat.zero) { $0 + width($1) }
            // Share spare room so both outer margins match the source bar. Long rows
            // retain intrinsic title padding and scroll instead of squeezing their text.
            let extra = titles.count > 1 ? max(0, available - minimum) / CGFloat(titles.count) : 0
            ScrollView(.horizontal) {
                ZStack(alignment: .leading) {
                    if titles.indices.contains(selection) {
                        Color.clear
                            .frame(width: width(selection) + extra, height: height)
                            .glassEffect(.regular.tint(.accentColor).interactive(), in: .capsule)
                            .offset(x: titles.indices.prefix(selection).reduce(CGFloat.zero) { $0 + width($1) + extra })
                            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: selection)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    HStack(spacing: 0) {
                        ForEach(titles.indices, id: \.self) { index in
                            Button { selection = index } label: {
                                Text(titles[index])
                                    .font(.system(size: fontSize, weight: index == selection ? .semibold : .regular))
                                    .foregroundStyle(index == selection ? Color.white : .primary)
                                    .lineLimit(1).fixedSize()
                                    .frame(width: width(index) + extra, height: height)
                                    .contentShape(.capsule)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(index == selection ? .isSelected : [])
                        }
                    }
                }
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .scrollDisabled(minimum <= available)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
        .frame(height: height)
    }
}
#endif
