import KodaCore
import SwiftUI

#if os(iOS)
/// Warm the first-use shaders and controls in small steps before the first tap.
/// Never mount a second NowPlayingView. It would register a hidden cover as the
/// zoom destination, consume panel requests and start animated artwork loads.
struct PlayerWarmUp: View {
    let isOpen: Bool
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @State private var part = 0
    @State private var isDone = false

    var body: some View {
        Color.clear
            .overlay {
                if !isOpen, player.current != nil {
                    switch part {
                    case 1: MeshBackground(palette: app.nowPlayingPalette.palette, isAnimating: false)
                    case 2: Scrubber()
                    case 3: TransportControls()
                    case 4: VolumeSlider()
                    default: EmptyView()
                    }
                }
            }
            .frame(width: 320, height: 600)
            .clipped()
            .foregroundStyle(.white)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: !isOpen && player.current != nil) {
                guard !isDone else { return }
                if isOpen { isDone = true; return }
                guard player.current != nil else { return }
                defer { part = 0 }
                do {
                    try await Task.sleep(for: .milliseconds(650))
                    AirPlayButton.prepare()
                    for next in 1...4 {
                        try await Task.sleep(for: .milliseconds(150))
                        part = next
                    }
                    try await Task.sleep(for: .milliseconds(150))
                    isDone = true
                } catch { return }
            }
    }
}
#endif
