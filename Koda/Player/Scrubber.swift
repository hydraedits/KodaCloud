import AVKit
import KodaCore
import MediaPlayer
import SwiftUI

/// The progress bar: it thickens under the finger, and a drag from anywhere on it moves the
/// position by the distance dragged, as Music's does; a touch alone never jumps the song.
///
/// Position is read from the player's time anchor inside a TimelineView, so
/// only this bar redraws as the song plays, never the screen around it.
struct Scrubber: View {
    @Environment(Player.self) private var player
    @State private var dragFraction: Double?
    /// Where the bar was when the finger came down.
    @State private var dragStart: Double?
    /// The end the finger has pushed the bar to, if any: Music ticks there, not on a touch.
    @State private var edge: HorizontalEdge?
    /// Whether a finger is on the bar. It lifts with the gesture even when the sheet's own swipe
    /// takes a fast one over and the drag never ends, which left the bar held mid-drag.
    @GestureState private var touching = false

    var body: some View {
        // Four times a second is enough for a song's progress; through an AutoMix transition the
        // outgoing song's bar fades smoothly, and with a skip button held the song is run through,
        // so the timeline runs at frame rate then.
        TimelineView(.animation(minimumInterval: player.mixing == nil && !player.isScanning ? 0.25 : 1.0 / 60)) { context in
            let duration = max(player.duration, 1)
            let fraction = dragFraction ?? min(1, player.position(at: context.date) / duration)
            let mixing = player.mixing
            VStack(spacing: 6) {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        // The old song's progress lingers and fades as the new one's grows from zero.
                        if let mixing, dragFraction == nil {
                            let progress = mixing.progress(at: context.date)
                            Rectangle().fill(.white.opacity(0.45 * (1 - progress)))
                                .frame(width: max(0, width * mixing.outgoingFraction(at: context.date)))
                        }
                        // Flat where it ends, as Music's; the bar's own capsule rounds the start.
                        Rectangle().fill(.white.opacity(dragFraction == nil ? 0.85 : 1))
                            .frame(width: max(0, width * fraction))
                    }
                    // Light runs along the bar while the song loads or the network catches up.
                    .shimmer(player.isBuffering)
                    .clipShape(.capsule)
                    .frame(height: dragFraction == nil ? 6 : 16)
                    .modifier(PressedBar(pressed: dragFraction != nil, grow: Self.pressedGrow, width: width))
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($touching) { _, touching, _ in touching = true }
                            .onChanged { value in
                                let start = dragStart ?? (Platform.isMac
                                    ? min(1, max(0, value.startLocation.x / width))
                                    : min(1, player.position() / duration))
                                dragStart = start
                                // Measured against the bar as drawn, widened under the finger, so its
                                // end keeps pace with the finger instead of running ahead of it.
                                let next = min(1, max(0, start + value.translation.width / (width + 2 * Self.pressedGrow)))
                                dragFraction = next
                                edge = value.translation.width == 0 ? nil : next == 1 ? .trailing : next == 0 ? .leading : nil
                            }
                            .onEnded { _ in finishDrag(minimumMove: Platform.isMac ? 0 : 1 / width) })
                }
                .frame(height: 24)
                .animation(dragFraction == nil ? Self.release : Self.press, value: dragFraction == nil)
                .onChange(of: touching) { _, touching in
                    if !touching, dragFraction != nil { finishDrag(minimumMove: 0.002) }
                }

                // Under the finger the times ride out with the bar's ends, grow from their outer
                // corners, drop clear of the thicker bar and turn white, as Music's do.
                HStack {
                    Text(format(fraction * duration))
                        .scaleEffect(dragFraction == nil ? 1 : Self.pressedScale, anchor: .topLeading)
                        .offset(x: dragFraction == nil ? 0 : -Self.pressedGrow)
                    Spacer()
                    Text("-" + format(max(0, duration - fraction * duration)))
                        .scaleEffect(dragFraction == nil ? 1 : Self.pressedScale, anchor: .topTrailing)
                        .offset(x: dragFraction == nil ? 0 : Self.pressedGrow)
                }
                .offset(y: dragFraction == nil ? 0 : 3)
                .font(.scaled(.caption).monospacedDigit().weight(.medium))
                .foregroundStyle(.white.opacity(dragFraction == nil ? 0.6 : 1))
                .animation(dragFraction == nil ? Self.release : Self.press, value: dragFraction == nil)
                // Where Music says it: under the bar, between the times.
                .overlay {
                    if let mixing {
                        MixingBadge(mixing: mixing, compact: true, glass: false)
                            .foregroundStyle(.white.opacity(0.85))
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .animation(.smooth(duration: 0.4), value: mixing)
            }
            .accessibilityElement()
            .accessibilityLabel("Position")
            .accessibilityValue("\(format(fraction * duration)) of \(format(duration))")
            .accessibilityAdjustableAction { direction in
                let step: TimeInterval = direction == .increment ? 10 : -10
                player.seek(to: player.position() + step)
            }
        }
        .sensoryFeedback(trigger: edge) { _, new in new == nil ? nil : .selection }
        // A song brought back at launch isn't loaded until play is pressed, but its place can
        // still be moved: play then starts from there.
        .disabled(!player.canSeek)
    }

    /// Where the finger left the bar, the song goes, if it moved at least `minimumMove` of it.
    private func finishDrag(minimumMove: Double) {
        if let dragFraction, let dragStart, abs(dragFraction - dragStart) >= minimumMove {
            player.seek(to: dragFraction * max(player.duration, 1))
        }
        dragFraction = nil
        dragStart = nil
        edge = nil
    }

    /// How the bar and what labels it answer a finger coming down, and lifting; the volume
    /// bar's too. Timed from a screen recording of Music: everything eases out over about a
    /// quarter of a second, with no overshoot either way.
    static let press = Animation.smooth(duration: 0.3)
    static let release = Animation.smooth(duration: 0.25)
    /// Measured from Music on an iPhone: pressed, its progress bar reaches 9 points further out at
    /// each end and goes from 6 to 16 points thick, and the times grow by a tenth.
    static let pressedGrow: CGFloat = 9
    static let pressedScale: CGFloat = 1.1

    /// Past an end the bar gives less the further the finger goes, as a scroll view does.
    static func rubberBand(_ distance: CGFloat) -> CGFloat {
        // Music's volume bar gives about 13 points at most.
        let limit: CGFloat = 15
        let given = limit * (1 - 1 / (abs(distance) * 0.55 / limit + 1))
        return distance < 0 ? -given : given
    }

    private func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "0:00" }
        return Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// The phone's media volume as a bar drawn like the progress bar, speaker symbols either
/// side and centred on it. It follows the hardware buttons, and while it is on screen
/// the system's volume overlay stays away, as in Music. Like the progress bar it moves by
/// the distance dragged, so brushing its loud end never jumps to full volume.
struct VolumeSlider: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var quietFeedback = 0
    @State private var loudFeedback = 0
    #if os(iOS)
    // SwiftUI can recreate the slider value several times in one presentation.
    // Defer the audio session read and KVO setup until its state is installed.
    @MainActor private final class VolumeState {
        lazy var system = SystemVolume()
    }
    @State private var volumeState = VolumeState()
    private var volume: SystemVolume { volumeState.system }
    /// The player has finished growing out of the mini-player. Making the system's volume view
    /// waits on another process for about 20 ms, which held up every opening (#77).
    @State private var hasOpened = false
    #endif
    @State private var dragging = false
    /// The level when the finger came down.
    @State private var dragStart: Float?
    /// Where the finger has put the volume. Shown while it drags in place of what the phone
    /// reports, which comes back a moment late and pulled the bar behind the finger in jerks.
    @State private var dragLevel: Float?
    @State private var overshoot: CGFloat = 0
    /// The end the finger has pushed the volume to: full gets a firm tap, silence a light one.
    @State private var edge: HorizontalEdge?
    @GestureState private var touching = false
    /// The volume running on after a flick, slowing to a stop.
    @State private var glide: Task<Void, Never>?
    /// Music's volume bar, pressed, reaches 5 points further out at each end, and its speakers
    /// move out with it.
    static let pressedGrow: CGFloat = 5
    /// Its speakers move further out than the bar's ends: 8 points, measured from Music.
    static let iconShift: CGFloat = 8
    // Volume settles more gently than the seek bar; endpoint symbol motion has its own timing.
    static let press = Animation.smooth(duration: 0.4)
    static let release = Animation.smooth(duration: 0.35)

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.scaledSystem(size: 15))
                .symbolEffect(.bounce.byLayer, options: .speed(1), value: quietFeedback)
                .symbolEffectsRemoved(reduceMotion)
                .modifier(PressedIcon(pressed: dragging))
                .offset(x: (dragging ? -VolumeSlider.iconShift : 0) + min(0, Scrubber.rubberBand(overshoot)))
                .animation(dragging ? Self.press : Self.release, value: dragging)
                .accessibilityHidden(true)
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Rectangle().fill(.white.opacity(dragging ? 1 : 0.85))
                        .frame(width: max(0, width * CGFloat(shownLevel)))
                        // Changes from the volume buttons ease in with the system's smooth spring;
                        // under the finger, and gliding on after it, the bar is moved directly.
                        .animation(dragging || dragLevel != nil ? nil : .smooth, value: shownLevel)
                }
                .clipShape(.capsule)
                .frame(height: dragging ? 12 : 6)
                .modifier(PressedBar(pressed: dragging, grow: Self.pressedGrow, overshoot: overshoot, width: width))
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($touching) { _, touching, _ in touching = true }
                        .onChanged { value in
                            dragging = true
                            glide?.cancel()
                            glide = nil
                            let start = dragStart ?? (Platform.isMac ? Float(value.startLocation.x / width) : level)
                            dragStart = start
                            // As on the progress bar: against the widened bar, so it keeps pace.
                            let raw = start + Float(value.translation.width / (width + 2 * Self.pressedGrow))
                            let next = min(1, max(0, raw))
                            // Past an end the bar stretches by however far the finger is past the
                            // bar or past where the volume ran out, whichever is further: moving
                            // by the distance dragged, a finger can reach the bar's end before
                            // the volume reaches full, and the bar still has to give.
                            let x = value.location.x
                            overshoot = next == 1 ? max(CGFloat(raw - 1) * width, x - width, 0)
                                : next == 0 ? min(CGFloat(raw) * width, x, 0) : 0
                            edge = value.translation.width == 0 ? nil : next == 1 ? .trailing : next == 0 ? .leading : nil
                            // A touch alone changes nothing, as on the progress bar.
                            guard next != shownLevel else { return }
                            dragLevel = next
                            setLevel(next)
                        }
                        .onEnded { value in finishDrag(speed: Float(value.velocity.width / (width + 2 * Self.pressedGrow))) })
            }
            .frame(height: 24)
            // As on the progress bar: a drag the sheet's swipe took over still lets go.
            .onChange(of: touching) { _, touching in
                if !touching, dragging { finishDrag(speed: 0) }
            }
            // The bar and speakers share the slower volume press/release transition.
            .animation(dragging ? Self.press : Self.release, value: dragging)
            Image(systemName: "speaker.wave.3.fill")
                .font(.scaledSystem(size: 15))
                .symbolEffect(.bounce.byLayer, options: .speed(1), value: loudFeedback)
                .symbolEffectsRemoved(reduceMotion)
                .modifier(PressedIcon(pressed: dragging))
                .offset(x: (dragging ? VolumeSlider.iconShift : 0) + max(0, Scrubber.rubberBand(overshoot)))
                .animation(dragging ? Self.press : Self.release, value: dragging)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .foregroundStyle(.white.opacity(0.6))
        .onChange(of: iconState) { old, new in
            // Answer only at the reached end, including a fresh push at the same limit.
            // Lifting or moving away must not replay the feedback.
            guard !reduceMotion, let limit = new.limit,
                  new.limit != old.limit || (new.isPushing && !old.isPushing) else { return }
            if limit == .leading { quietFeedback += 1 } else { loudFeedback += 1 }
        }
        .sensoryFeedback(trigger: edge) { _, new in
            switch new {
            case .trailing: .impact(weight: .medium)
            case .leading: .selection
            case nil: nil
            }
        }
        #if os(iOS)
        .background {
            if !Platform.isMac, hasOpened || dragging { HiddenSystemVolumeView(volume: volume).frame(width: 1, height: 1).clipped() }
        }
        .task {
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            hasOpened = true
        }
        #endif
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue(Text(Double(level), format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            setLevel(level + (direction == .increment ? 0.0625 : -0.0625))
        }
    }

    private var shownLevel: Float { dragLevel ?? level }

    private struct IconState: Equatable {
        var limit: HorizontalEdge?
        var isPushing: Bool
    }

    private var iconState: IconState {
        IconState(limit: shownLevel <= 0 ? .leading : shownLevel >= 1 ? .trailing : nil,
                  isPushing: edge != nil)
    }

    /// The finger lifted, moving at `speed` bars a second. A flick carries the volume on at the
    /// finger's own speed and slows quickly, as Music's does; a finger that stopped leaves it
    /// where it is. Running into an end, it stops there.
    private func finishDrag(speed: Float) {
        withAnimation(Self.release) {
            dragging = false
            overshoot = 0
        }
        dragStart = nil
        edge = nil
        let from = shownLevel
        let heading: Float = speed > 0 ? 1 : 0
        guard abs(speed) > 0.3, from != heading else {
            dragLevel = nil
            finishSetting()
            return
        }
        // Measured from a screen recording of Music: the volume carries on at the finger's
        // speed and loses about a fifth of it every frame, a time constant of 0.08 s, so it
        // travels the finger's speed × 0.08 s and is still within about a third of a second.
        let fade = 0.08
        let v = Double(abs(speed))
        let stop = fade * log(v / 0.05)
        let direction: Float = speed > 0 ? 1 : -1
        let began = Date.now
        glide = Task { @MainActor in
            while !Task.isCancelled {
                let t = min(stop, Date.now.timeIntervalSince(began))
                let travelled = v * fade * (1 - exp(-t / fade))
                let next = min(1, max(0, from + direction * Float(travelled)))
                dragLevel = next
                setLevel(next)
                if next == heading {
                    // Run into an end, it taps as a finger pushing there does.
                    edge = heading == 1 ? .trailing : .leading
                    break
                }
                if t >= stop { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
            guard !Task.isCancelled else { return }
            dragLevel = nil
            glide = nil
            finishSetting()
        }
    }

    private func finishSetting() {
        #if os(iOS)
        volume.finish()
        #endif
    }

    /// The phone's media volume; on the Mac, where no app can set the system's, Koda's own.
    private var level: Float {
        #if os(iOS)
        Platform.isMac ? player.volume : volume.level
        #else
        player.volume
        #endif
    }

    private func setLevel(_ value: Float) {
        let clamped = min(1, max(0, value))
        #if os(iOS)
        if Platform.isMac { player.volume = clamped } else { volume.set(clamped) }
        #else
        player.volume = clamped
        #endif
    }
}

/// A bar under the finger reaches `grow` points further out at each end; the volume bar also
/// stretches after a finger past either end, springing back when let go, as Music's does.
private struct PressedBar: ViewModifier {
    let pressed: Bool
    let grow: CGFloat
    var overshoot: CGFloat = 0
    let width: CGFloat

    func body(content: Content) -> some View {
        let width = max(width, 1)
        // Stretched from the middle and moved by half, so the far end stays put either way and
        // springs back cleanly (an anchor switching ends mid-spring dragged the far end along).
        let stretch = Scrubber.rubberBand(overshoot)
        content
            .scaleEffect(x: 1 + abs(stretch) / width, y: 1)
            .offset(x: stretch / 2)
            .scaleEffect(x: pressed ? 1 + 2 * grow / width : 1, y: 1)
    }
}

/// A speaker beside the volume bar: while the bar is held it grows and brightens, as Music's do.
private struct PressedIcon: ViewModifier {
    let pressed: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed ? 1.08 : 1)
            .foregroundStyle(.white.opacity(pressed ? 1 : 0.6))
            .animation(pressed ? VolumeSlider.press : VolumeSlider.release, value: pressed)
    }
}

#if os(iOS)

/// The phone's media volume: read from the audio session, set through the slider inside
/// an MPVolumeView, which is the one way an app can change it.
@MainActor
@Observable
final class SystemVolume {
    private(set) var level: Float
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored weak var volumeView: MPVolumeView?
    @ObservationIgnored private var settle: Task<Void, Never>?
    @ObservationIgnored private var lastSent = Date.distantPast
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var unsent: Float?

    init() {
        level = AVAudioSession.sharedInstance().outputVolume
        observation = Self.observe { [weak self] value in
            Task { @MainActor in self?.reported(value) }
        }
    }

    /// The phone reports each change a moment after it is made, and works through a run of
    /// them in turn. Reports soon after one of Koda's own are it catching up, behind the finger,
    /// so they are left out: they pulled the bar back after the finger lifted. The check in
    /// `send` reads the result once the phone has caught up.
    private func reported(_ value: Float) {
        guard unsent == nil, Date.now.timeIntervalSince(lastSent) > Self.catchUp else { return }
        level = value
    }

    /// Shown at once; passed to the phone at most every `interval`. A drag sent every frame
    /// queued more changes than the phone kept up with, and it went on applying old ones after
    /// the finger lifted, so the volume slid back.
    func set(_ value: Float) {
        level = value
        unsent = value
        let wait = Self.interval - Date.now.timeIntervalSince(lastSent)
        guard wait > 0 else { return sendUnsent() }
        guard waiting == nil else { return }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            self?.waiting = nil
            self?.sendUnsent()
        }
    }

    /// The finger lifted: where it left the volume goes to the phone now.
    func finish() {
        waiting?.cancel()
        waiting = nil
        sendUnsent()
    }

    private static let interval: TimeInterval = 0.05
    private static let catchUp: TimeInterval = 1

    private func sendUnsent() {
        guard let value = unsent else { return }
        unsent = nil
        // Found each time: a slider kept from earlier went stale with Bluetooth headphones (the
        // volume view seems to build a new one when the route changes) and moved nothing.
        guard let slider = volumeView.flatMap(Self.slider(in:)) else { return }
        lastSent = .now
        slider.value = value
        slider.sendActions(for: .valueChanged)
        // Then held to what the system really did, so the bar never claims a change the
        // headphones didn't take. Read from the volume view's slider, which the system keeps
        // up to date: the audio session's figure stays stale until Koda has played something,
        // and pulled the bar back to the volume Koda opened with.
        settle?.cancel()
        settle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.catchUp))
            guard !Task.isCancelled, let self, unsent == nil else { return }
            level = volumeView.flatMap(Self.slider(in:))?.value ?? AVAudioSession.sharedInstance().outputVolume
        }
    }

    /// The phone's media volume now, 0 to 1.
    nonisolated static var current: Float { AVAudioSession.sharedInstance().outputVolume }

    /// Sets the phone's media volume when no volume bar is on screen to do it: another of the
    /// profile's devices turned it (Koda Cloud). An MPVolumeView's slider is still the only way
    /// in, so a near-invisible one joins Koda's window for a moment, as the bar's own does.
    static func set(fromAnywhere value: Float) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first else { return }
        let view = MPVolumeView(frame: CGRect(x: -10, y: -10, width: 1, height: 1))
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        window.addSubview(view)
        view.layoutIfNeeded()
        Task { @MainActor in
            // The view builds its slider when it lays out, which can be a moment after it joins.
            for _ in 0..<10 {
                if let slider = Self.slider(in: view) {
                    slider.value = min(1, max(0, value))
                    slider.sendActions(for: .valueChanged)
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            // Kept a moment longer, so the change is taken before the view that sent it goes.
            try? await Task.sleep(for: .seconds(1))
            view.removeFromSuperview()
        }
    }

    private static func slider(in view: UIView) -> UISlider? {
        for subview in view.subviews {
            if let slider = subview as? UISlider { return slider }
            if let slider = slider(in: subview) { return slider }
        }
        return nil
    }

    /// The observer runs on whatever thread the audio session reports from, so it is built
    /// outside the main actor.
    nonisolated static func observe(_ change: @escaping @Sendable (Float) -> Void) -> NSKeyValueObservation {
        AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { session, _ in
            change(session.outputVolume)
        }
    }
}

/// An MPVolumeView kept on screen but invisible: its slider sets the volume, and its
/// presence keeps the system's volume overlay from covering the player.
private struct HiddenSystemVolumeView: UIViewRepresentable {
    let volume: SystemVolume

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        // Not isHidden: a hidden volume view no longer keeps the overlay away.
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        // Its slider's glass thumb still showed, faintly, behind Koda's bar and moved with the
        // volume: nothing of it is drawn past this single point. (Replacing the thumb's image
        // hid it too, but then setting the slider no longer changed the volume.)
        view.clipsToBounds = true
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        volume.volumeView = view
    }
}

#endif

#if os(macOS)
struct AirPlayButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(.white, for: .normal)
        view.setRoutePickerButtonColor(NSColor(Color.accentColor), for: .active)
        return view
    }

    func updateNSView(_ view: AVRoutePickerView, context: Context) {}
}
#else
struct AirPlayButton: UIViewRepresentable {
    // Build one unused route picker while idle. Never reuse a mounted view.
    private static var prepared: AVRoutePickerView?

    static func prepare() {
        if prepared == nil { prepared = AVRoutePickerView() }
    }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = Self.prepared ?? AVRoutePickerView()
        Self.prepared = nil
        view.tintColor = .white
        view.activeTintColor = UIColor(Color.accentColor)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}

    static func dismantleUIView(_ view: AVRoutePickerView, coordinator: ()) {
        // Wait until the return has settled before preparing the next opening.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            prepare()
        }
    }
}
#endif
