import SwiftUI
#if os(iOS)
import UIKit

/// Let SwiftUI own the system picker's layout, hit testing and glass transition.
struct NativeSearchSegments: View {
    let titles: [String]
    @Binding var selection: Int
    @ScaledMetric(relativeTo: .subheadline) private var fontSize: CGFloat = 15
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 34

    private var minimumWidth: CGFloat {
        let font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        return titles.reduce(0) { $0 + ceil(($1 as NSString).size(withAttributes: [.font: font]).width) + 24 }
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal) {
                Picker("Search", selection: $selection) {
                    ForEach(titles.indices, id: \.self) { index in
                        Text(titles[index]).tag(index)
                    }
                }
                .pickerStyle(.segmented)
                .tint(Color.accentColor)
                .frame(width: max(geometry.size.width, minimumWidth), height: height)
            }
            .scrollDisabled(minimumWidth <= geometry.size.width)
            .scrollIndicators(.hidden)
        }
        .frame(height: height)
    }
}
#endif
