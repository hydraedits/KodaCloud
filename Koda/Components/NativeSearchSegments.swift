import SwiftUI
#if os(iOS)
import UIKit

/// One system control owns the selection animation; segment identities never swap on a tap.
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
                SearchSegmentsControl(titles: titles, selection: $selection, fontSize: fontSize)
                    .frame(width: max(geometry.size.width, minimumWidth), height: height)
            }
            .scrollIndicators(.hidden)
        }
        .frame(height: height)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

private struct SearchSegmentsControl: UIViewRepresentable {
    let titles: [String]
    @Binding var selection: Int
    let fontSize: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UISegmentedControl {
        let control = UISegmentedControl(items: titles)
        control.apportionsSegmentWidthsByContent = true
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        return control
    }
    func updateUIView(_ control: UISegmentedControl, context: Context) {
        context.coordinator.parent = self
        let current = (0..<control.numberOfSegments).map { control.titleForSegment(at: $0) ?? "" }
        if current != titles {
            control.removeAllSegments()
            for (index, title) in titles.enumerated() { control.insertSegment(withTitle: title, at: index, animated: false) }
        }
        if control.selectedSegmentIndex != selection { control.selectedSegmentIndex = selection }
        let tint = UIColor(Color.accentColor)
        if control.selectedSegmentTintColor != tint { control.selectedSegmentTintColor = tint }
        if context.coordinator.fontSize != fontSize {
            context.coordinator.fontSize = fontSize
            let font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
            control.setTitleTextAttributes([.font: font, .foregroundColor: UIColor.label], for: .normal)
            control.setTitleTextAttributes([.font: font, .foregroundColor: UIColor.white], for: .selected)
        }
    }
    final class Coordinator: NSObject {
        var parent: SearchSegmentsControl
        var fontSize: CGFloat?
        init(_ parent: SearchSegmentsControl) { self.parent = parent }
        @objc func changed(_ sender: UISegmentedControl) { parent.selection = sender.selectedSegmentIndex }
    }
}
#endif
