import AVFoundation
import Foundation
import MediaPlayer
import Observation
import os
#if os(iOS)
import UIKit
#endif

private let traceEnabled = ProcessInfo.processInfo.environment["KODA_TRACE"] == "1"
private let log = Logger(subsystem: "Koda", category: "Player")

/// Engine events, printed only under `KODA_TRACE=1`.
func trace(_ message: @autoclosure () -> String) {
    guard traceEnabled else { return }
    let line = message()
    print("TRACE", String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)), line)
    log.debug("\(line, privacy: .public)")
}

/// The music player: the queue, the AVFoundation pipeline under it, and the
/// system's Now Playing surfaces.
///
/// `AVQueuePlayer` holds at most two items, the current song and the one the
/// queue says comes next, so a song that ends runs straight into the next
/// without a gap. With crossfade on, the next song waits instead on a player of
/// its own (`standby`); as the current song nears its end that player fades in
/// and becomes the main one, while the old one fades out and is let go. Every load is tagged with the queue occurrence it is for and
/// a generation; anything that comes back after the queue has moved on is
/// dropped rather than applied to whatever is current by then.
@MainActor
@Observable
public final class Player {
    public enum Phase: Equatable, Sendable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    /// Not observed as a whole: any change to it, a repeat tap included, would redraw every
    /// view showing the playing song, which is every song row in the app. Views watch the
    /// parts below instead, each published only when it actually changes.
    @ObservationIgnored public private(set) var queue = PlayQueue() {
        didSet { publishQueue() }
    }
    public private(set) var current: Song?
    /// What plays after the current song, in order.
    public private(set) var upcoming: [QueueItem] = []
    /// What was the current song since the app started, oldest first, skipped ones too: the queue's
    /// History shows it above the current song. The library's own holds only plays that count.
    public private(set) var played: [PlayedSong] = []
    /// When `played` begins.
    public let began = Date()
    @ObservationIgnored private var lastCurrent: QueueItem?
    @ObservationIgnored private var isGoingBack = false
    public private(set) var isShuffled = false
    public private(set) var repeatMode: RepeatMode = .off
    public private(set) var phase: Phase = .idle
    /// Whether the listener wants sound: true while loading or buffering a song they pressed play on.
    public private(set) var wantsToPlay = false
    /// True while the player waits on the network with the intent to play.
    public private(set) var isBuffering = false
    public private(set) var duration: TimeInterval = 0
    /// Keep playing related songs when the queue runs out.
    public var autoplay = true {
        didSet { persistSettings(); updateRemoteCommandState() }
    }
    /// Bring loud masters down to YouTube's loudness target, so songs play at a similar volume.
    public var normalizesVolume = true {
        didSet {
            persistSettings()
            applyLoudness(currentLoudnessDb)
        }
    }
    /// Keep songs on the phone as they stream, so they start at once next time.
    public var cachesWhileStreaming = true {
        didSet {
            persistSettings()
            if cachesWhileStreaming != oldValue { resetQueuePreparation() }
        }
    }
    /// Songs overlap as one ends and the next begins, the old fading out as the new fades in.
    /// Skips get a short fade too, so changing songs never cuts off mid-note.
    public var crossfades = true {
        didSet {
            persistSettings()
            guard crossfades != oldValue else { return }
            // The next song moves between the queue player and the standby player.
            resetQueuePreparation()
            armCrossfade()
        }
    }
    /// How long songs overlap when one runs into the next, in seconds.
    public var crossfadeDuration: TimeInterval = 5 {
        didSet {
            persistSettings()
            armCrossfade()
        }
    }
    /// AutoMix: each song's audio is measured (where the music starts and ends, how it ends,
    /// its tempo and beats) and every handover is planned like a DJ would: beats lined up with
    /// the bass swapped mid-way, a fade-out ridden, or a short blend on a hard ending. Takes
    /// the place of crossfade while on.
    public var autoMix = false {
        didSet {
            persistSettings()
            guard autoMix != oldValue else { return }
            AutoMixLog.note("AutoMix \(autoMix ? "on" : "off")")
            endTransition()
            autoMixPlan = nil
            // The next song is loaded again, with or without its mixer channel.
            resetQueuePreparation()
            armCrossfade()
        }
    }

    /// The equalizer preset every song plays through. Songs get a mixer channel while it is on;
    /// turning it on mid-song gives the playing song one at once rather than from the next.
    public var equalizer: EqualizerPreset = .off {
        didSet {
            persistSettings()
            guard equalizer != oldValue else { return }
            TransitionDSP.setEqualizer(equalizer.gains)
            if equalizer != .off { giveLoadedSongsChannels() }
            if oldValue == .off || equalizer == .off { resetQueuePreparation() }
        }
    }

    /// Stream quality on Wi‑Fi and other unmetered networks.
    public var unmeteredQuality: StreamQuality = .high {
        didSet { persistSettings(); if oldValue != unmeteredQuality { prepareNext() } }
    }
    /// Stream quality on mobile data or a personal hotspot. Low Data Mode always streams the lighter format.
    public var meteredQuality: StreamQuality = .high {
        didSet { persistSettings(); if oldValue != meteredQuality { prepareNext() } }
    }

    @ObservationIgnored var meteredConnection: () -> Bool = { NetworkPath.shared.isExpensive }
    @ObservationIgnored var lowDataMode: () -> Bool = { NetworkPath.shared.isConstrained }

    /// Choose quality on the current connection, including when a prepared song is selected.
    private var streamQuality: StreamQuality {
        if lowDataMode() { return .dataSaver }
        return meteredConnection() ? meteredQuality : unmeteredQuality
    }

    /// How songs change over: the three choices of Settings' Song Transitions.
    public enum Transitions: String, CaseIterable, Sendable {
        case autoMix, crossfade, off

        /// What a tap on the button beside Autoplay turns to, as Repeat goes round.
        public var next: Transitions {
            switch self {
            case .off: .crossfade
            case .crossfade: .autoMix
            case .autoMix: .off
            }
        }
    }

    public var transitions: Transitions {
        get { autoMix ? .autoMix : crossfades ? .crossfade : .off }
        set {
            switch newValue {
            case .autoMix:
                autoMix = true
            case .crossfade:
                autoMix = false
                crossfades = true
            case .off:
                autoMix = false
                crossfades = false
            }
        }
    }

    public func cycleTransitions() {
        transitions = transitions.next
    }

    /// An AutoMix transition under way, for the "Mixing" badge on Now Playing and the player bar.
    public struct Mixing: Equatable, Sendable {
        public var style: TransitionPlan.Style
        public var from: String
        public var to: String
        /// The outgoing song's cover, for Now Playing to dissolve into the new one.
        public var fromArtwork: Artwork?
        /// When the two songs start to overlap, and for how long.
        public var started: Date
        public var overlap: TimeInterval
        /// Where the outgoing song was at that moment, and its length, for its fading bar.
        public var fromPosition: TimeInterval
        public var fromDuration: TimeInterval
        /// The shared beat while beats are locked: one beat's moment and the period.
        public var beat: Date?
        public var beatPeriod: TimeInterval?

        /// How far through the overlap, 0 to 1.
        public func progress(at date: Date) -> Double {
            guard overlap > 0 else { return 1 }
            return min(1, max(0, date.timeIntervalSince(started) / overlap))
        }

        /// The outgoing song's progress through itself at `date`.
        public func outgoingFraction(at date: Date) -> Double {
            guard fromDuration > 0 else { return 1 }
            return min(1, (fromPosition + max(0, date.timeIntervalSince(started))) / fromDuration)
        }
    }

    public private(set) var mixing: Mixing?

    /// The fade a skip gets with crossfade on: long enough not to click, short enough to feel instant.
    public static let skipFade: TimeInterval = 0.12
    /// Where songs' audio is kept on the phone. A song held whole plays from its file, with
    /// no request to YouTube; nil plays everything from YouTube.
    @ObservationIgnored public var audioStore: AudioStore?

    /// The last known position and when it was sampled; `position(at:)` runs it forward.
    public private(set) var timeAnchor = TimeAnchor(position: 0, date: .distantPast, rate: 0)
    /// A seek AVFoundation hasn't finished; the newest one's number.
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var seekGeneration = 0
    /// The song is being run through with a skip button held down.
    public private(set) var isScanning = false
    @ObservationIgnored private var scan: Task<Void, Never>?

    public struct TimeAnchor: Equatable, Sendable {
        public var position: TimeInterval
        public var date: Date
        public var rate: Double
    }

    /// Pause when the current song ends instead of going on, with the next song loaded and ready; for the sleep timer.
    public var stopsAtEndOfSong = false {
        didSet { avPlayer.actionAtItemEnd = stopsAtEndOfSong ? .pause : .advance }
    }

    /// Called when a song starts playing.
    public var onSongStarted: ((Song) -> Void)?
    /// A song heard long enough to count as a play (`ListeningLedger`): the play's id, the song,
    /// when it started and how long it has been heard. For the listening history.
    public var onPlayCounted: ((_ play: UUID, _ song: Song, _ started: Date, _ heard: TimeInterval) -> Void)?
    /// A play handed over from another device (`carryOn`) heard long enough, all of it
    /// together, to count: as `onPlayCounted`, `started` being the exact moment it started there.
    public var onPlayCarried: ((_ play: UUID, _ song: Song, _ started: Date, _ heard: TimeInterval) -> Void)?
    /// A counted play heard for longer, by its id.
    public var onPlayHeard: ((_ play: UUID, _ heard: TimeInterval) -> Void)?
    /// Called every few seconds of actual sound with the seconds heard since the last call, for listening stats.
    public var onListened: ((Song, TimeInterval) -> Void)?
    /// The same two moments for one occurrence in the queue, so a song repeated is a new play: for scrobbling.
    public var onItemStarted: ((QueueItem) -> Void)?
    public var onItemHeard: ((QueueItem, TimeInterval) -> Void)?
    /// Songs the listener asked not to be offered; radio and autoplay leave them out.
    public var isUnwanted: ((Song) -> Bool)?
    /// Prepare small covers alongside the queue so the previous song is never
    /// the placeholder for a slow full-size artwork request.
    @ObservationIgnored public var prepareArtwork: (@MainActor (URL) async -> Void)?
    /// Loads artwork for the lock screen; set by the app, which owns image decoding.
    public var artworkLoader: (@MainActor (URL) async -> MPMediaItemArtwork?)?
    /// The song's animated covers for the Lock Screen, keyed by Now Playing property
    /// (`MPNowPlayingInfoProperty1x1AnimatedArtwork`, …); set by the app, which owns the setting.
    public var animatedArtworkLoader: (@MainActor (Song) async -> [String: MPMediaItemAnimatedArtwork])?

    public let music: YouTubeMusic
    /// The player the current song plays on. Replaced when a crossfade or a faded skip hands
    /// over to another one; `attach` moves the observers along with it.
    private var avPlayer = AVQueuePlayer()
    /// With crossfade on, the next song loaded and paused on a player of its own.
    private var standby: (player: AVQueuePlayer, item: AVPlayerItem, id: UUID, stream: ResolvedStream)?
    /// The stream the main player's song came from, for AutoMix to measure.
    private var currentStream: ResolvedStream?
    private let storage: URL?

    /// The occurrence each loaded AVPlayerItem plays.
    private var occurrences: [ObjectIdentifier: UUID] = [:]
    /// Items put behind the current one, with the stream each was made from; becoming current
    /// means a song changed at its start.
    private var preloaded: [ObjectIdentifier: ResolvedStream] = [:]
    /// The item AVFoundation played last, to tell a song that finished from one it dropped.
    private var lastAVItem: AVPlayerItem?
    private var itemStatusObservation: NSKeyValueObservation?
    private var stallWatchdog: Task<Void, Never>?
    /// How long the player may wait on the network, wanting to play, before the song is reloaded.
    var stallTimeout: Duration = .seconds(15)
    /// Test seam: rewrite a stream before it is played.
    var streamRewriter: ((ResolvedStream) -> ResolvedStream)?
    /// Other catalogues share this player's queue and native system controls.
    @ObservationIgnored public var externalStream: (@MainActor (Song, StreamQuality) async throws -> ResolvedStream)?
    /// The artist's own upload elsewhere, for a song YouTube age-restricts, or won't play and has
    /// no other upload of. Gets the length YouTube gave.
    @ObservationIgnored public var ageRestrictedStream: (@MainActor (Song, StreamQuality) async throws -> ResolvedStream)?
    /// Songs whose audio came from there, from another upload or as the signed-in account, by id:
    /// never kept as a file, and no fault of the anonymous identity when they fail.
    @ObservationIgnored private var playingElsewhere: Set<String> = []
    /// Songs passed over one after another with none playing in between.
    @ObservationIgnored private var brokenInARow = 0
    private static let brokenLimit = 3
    /// The song Previous was pressed on, until an earlier one plays: a song that turns out to be
    /// unavailable on the way is passed backwards, never forwards to where the listener came from.
    @ObservationIgnored private var goingBackFrom: UUID?
    /// Occurrences found to be unavailable, which Previous passes over without trying them again.
    @ObservationIgnored private var unavailable: Set<UUID> = []
    /// Why Previous led back to the song it was pressed on; gone after a few seconds.
    public private(set) var notice: String?
    @ObservationIgnored private var noticeEnd: Task<Void, Never>?
    private var generation = 0
    @ObservationIgnored private var preparations: [UUID: QueuePreparation] = [:]
    @ObservationIgnored private var currentLookup: Task<ResolvedStream, Error>?
    public private(set) var unavailableUpcoming: Set<UUID> = []
    @ObservationIgnored private var motionCheck: Task<Void, Never>?
    @ObservationIgnored private var startup: (at: ContinuousClock.Instant, mode: String, resolved: Duration?)?
    var preparedCount: Int { preparations.values.filter { $0.item != nil }.count }
    /// Occurrences already retried after a mid-play failure, so a broken song is skipped rather than looped.
    private var retried: Set<UUID> = []
    @ObservationIgnored private var lastNext: ContinuousClock.Instant?
    @ObservationIgnored private var artworkDelay: Task<Void, Never>?
    /// Let the cover expand before competing for frames with widget snapshots,
    /// mesh colours, full resolution art and animated album loops.
    public private(set) var defersArtworkEffects = false
    private var pendingNext: Task<Void, Never>?
    public var isSkippingRapidly: Bool { pendingNext != nil }
    private var extendingWithRadio = false
    private var startedReported: UUID?
    private var observations: [NSKeyValueObservation] = []
    private var timeObserver: Any?
    private var nowPlayingArtworkFor: URL?
    private var nowPlayingAnimatedFor: String?
    private var lastListenedTick: Date?
    /// What counts as a play, and how long each was heard.
    private var ledger = ListeningLedger()
    /// The occurrence the ledger was last told about, for the play it may record as it moves on.
    private var ledgerItem: QueueItem?
    /// When that occurrence first sounded: when its play started, paused time and all.
    private var ledgerItemStarted: Date?
    /// When the play the ledger recorded for that occurrence started, as it was recorded.
    private var ledgerItemRecorded: Date?
    /// The occurrence handed to another device with Play Here: its play goes on there, so it
    /// isn't counted here while it goes (`handOverPlay`, `keepPlay`).
    private var handedOccurrence: UUID?
    /// A play handed over from another device, carried on here: when it started there.
    private var carriedPlay: (occurrence: UUID, started: Date)?
    /// The playing song's loudness above target, kept so normalization can be switched mid-song.
    private var currentLoudnessDb: Double?
    /// The queue player's volume before any fade: Koda's level with normalization applied.
    private var baseVolume: Float = 1
    /// How far the current song has faded in, 0 to 1; multiplies `baseVolume`.
    private var fadeGain: Float = 1
    private var fadeIn: Task<Void, Never>?
    /// The last main player, playing on by itself while its song fades out.
    private var tail: AVQueuePlayer?
    private var tailFade: Task<Void, Never>?
    /// Fires when the playing song is `crossfadeDuration` from its end.
    private var crossfadeObserver: Any?
    private var lastPersisted = Date.distantPast

    // AutoMix
    private struct PlanKey: Equatable {
        var from: UUID
        var to: UUID
        /// The rate the outgoing song plays at, which the plan's tempo match is made for.
        var outgoingRate: Double
    }

    /// The rate the playing song was started at: not 1 after an AutoMix transition matched a
    /// tempo, until the song next starts from a standstill (a playing player's rate is never
    /// changed; see `follow`).
    private var heardRate: Double = 1

    /// The planned handover from the current occurrence to the standby one.
    private var autoMixPlan: (key: PlanKey, plan: TransitionPlan)?
    private var planning: PlanKey?
    private var analyzer: AutoMixAnalyzer?
    /// Follows a transition under way: checks the timing, logs levels, ends it.
    private var transitionTask: Task<Void, Never>?
    /// Until then the new main player is waiting for its scheduled start, not buffering.
    private var scheduledStart: Date?
    /// How long before its cue a transition is set up; the next song is then scheduled on the clock.
    static let autoMixLead: TimeInterval = 0.3
    /// Crossfade or AutoMix: the next song waits on the standby player.
    private var usesStandby: Bool { crossfades || autoMix }
    /// Songs play through a mixer channel (`TransitionDSP`) for AutoMix's moves or the equalizer.
    private var usesChannels: Bool { autoMix || equalizer != .off }

    public init(music: YouTubeMusic, storageDirectory: URL? = nil) {
        self.music = music
        storage = storageDirectory
        AutoMixLog.configure(directory: storageDirectory)
        avPlayer.actionAtItemEnd = .advance
        attach(avPlayer)
        observePlayer()
        configureRemoteCommands()
        restore()
    }

    // MARK: - Reading

    /// Copy into the observed parts what changed in the queue, and nothing else, so a
    /// view is told only when the part it shows is different.
    private func notePlayed() {
        let item = queue.current
        guard item?.id != lastCurrent?.id else { return }
        defer { lastCurrent = item }
        guard let left = lastCurrent else { return }
        // Previous takes the song out of History again, with whatever came after it.
        if isGoingBack, let item {
            if let index = played.lastIndex(where: { $0.item == item.id }) { played.removeSubrange(index...) }
            return
        }
        played.append(PlayedSong(song: marked(left.song), item: left.id))
        if played.count > Self.playedLimit { played.removeFirst(played.count - Self.playedLimit) }
    }

    private static let playedLimit = 200

    /// Empty the queue's History. The library's, which Recap and Taste are made from, stays.
    public func clearPlayed() { played = [] }

    /// Take one song out of the queue's History.
    public func removePlayed(_ id: PlayedSong.ID) { played.removeAll { $0.id == id } }

    private func publishQueue() {
        notePlayed()
        let song = queue.current.map { marked($0.song) }
        if current != song {
            current = song
            if notice != nil { notice = nil }
        }
        if isShuffled != queue.isShuffled { isShuffled = queue.isShuffled }
        if repeatMode != queue.repeatMode { repeatMode = queue.repeatMode }
        let next = queue.upcoming.map { QueueItem(song: marked($0.song), id: $0.id) }
        if upcoming != next { upcoming = next }
    }

    /// Whether a song without a badge of its own is known to be explicit (`ExplicitMarks`). What
    /// is published for screens carries the answer; the queue keeps its songs as they came.
    @ObservationIgnored public var knownExplicit: ((Song) -> Bool)? {
        didSet { publishQueue() }
    }

    /// More songs are known to be explicit than when the queue was last published.
    public func explicitMarksChanged() { publishQueue() }

    private func marked(_ song: Song) -> Song {
        guard song.isExplicit == nil, knownExplicit?(song) == true else { return song }
        var song = song
        song.isExplicit = true
        return song
    }

    public var isMuted = false {
        didSet {
            avPlayer.isMuted = isMuted
            standby?.player.isMuted = isMuted
            tail?.isMuted = isMuted
        }
    }

    /// Koda's own level, 0 to 1, under the system's. The Mac has no system slider an app can
    /// drive, so its volume control sets this; normalization still applies on top.
    public var volume: Float = 1 {
        didSet { applyLoudness(currentLoudnessDb) }
    }

    /// How many songs AVFoundation holds right now: 2 when the next one is preloaded.
    var loadedItemCount: Int { avPlayer.items().count + (standby == nil ? 0 : 1) }
    /// A song is fading out on the side, for tests.
    var isFadingOut: Bool { tail != nil }

    /// The playhead at `date`, run forward from the last sample at the playing rate.
    public func position(at date: Date = Date()) -> TimeInterval {
        let value = timeAnchor.position + max(0, date.timeIntervalSince(timeAnchor.date)) * timeAnchor.rate
        return max(0, duration > 0 ? min(value, duration) : value)
    }

    // MARK: - Starting playback

    /// Replace the queue and play from `index`.
    public func play(_ songs: [Song], startAt index: Int = 0, shuffled: Bool = false) {
        guard !songs.isEmpty else { return }
        queue.replace(with: songs, startAt: index, shuffled: shuffled)
        retried = []
        forgetUnavailable()
        wantsToPlay = true
        listenerChose(queue.current)
        loadAfterSkip()
    }

    /// Take a queue another device handed over and carry on from `position`, playing or paused
    /// as it was there (Koda Cloud's "Take it here").
    public func take(_ handed: PlayQueue, at position: TimeInterval, playing: Bool) {
        guard let song = handed.current?.song else { return }
        cancelPendingNext()
        forgetUnavailable()
        queue = handed
        retried = []
        wantsToPlay = playing
        if playing {
            loadCurrent(at: position)
        } else {
            // As `stop` clears the old song, then as a restored queue waits: nothing loads until play.
            startup = nil
            motionCheck?.cancel()
            clearLoadedAudio()
            finishTail()
            cancelFadeIn()
            isBuffering = false
            duration = expectedLength(of: song)
            timeAnchor = TimeAnchor(position: position, date: Date(), rate: 0)
            phase = .idle
            updateNowPlaying()
            queueChanged()
        }
    }

    /// Play `song` and follow it with its radio.
    public func startRadio(from song: Song) {
        play([song])
        guard !song.isSoundCloud else { return }
        let seed = queue.current?.id
        Task {
            guard let radio = try? await music.radio(for: song.id) else { return }
            guard queue.current?.id == seed else { return }
            queue.append(radio.songs.filter { $0.id != song.id && isUnwanted?($0) != true })
            persistQueue()
            prepareNext()
        }
    }

    // MARK: - Transport

    /// `source` names who asked, for the log: a pause nobody remembers asking for has to be traced.
    public func togglePlayPause(from source: String = "unnamed caller") {
        AutoMixLog.note("\(wantsToPlay ? "pause" : "play") asked by \(source)")
        wantsToPlay ? pause(from: source) : resume()
    }

    /// Done once the audio session asked for last is up.
    @ObservationIgnored private var audioSessionReady: Task<Void, Never>?

    public func resume() {
        guard queue.current != nil else { return }
        AutoMixLog.note("play at \(position().s1) s")
        wantsToPlay = true
        activateAudioSession()
        if avPlayer.currentItem == nil || phase != .ready {
            if case .failed = phase, let item = queue.current {
                retried.remove(item.id)
                listenerChose(item)
            }
            loadCurrent(at: timeAnchor.position)
        } else {
            prepareNext()
            restoreStallWaiting()
            // From a standstill it plays at its own tempo again (`play` is rate 1), which is safe
            // where changing it while playing isn't; the coming transition is planned anew for it.
            let wasStretched = heardRate != 1
            heardRate = 1
            avPlayer.play()
            monitorStart()
            if wasStretched { armCrossfade() }
        }
        updateNowPlaying()
    }

    public func pause(from source: String = "unnamed caller") {
        AutoMixLog.note("paused at \(position().s1) s by \(source)")
        if isSkippingRapidly {
            // Keep the chosen occurrence seekable, like a restored queue. Play loads it.
            cancelPendingNext()
            phase = .idle
            isBuffering = false
        }
        lastNext = nil
        silentSince = nil
        motionCheck?.cancel()
        wantsToPlay = false
        endTransition()
        finishTail()
        cancelFadeIn()
        avPlayer.pause()
        sampleTime()
        updateNowPlaying()
        persistQueue()
    }

    public func next() {
        guard queue.current != nil else { return }
        AutoMixLog.note("queue next requested at position \(queue.currentIndex ?? -1)")
        brokenInARow = 0
        goingBackFrom = nil
        if nextPlayable(automatic: false) == nil {
            extendWithRadio(thenAdvance: true)
            return
        }
        let tap = ContinuousClock.now
        let rapid = lastNext.map { $0.duration(to: tap) < .milliseconds(240) } ?? false
        guard let item = advancePlayable(automatic: false) else { return }
        if rapid {
            selectDuringBurst(item)
        } else {
            move(to: item)
        }
        lastNext = tap
        artworkDelay?.cancel()
        defersArtworkEffects = true
        artworkDelay = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.defersArtworkEffects = false
        }
    }

    /// The first Next starts normally, even from pause. Subsequent taps advance the
    /// selection immediately but only the final one needs a new audio pipeline.
    private func selectDuringBurst(_ item: QueueItem) {
        if !isSkippingRapidly {
            clearLoadedAudio()
            finishTail()
            startup = nil
            motionCheck?.cancel()
            wantsToPlay = true
            phase = .loading
            isBuffering = true
            timeAnchor = TimeAnchor(position: 0, date: Date(), rate: 0)
        }
        duration = expectedLength(of: item.song)
        pendingNext?.cancel()
        pendingNext = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard !Task.isCancelled, let self, self.queue.current?.id == item.id else { return }
            self.pendingNext = nil
            self.move(to: item, afterBurst: true)
            self.persistQueue()
        }
    }

    private func cancelPendingNext() {
        pendingNext?.cancel()
        pendingNext = nil
        lastNext = nil
    }

    /// The songs either side of this one, for the mini-player to show as it is swiped. Nil where a
    /// swipe has none to show yet, as at the end of the queue, before autoplay has added more.
    public var itemBefore: QueueItem? { marked(previousPlayable) }

    public var itemAfter: QueueItem? { queue.current == nil ? nil : marked(nextPlayable(automatic: false)) }

    /// With the badge that was looked up, as the current song has it: the mini-player's titles are
    /// drawn before they are swiped to, and the E came late.
    private func marked(_ item: QueueItem?) -> QueueItem? { item.map { QueueItem(song: marked($0.song), id: $0.id) } }

    /// Back to the start of the song, or to the song before when already near the start or when
    /// `orRestart` is false, as a swipe on the mini-player asks. The song before is the nearest
    /// earlier one that can be played; without one, the song Previous was pressed on starts again.
    public func previous(orRestart: Bool = true) {
        guard let current = queue.current else { return }
        let failed = if case .failed = phase { true } else { false }
        let atStart = queue.history.isEmpty && queue.repeatMode == .off
        if orRestart && position() > 3 || atStart && !failed {
            seek(to: 0)
            return
        }
        brokenInARow = 0
        guard let item = previousPlayable else {
            if failed, returnToWhereBackStarted() { return }
            // One still loading starts from the beginning anyway, or leads back itself if it fails.
            if phase != .loading { seek(to: 0) }
            if !atStart, !failed { show(Self.nothingBefore) }
            return
        }
        // Pressed again on the way, it still leads back to the song that was playing.
        if goingBackFrom == nil { goingBackFrom = current.id }
        // The failure paused it; asking for another song is asking to hear it.
        if failed { wantsToPlay = true }
        goBack(to: item)
        loadAfterSkip()
    }

    private func goBack(to item: QueueItem) {
        isGoingBack = true
        queue.jump(to: item.id)
        isGoingBack = false
    }

    private static let nothingBefore = "Nothing before this song is available."

    /// The nearest earlier song not known to be unavailable, going round when repeating, but never
    /// as far as the song Previous was pressed on.
    private var previousPlayable: QueueItem? {
        queue.itemBefore { $0.id == goingBackFrom || !isUnavailable($0) }.flatMap { $0.id == goingBackFrom ? nil : $0 }
    }

    /// Found out in this queue, or remembered from the last time the song was looked for.
    private func isUnavailable(_ item: QueueItem) -> Bool {
        unavailable.contains(item.id)
            || music.standIns.answer(for: item.song.id) == .nothing && audioStore?.previewStream(item.song.id) == nil
    }

    /// Start the song Previous was pressed on again, as nothing before it plays. False when that
    /// is no way out: it is the current song, was removed from the queue, or can't be played either.
    private func returnToWhereBackStarted() -> Bool {
        guard let id = goingBackFrom else { return false }
        goingBackFrom = nil
        guard id != queue.current?.id, let item = queue.items.first(where: { $0.id == id }), !isUnavailable(item) else { return false }
        // Previous after a failure, which paused it.
        if case .failed = phase { wantsToPlay = true }
        queue.jump(to: id)
        loadCurrent(at: 0)
        show(Self.nothingBefore)
        return true
    }

    private func show(_ notice: String) {
        self.notice = notice
        noticeEnd?.cancel()
        noticeEnd = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.notice = nil
        }
    }

    /// For another queue, or none.
    private func forgetUnavailable() {
        unavailableUpcoming.removeAll()
        unavailable.removeAll()
        goingBackFrom = nil
        noticeEnd?.cancel()
        notice = nil
    }

    public func jump(to id: UUID) {
        guard id != queue.current?.id, queue.jump(to: id) else { return }
        unavailableUpcoming.remove(id)
        goingBackFrom = nil
        listenerChose(queue.current)
        move(to: queue.current)
    }

    /// A song asked for by hand is looked for again, whatever was found out about it before.
    private func listenerChose(_ item: QueueItem?) {
        brokenInARow = 0
        if let item { unavailable.remove(item.id) }
        if let song = item?.song, music.standIns.answer(for: song.id) == .nothing { music.standIns.set(nil, for: song.id) }
    }

    /// Whether the bar can move the song: a loaded one, or one brought back at launch and not
    /// loaded yet, which then starts from wherever it was moved to.
    public var canSeek: Bool { queue.current != nil && (phase == .ready || phase == .idle) }

    public func seek(to seconds: TimeInterval) {
        let target = max(0, duration > 0 ? min(seconds, duration - 0.5) : seconds)
        if phase == .idle, avPlayer.currentItem == nil {
            // Nothing is loaded yet: the place is kept, and `resume` loads the song from it.
            timeAnchor = TimeAnchor(position: target, date: Date(), rate: 0)
            updateNowPlaying()
            persistQueue()
            return
        }
        if mixing != nil {
            // A seek mid-transition ends it: the old song goes, the new one plays plainly.
            endTransition()
            finishTail()
        }
        // Held at the new place until AVFoundation gets there: samples taken meanwhile could
        // still read the old time, and the bar jumped back to it before landing.
        seekGeneration += 1
        let token = seekGeneration
        isSeeking = true
        timeAnchor = TimeAnchor(position: target, date: Date(), rate: 0)
        avPlayer.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, token == self.seekGeneration else { return }
                self.isSeeking = false
                self.monitorStart()
                self.sampleTime()
                self.updateNowPlaying()
            }
        }
    }

    /// Jump back (negative) or ahead within the song, held inside its length.
    public func skip(by seconds: TimeInterval) {
        guard queue.current != nil, phase == .ready else { return }
        seek(to: position() + seconds)
    }

    // MARK: - Running through a song

    /// Run through the song, on or back, for as long as a skip button is held: the longer it is,
    /// the faster. The sound follows in snatches, as far as the network lets it. `endScan` plays on
    /// from where it got to.
    public func beginScan(forward: Bool) {
        guard canSeek, duration > 0, !isScanning, let song = queue.current?.id else { return }
        if mixing != nil {
            // As a seek does: the old song goes, the new one is run through.
            endTransition()
            finishTail()
        }
        seekGeneration += 1
        // The bar runs on by itself: samples of where the sound has got to would pull it back.
        isSeeking = true
        isScanning = true
        scan = Task { [weak self] in
            let started = ContinuousClock.now
            var heard = started
            while !Task.isCancelled {
                guard let self else { return }
                // It ran out, or something else was put on meanwhile.
                guard self.queue.current?.id == song else { self.abandonScan(); return }
                let held = started.duration(to: .now)
                let speed = held < .seconds(2) ? 6.0 : held < .seconds(5) ? 12 : 24
                let rate = forward ? speed : -speed
                if self.timeAnchor.rate != rate { self.timeAnchor = TimeAnchor(position: self.position(), date: Date(), rate: rate) }
                if self.phase == .ready, self.wantsToPlay, heard.duration(to: .now) > .milliseconds(350) {
                    // Short of the end, or the song would be over while it is still held.
                    let target = min(self.position(), max(0, self.duration - 3))
                    let near = CMTime(seconds: 0.5, preferredTimescale: 600)
                    _ = await self.avPlayer.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: near, toleranceAfter: near)
                    heard = .now
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    public func endScan() {
        guard isScanning else { return }
        let target = position()
        abandonScan()
        seek(to: target)
    }

    /// Leaves the song where its sound is.
    private func abandonScan() {
        guard isScanning else { return }
        scan?.cancel()
        scan = nil
        isScanning = false
        isSeeking = false
        sampleTime()
    }

    // MARK: - Queue editing

    public func setShuffle(_ on: Bool) {
        queue.setShuffle(on)
        queueChanged()
    }

    public func cycleRepeat() {
        queue.repeatMode = queue.repeatMode.next
        queueChanged()
    }

    public func setRepeat(_ mode: RepeatMode) {
        queue.repeatMode = mode
        queueChanged()
    }

    public func playNext(_ songs: [Song]) {
        let wasEmpty = queue.isEmpty
        queue.playNext(songs)
        if wasEmpty {
            wantsToPlay = true
            loadCurrent(at: 0)
        } else {
            queueChanged()
        }
    }

    public func addToQueue(_ songs: [Song]) {
        let wasEmpty = queue.isEmpty
        queue.append(songs)
        if wasEmpty {
            wantsToPlay = true
            loadCurrent(at: 0)
        } else {
            queueChanged()
        }
    }

    public func remove(_ id: UUID) {
        if queue.remove(id) { queueChanged() }
    }

    public func moveUpcoming(fromOffsets source: IndexSet, toOffset destination: Int) {
        queue.moveUpcoming(fromOffsets: source, toOffset: destination)
        queueChanged()
    }

    public func clearUpcoming() {
        queue.clearUpcoming()
        queueChanged()
    }

    /// Stop and empty the queue.
    public func stop() {
        artworkDelay?.cancel()
        defersArtworkEffects = false
        cancelPendingNext()
        startup = nil
        motionCheck?.cancel()
        generation += 1
        currentLookup?.cancel()
        currentLookup = nil
        for entry in preparations.values { entry.lookup.cancel() }
        preparations.removeAll()
        forgetUnavailable()
        endTransition()
        finishTail()
        cancelFadeIn()
        disarmCrossfade()
        discardStandby()
        avPlayer.removeAllItems()
        occurrences = [:]
        preloaded = [:]
        lastAVItem = nil
        queue.clear()
        wantsToPlay = false
        isBuffering = false
        phase = .idle
        duration = 0
        timeAnchor = TimeAnchor(position: 0, date: Date(), rate: 0)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        updateRemoteCommandState()
        persistQueue()
    }

    private func queueChanged() {
        if !unavailableUpcoming.isEmpty { unavailableUpcoming.formIntersection(queue.upcoming.map(\.id)) }
        prunePreparations()
        persistQueue()
        prepareNext()
        updateRemoteCommandState()
    }

    // MARK: - Loading

    /// Invalidate callbacks once when a burst starts. Keep prepared slots for
    /// the final selection, even if the previous player was still loading.
    private func clearLoadedAudio() {
        generation += 1
        // A new song drops any seek still on its way, so its samples aren't held back.
        seekGeneration += 1
        isSeeking = false
        currentLookup?.cancel()
        currentLookup = nil
        endTransition()
        disarmCrossfade()
        discardStandby()
        autoMixPlan = nil
        heardRate = 1
        avPlayer.removeAllItems()
        occurrences = [:]
        preloaded = [:]
        lastAVItem = nil
    }

    /// Make the queue's current song the one AVFoundation plays, from `position`, fading it
    /// in over `fadeIn` seconds when a skip faded the last one out.
    private func loadCurrent(at position: TimeInterval) {
        cancelPendingNext()
        clearLoadedAudio()
        let token = generation
        AutoMixLog.note("queue loading position \(queue.currentIndex ?? -1) metered=\(meteredConnection())")
        queue.trimHistory(keeping: Self.historyLimit)
        guard let item = queue.current else {
            phase = .idle
            return
        }
        let reserved = preparations.removeValue(forKey: item.id)
        prunePreparations()
        let quality = streamQuality
        let lookup: Task<ResolvedStream, Error>
        let detached: AVPlayerItem?
        let mode: String
        if let reserved, !reserved.failed, reserved.reusable(at: Date(), quality: quality) {
            detached = reserved.player == nil ? reserved.item : nil
            mode = detached != nil ? "buffered" : "pending"
            lookup = reserved.lookup
        } else {
            mode = "cold"
            detached = nil
            reserved?.lookup.cancel()
            let useIndex = !retried.contains(item.id)
            lookup = Task { try await audio(for: item.song, quality: quality, useIndex: useIndex) }
        }
        motionCheck?.cancel()
        startup = (.now, mode, nil)
        currentLookup = lookup
        // A song shown as playing from the old position would jump; show the new one at once.
        phase = .loading
        isBuffering = wantsToPlay
        duration = expectedLength(of: item.song)
        timeAnchor = TimeAnchor(position: position, date: Date(), rate: 0)
        updateNowPlaying()
        persistQueue()
        if wantsToPlay { activateAudioSession() }

        Task {
            do {
                let stream = try await lookup.value
                guard token == generation, queue.current?.id == item.id else { return }
                currentLookup = nil
                if let start = startup { startup?.resolved = start.at.duration(to: .now) }
                let playerItem = detached ?? makeItem(stream, song: item.song)
                if let detached { promote(detached) }
                if usesChannels, detached == nil {
                    // Its channel goes on before it plays; adding one to a playing item can glitch.
                    _ = await TransitionDSP.attach(to: playerItem, label: item.song.title)
                    guard token == generation, queue.current?.id == item.id else { return }
                }
                currentStream = stream
                occurrences[ObjectIdentifier(playerItem)] = item.id
                // A refused asset can be dropped before the main actor receives
                // the insertion callback. Keep its identity through that race.
                lastAVItem = playerItem
                watchStatus(of: playerItem, id: item.id)
                avPlayer.insert(playerItem, after: nil)
                if position > 1 {
                    await avPlayer.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    guard token == generation else { return }
                }
                if let total = stream.duration, total > 0 { duration = total }
                applyLoudness(stream)
                // Its category has to be in place before there is sound.
                await audioSessionReady?.value
                guard token == generation, queue.current?.id == item.id else { return }
                cancelFadeIn()
                phase = .ready
                brokenInARow = 0
                goingBackFrom = nil
                unavailable.remove(item.id)
                restoreStallWaiting()
                if wantsToPlay {
                    beginPlayback()
                    monitorStart()
                }
                sampleTime()
                updateNowPlaying()
                prepareNext()
                armCrossfade()
            } catch is CancellationError {
            } catch {
                guard token == generation, queue.current?.id == item.id else { return }
                currentLookup = nil
                handleLoadFailure(error, for: item)
            }
        }
    }

    private func handleLoadFailure(_ error: Error, for item: QueueItem) {
        switch error as? MusicError {
        case .unplayable:
            // A verdict on this video; the rest of the queue is fine.
            unavailable.insert(item.id)
            skipBroken(item, message: "This song isn't available")
        case .accountAudioUnavailable:
            skipBroken(item, message: "YouTube couldn't deliver this recording. Try again.")
        case .ageRestricted:
            unavailable.insert(item.id)
            skipBroken(item, message: "YouTube age-restricts this song, and Koda couldn't play it with your account or find the artist's upload on SoundCloud.")
        case .botCheck, .rateLimited, .badResponse(403), .badResponse(429):
            phase = .failed("YouTube is refusing playback right now. Try again in a little while.")
            isBuffering = false
            wantsToPlay = false
        default:
            phase = .failed((error as? SoundCloudError)?.errorDescription ?? "Couldn't load this song. Check your connection and try again.")
            isBuffering = false
            wantsToPlay = false
        }
        updateNowPlaying()
    }

    private func skipBroken(_ item: QueueItem, message: String) {
        guard queue.current?.id == item.id else { return }
        brokenInARow += 1
        let goingBack = goingBackFrom != nil, before = goingBack ? previousPlayable : nil
        if goingBack, before == nil, returnToWhereBackStarted() { return }
        if brokenInARow >= Self.brokenLimit {
            // Going on would run through a whole album in silence.
            AutoMixLog.note("queue stopped after \(brokenInARow) unavailable songs in a row")
            phase = .failed("Several songs in a row aren't available. Tap \(goingBack ? "Previous" : "Next") to go on.")
            isBuffering = false
            wantsToPlay = false
        } else if let before {
            goBack(to: before)
            loadCurrent(at: 0)
        } else if !goingBack, let next = nextPlayable(automatic: false), next.id != item.id {
            advancePlayable(automatic: false)
            loadCurrent(at: 0)
        } else {
            phase = .failed(message)
            isBuffering = false
            wantsToPlay = false
        }
    }

    /// Keep the next handoff and two skip targets. Low Data Mode only prepares
    /// the immediate handoff. Do not speculate beyond a string of broken tracks.
    private var lookahead: [QueueItem] {
        queue.preparationWindow(limit: lowDataMode() ? 1 : 3, excluding: unavailableUpcoming)
    }

    private func nextPlayable(automatic: Bool) -> QueueItem? {
        if unavailableUpcoming.isEmpty { return queue.peekNext(automatic: automatic) }
        return queue.preparationWindow(limit: 1, excluding: unavailableUpcoming, automatic: automatic).first
    }

    @discardableResult
    private func advancePlayable(automatic: Bool) -> QueueItem? {
        guard let item = nextPlayable(automatic: automatic) else { return nil }
        if queue.peekNext(automatic: automatic)?.id == item.id { return queue.advance(automatic: automatic) }
        return queue.jump(to: item.id) ? item : nil
    }

    /// Account changes must not carry a signed URL into another profile.
    public func resetQueuePreparation() {
        for entry in preparations.values { entry.lookup.cancel() }
        preparations.removeAll()
        unavailableUpcoming.removeAll()
        // Another account may be let play them.
        unavailable.removeAll()
        discardStandby()
        removeFromQueuePlayer(avPlayer.items().dropFirst())
        autoMixPlan = nil
        prepareNext()
    }

    private func prunePreparations() {
        let ids = Set(lookahead.map(\.id))
        let quality = streamQuality
        let now = Date()
        for (id, entry) in preparations where !ids.contains(id) || !entry.reusable(at: now, quality: quality) {
            entry.lookup.cancel()
            if ids.contains(id), entry.quality == quality, entry.item?.status == .failed {
                // Keep a failed reservation until foreground retry or window eviction.
                // An AVFoundation refusal must not spin up another request every tick.
                entry.failed = true
                entry.item = nil
                entry.player = nil
                entry.stream = nil
            } else {
                preparations[id] = nil
            }
        }
    }

    /// Each slot owns a single lookup and buffer. Repeated KVO notifications,
    /// editing the tail of a playlist and pressing Next all share that work.
    private func prepareNext() {
        guard phase == .ready, let currentItem = avPlayer.currentItem,
              occurrences[ObjectIdentifier(currentItem)] == queue.current?.id else { return }
        prunePreparations()
        let window = lookahead
        let wanted = window.first
        let queued = avPlayer.items().dropFirst()
        if let standby, standby.id != wanted?.id || preparations[standby.id]?.item !== standby.item {
            autoMixPlan = nil
            discardStandby()
        }
        if let loaded = queued.first, wanted.flatMap({ preparations[$0.id]?.item }) !== loaded {
            removeFromQueuePlayer(queued)
        }
        guard let wanted else {
            if autoplay, queue.upcoming.isEmpty, queue.repeatMode == .off { extendWithRadio(thenAdvance: false) }
            return
        }
        // Give the foreground stream first use of a slow connection.
        if wantsToPlay, startup != nil { return }
        for candidate in window where preparations[candidate.id] == nil {
            startPreparation(candidate)
        }
        guard let slot = preparations[wanted.id], let stream = slot.stream, let item = slot.item,
              standby == nil, avPlayer.items().count == 1 else { return }
        occurrences[ObjectIdentifier(item)] = wanted.id
        preloaded[ObjectIdentifier(item)] = stream
        if let player = slot.player {
            player.isMuted = isMuted
            standby = (player, item, wanted.id, stream)
            if autoMix { planAutoMix() }
        } else {
            avPlayer.insert(item, after: currentItem)
        }
        trace("preloaded next track")
    }

    private func startPreparation(_ candidate: QueueItem) {
        let id = candidate.id
        let quality = streamQuality
        let slot = QueuePreparation(quality: quality) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.audio(for: candidate.song, quality: quality)
        }
        preparations[id] = slot
        if !lowDataMode(), let prepareArtwork, let url = candidate.song.artwork?.url(pixels: 320) {
            slot.artwork = Task(priority: .utility) {
                guard !Task.isCancelled else { return }
                await prepareArtwork(url)
            }
        }
        Task { [weak self] in
            do {
                let stream = try await slot.lookup.value
                guard let self, self.preparations[id] === slot else { return }
                if let expiry = stream.expiresAt, expiry.timeIntervalSinceNow <= QueuePreparation.expiryMargin {
                    slot.failed = true
                    return
                }
                slot.stream = stream
                let item = self.makeItem(stream, song: candidate.song, preparing: true)
                if self.usesChannels { _ = await TransitionDSP.attach(to: item, label: candidate.song.title) }
                guard self.preparations[id] === slot else { return }
                slot.item = item
                if self.usesStandby {
                    let player = AVQueuePlayer()
                    player.isMuted = true
                    if self.autoMix { player.automaticallyWaitsToMinimizeStalling = false }
                    player.insert(item, after: nil)
                    slot.player = player
                }
                self.prepareNext()
            } catch {
                guard let self, self.preparations[id] === slot else { return }
                slot.failed = true
                // A network failure is not a verdict on a track. Let a foreground
                // request try again rather than silently skipping an offline queue.
                if QueuePreparation.unavailable(error), self.unavailableUpcoming.count < 6,
                   id != self.queue.current?.id {
                    self.unavailableUpcoming.insert(id)
                    if case .accountAudioUnavailable = error as? MusicError {} else { self.unavailable.insert(id) }
                    self.updateRemoteCommandState()
                    self.prepareNext()
                }
            }
        }
    }

    private func promote(_ item: AVPlayerItem) {
        item.preferredForwardBufferDuration = 6
        CachingLoader.promote(item.asset)
    }

    /// Channels for the songs already loaded, so the equalizer is heard on the playing one now.
    private func giveLoadedSongsChannels() {
        var items = avPlayer.items()
        if let standby { items.append(standby.item) }
        for item in items where TransitionDSP.of(item) == nil {
            let title = occurrences[ObjectIdentifier(item)].flatMap { id in queue.items.first { $0.id == id }?.song.title } ?? "song"
            Task { _ = await TransitionDSP.attach(to: item, label: title) }
        }
    }

    private func removeFromQueuePlayer(_ items: some Sequence<AVPlayerItem>) {
        for stale in items {
            occurrences[ObjectIdentifier(stale)] = nil
            preloaded[ObjectIdentifier(stale)] = nil
            avPlayer.remove(stale)
        }
    }

    private func discardStandby() {
        guard let standby else { return }
        occurrences[ObjectIdentifier(standby.item)] = nil
        preloaded[ObjectIdentifier(standby.item)] = nil
        // A reordered handoff can still be in the skip window.
        if preparations[standby.id]?.item !== standby.item { standby.player.removeAllItems() }
        self.standby = nil
    }

    #if DEBUG
    /// The songs of a UI test, which go on loading. YouTube has none of them, and when it said so
    /// quickly the player had gone through the whole queue before the test could look at it.
    @ObservationIgnored public var isMadeUp: ((Song) -> Bool)?
    #endif

    /// The song's audio: its file when the phone holds all of it, else a stream from YouTube.
    private func audio(for song: Song, quality: StreamQuality, useIndex: Bool = true) async throws -> ResolvedStream {
        try Task.checkCancellation()
        #if DEBUG
        if isMadeUp?(song) == true { try await Task.sleep(for: .seconds(3600)) }
        #endif
        if song.isSoundCloud {
            guard let externalStream else { throw SoundCloudError.unavailable }
            return try await externalStream(song, quality)
        }
        let file = audioStore?.completeStream(song.id)
        // A download starts at once, offline too, whichever recording it holds.
        if let file, !Self.isMusicVideoCut(file, of: song) || audioStore?.entry(song.id)?.isDownload == true { return file }
        var stream: ResolvedStream
        do {
            stream = try await youTubeAudio(for: song, file: file, quality: quality)
        } catch let error as MusicError {
            let length: TimeInterval?
            switch error {
            case .ageRestricted(let seconds), .accountAudioUnavailable(let seconds): length = seconds
            default: throw error
            }
            try Task.checkCancellation()
            guard let ageRestrictedStream else { throw error }
            var known = song
            known.duration = length ?? song.duration
            do { stream = try await ageRestrictedStream(known, quality) }
            catch SoundCloudError.noMatch { throw error }
            playingElsewhere.insert(song.id)
            return stream
        }
        try Task.checkCancellation()
        // AVAudioMix needs the progressive asset. Keep the original path for
        // effects, on Wi-Fi, for downloads, and as a one-time recovery path.
        if useIndex, !stream.containsVideo, meteredConnection() || lowDataMode(), !usesChannels,
           !stream.isHLS, !stream.url.isFileURL, streamRewriter == nil {
            stream.indexedPlaylist = await IndexedAudio.load(stream)
            try Task.checkCancellation()
        }
        return stream
    }

    /// The song's own video, or another public upload of the same recording when YouTube won't
    /// play that one here or has only the music video of it. `file` is what the phone holds.
    private func youTubeAudio(for song: Song, file: ResolvedStream?, quality: StreamQuality) async throws -> ResolvedStream {
        let answer = music.standIns.answer(for: song.id)
        switch answer {
        case .found(let standIn):
            do {
                let known = try await music.stream(for: standIn.videoId, quality: quality)
                playingElsewhere.insert(song.id)
                return known
            } catch let error as MusicError {
                try Task.checkCancellation()
                switch error {
                // Taken down since, or refused too: look again. Anything else is no verdict on it.
                case .unplayable, .ageRestricted, .accountAudioUnavailable: music.standIns.set(nil, for: song.id)
                default: throw error
                }
            }
        case .artistUpload(let length):
            if let ageRestrictedStream {
                var known = song
                known.duration = length ?? song.duration
                do {
                    let found = try await ageRestrictedStream(known, quality)
                    playingElsewhere.insert(song.id)
                    return found
                } catch SoundCloudError.noMatch {
                    music.standIns.set(nil, for: song.id)
                }
            }
        case .nothing where file == nil: throw MusicError.unplayable(nil)
        default: break
        }
        let stream: ResolvedStream
        if let file {
            stream = file
        } else {
            do { stream = try await music.stream(for: song.id, quality: quality) }
            catch MusicError.unplayable(let reason) {
                try Task.checkCancellation()
                return try await otherAudio(for: song, refusal: .unplayable(reason), quality: quality)
            }
            if stream.requiresAccount { playingElsewhere.insert(song.id) } else { playingElsewhere.remove(song.id) }
        }
        guard answer != .ownVideo, Self.isMusicVideoCut(stream, of: song) else { return stream }
        do {
            let proper = try await music.otherUpload(of: song, quality: quality, songsOnly: true)
            music.standIns.set(.found(proper.standIn), for: song.id)
            playingElsewhere.insert(song.id)
            return proper.stream
        } catch SoundCloudError.noMatch {
            music.standIns.set(.ownVideo, for: song.id)
        } catch {
            // The music video is still the song: a search that failed must not stop it.
            try Task.checkCancellation()
        }
        return stream
    }

    /// For a song YouTube refused. Without a match the refusal stands, and the queue moves on.
    private func otherAudio(for song: Song, refusal: MusicError, quality: StreamQuality) async throws -> ResolvedStream {
        // Only a search that ran to its end says there is nothing; that is worth remembering.
        var searched = false
        do {
            let found = try await music.otherUpload(of: song, quality: quality)
            music.standIns.set(.found(found.standIn), for: song.id)
            playingElsewhere.insert(song.id)
            return found.stream
        } catch SoundCloudError.noMatch {
            searched = true
        } catch MusicError.badResponse(200) {
            // Pages with nothing on them: no match, and nothing to go by tomorrow either.
        }
        // Anything else (no connection, the bot check, too many requests) is no verdict on the
        // song: skipping on it would run through the whole queue.
        try Task.checkCancellation()
        if let ageRestrictedStream {
            do {
                let known = await music.withKnownLength(song)
                let found = try await ageRestrictedStream(known, quality)
                if searched { music.standIns.set(.artistUpload(known.duration), for: song.id) }
                playingElsewhere.insert(song.id)
                return found
            } catch SoundCloudError.noMatch {
            } catch {
                searched = false
            }
        }
        try Task.checkCancellation()
        if searched { music.standIns.set(.nothing, for: song.id) }
        throw refusal
    }

    /// The length to show before the audio is there: that of what will play, when it is known.
    private func expectedLength(of song: Song) -> TimeInterval {
        music.standIns.standIn(for: song.id)?.duration ?? song.duration ?? 0
    }

    /// What plays in the current song's place, for the words that say so.
    public var currentStandIn: StandIn? {
        guard let song = current else { return nil }
        return music.standIns.standIn(for: song.id)
    }

    /// What plays in a song's place, once that is settled: lyrics are timed to what is heard.
    public func standIn(for id: String) async -> StandIn? {
        if let known = music.standIns.standIn(for: id) { return known }
        // The last of several quick skips starts its lookup a moment after it is shown.
        for _ in 0..<20 where currentLookup == nil && phase == .loading && queue.current?.song.id == id {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard queue.current?.song.id == id, let currentLookup else { return music.standIns.standIn(for: id) }
        _ = try? await currentLookup.value
        return music.standIns.standIn(for: id)
    }

    /// Signed out, an album lists some tracks as their music video, under the album recording's
    /// length. A video that runs longer or shorter has its own opening, ending or cut.
    nonisolated static func isMusicVideoCut(_ stream: ResolvedStream, of song: Song) -> Bool {
        guard song.isVideo, song.album != nil, let listed = song.duration, let actual = stream.duration else { return false }
        return abs(listed - actual) > 2
    }

    private func makeItem(_ original: ResolvedStream, song: Song, preparing: Bool = false) -> AVPlayerItem {
        let stream = streamRewriter?(original) ?? original
        let asset: AVURLAsset
        // A Data Saver stream isn't kept: the song's file should be the best it can be.
        if let playlist = stream.indexedPlaylist {
            asset = IndexedAudio.asset(playlist: playlist, userAgent: stream.userAgent)
            AutoMixLog.note("queue indexed AAC preparing=\(preparing)")
        } else if !stream.requiresAccount, !stream.isHLS, !song.isSoundCloud, !playingElsewhere.contains(song.id), !stream.url.isFileURL, cachesWhileStreaming, !stream.isDataSaver, streamRewriter == nil, let audioStore,
           let loader = CachingLoader(stream: stream, song: song, store: audioStore, preparing: preparing, metered: meteredConnection()) {
            asset = loader.makeAsset()
        } else {
            asset = AVURLAsset(url: stream.url, options: [AVURLAssetHTTPUserAgentKey: stream.userAgent])
        }
        let item = AVPlayerItem(asset: asset)
        // AVFoundation reads YouTube's fragmented M4A as twice its real length
        // and plays silence for the second half instead of ending. [verified
        // October 2026: 403.1 s reported for a 201.6 s track] YouTube's own
        // duration is exact, so the item is told where it ends.
        // Indexed playback already has the exact EXTINF timeline. Overriding
        // its end can suppress didPlayToEndTime after a seek to the last segment.
        if stream.indexedPlaylist == nil, let duration = stream.duration, duration > 0 {
            item.forwardPlaybackEndTime = CMTime(seconds: duration, preferredTimescale: 1000)
        }
        item.preferredForwardBufferDuration = preparing ? 5 : 6
        // AutoMix plays songs a few percent faster or slower to meet a tempo; spectral keeps that clean.
        item.audioTimePitchAlgorithm = autoMix ? .spectral : .timeDomain
        return item
    }

    /// Bring loud masters down to YouTube's -14 LUFS target; quiet ones are left alone rather than boosted.
    private func applyLoudness(_ stream: ResolvedStream) {
        applyLoudness(stream.loudnessDb)
    }

    private func applyLoudness(_ loudnessDb: Double?) {
        currentLoudnessDb = loudnessDb
        if normalizesVolume, let db = loudnessDb, db > 0 {
            baseVolume = volume * Float(max(0.4, pow(10, -db / 20)))
        } else {
            baseVolume = volume
        }
        avPlayer.volume = baseVolume * fadeGain
    }

    // MARK: - Crossfade

    /// Watch for the moment the playing song is `crossfadeDuration` from its end. A boundary
    /// observer fires only when playback runs across that moment, so seeking past it doesn't.
    private func armCrossfade() {
        disarmCrossfade()
        guard usesStandby, phase == .ready, let item = avPlayer.currentItem,
              let id = occurrences[ObjectIdentifier(item)] else { return }
        let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime.seconds : duration
        if autoMix {
            if let entry = autoMixPlan, entry.key.from == id, standby?.id == entry.key.to, entry.key.outgoingRate == heardRate,
               item.currentTime().seconds < entry.plan.cue - Self.autoMixLead {
                let moment = max(0.1, entry.plan.cue - Self.autoMixLead)
                let at = NSValue(time: CMTime(seconds: moment, preferredTimescale: 600))
                crossfadeObserver = avPlayer.addBoundaryTimeObserver(forTimes: [at], queue: .main) { [weak self] in
                    MainActor.assumeIsolated { self?.startAutoMix(from: id) }
                }
                trace("AutoMix armed at \(moment)")
                return
            }
            // Until the plan is ready a plain crossfade stands in.
            planAutoMix()
        }
        // A short song keeps most of itself unfaded.
        guard end.isFinite, end > crossfadeDuration * 2 + 10 else { return }
        let at = NSValue(time: CMTime(seconds: end - crossfadeDuration, preferredTimescale: 600))
        crossfadeObserver = avPlayer.addBoundaryTimeObserver(forTimes: [at], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.crossfade(from: id) }
        }
    }

    private func disarmCrossfade() {
        if let crossfadeObserver { avPlayer.removeTimeObserver(crossfadeObserver) }
        crossfadeObserver = nil
    }

    /// The song `id` is about to end: fade it out over what's left while the next song fades
    /// in on the standby player. Only when that is the song the queue will play anyway, which
    /// under repeat one is the same song again, waiting from its start.
    private func crossfade(from id: UUID) {
        guard usesStandby, wantsToPlay, !stopsAtEndOfSong,
              let item = avPlayer.currentItem, occurrences[ObjectIdentifier(item)] == id, queue.current?.id == id,
              let standby, standby.id == nextPlayable(automatic: true)?.id else { return }
        if autoMix { AutoMixLog.note("no plan in time for \(queue.current?.song.title ?? "?"): plain \(crossfadeDuration.s1) s crossfade") }
        let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime.seconds : duration
        let left = end - item.currentTime().seconds
        let fade = min(crossfadeDuration, max(1, left))
        trace("crossfade over \(fade)s")
        switchToStandby(fading: fade)
    }

    /// Make the standby player the main one and play its song, fading the old song out and
    /// the new one in over `fade` seconds (none: straight on).
    private func switchToStandby(fading fade: TimeInterval, manual: Bool = false) {
        guard let next = standby else { return }
        standby = nil
        autoMixPlan = nil
        // `play` below starts it at its own tempo.
        heardRate = 1
        retireMain(fading: fade)
        promote(next.item)
        adopt(next.player)
        currentStream = next.stream
        // A standby set up for a scheduled start goes back to riding out network waits.
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        if !manual, fade > 0 { startFadeIn(over: fade) } else { cancelFadeIn() }
        beginPlayback()
        // The new player's item was current from the start, so no change is observed; say it.
        currentItemChanged(ObjectIdentifier(next.item))
    }

    /// Manual skips fade the outgoing audio briefly. Never leave the incoming
    /// player at zero gain waiting for a task on the main actor.
    private func loadAfterSkip() {
        if usesStandby, avPlayer.timeControlStatus == .playing {
            retireMain(fading: Self.skipFade)
            adopt(AVQueuePlayer())
        }
        loadCurrent(at: 0)
    }

    /// Let the main player go: fading its song out over `fade` seconds when it is playing,
    /// otherwise silenced at once. Its songs stop counting as the queue's.
    /// With `hold`, it plays on for that long after any fade before being let go: AutoMix's
    /// outgoing song, whose fade is in its mixer channel.
    private func retireMain(fading fade: TimeInterval, hold: TimeInterval? = nil) {
        let old = avPlayer
        detach(old)
        for item in old.items() {
            occurrences[ObjectIdentifier(item)] = nil
            preloaded[ObjectIdentifier(item)] = nil
        }
        lastAVItem = nil
        itemStatusObservation = nil
        stallWatchdog?.cancel()
        finishTail()
        guard fade > 0 || hold != nil, old.timeControlStatus == .playing else {
            old.pause()
            old.removeAllItems()
            return
        }
        let gain = old.volume
        old.actionAtItemEnd = .pause
        tail = old
        tailFade = Task { [weak self] in
            if fade > 0 {
                await Self.ramp(over: fade) { progress in
                    // Equal power: the two songs together stay as loud as one.
                    old.volume = gain * Float(cos(progress * .pi / 2))
                }
            }
            if let hold { try? await Task.sleep(for: .seconds(max(0, hold - fade))) }
            guard !Task.isCancelled else { return }
            if hold != nil { AutoMixLog.note("old song's player released") }
            self?.finishTail()
        }
    }

    /// `player` becomes the main player, with the observers and settings the main one has.
    private func adopt(_ player: AVQueuePlayer) {
        avPlayer = player
        player.isMuted = isMuted
        player.actionAtItemEnd = stopsAtEndOfSong ? .pause : .advance
        attach(player)
    }

    /// Silence and release the song fading out, if there is one.
    private func finishTail() {
        tailFade?.cancel()
        tailFade = nil
        tail?.pause()
        tail?.removeAllItems()
        tail = nil
    }

    private func startFadeIn(over fade: TimeInterval) {
        fadeIn?.cancel()
        fadeGain = 0
        avPlayer.volume = 0
        fadeIn = Task { [weak self] in
            await Self.ramp(over: fade) { progress in
                guard let self else { return }
                self.fadeGain = Float(sin(progress * .pi / 2))
                self.avPlayer.volume = self.baseVolume * self.fadeGain
            }
        }
    }

    /// Back to full volume at once.
    private func cancelFadeIn() {
        fadeIn?.cancel()
        fadeIn = nil
        fadeGain = 1
        avPlayer.volume = baseVolume
    }

    /// Calls `step` with progress from 0 to 1, about 30 times a second, for `duration` seconds.
    private static func ramp(over duration: TimeInterval, _ step: @MainActor (Double) -> Void) async {
        let start = Date()
        while !Task.isCancelled {
            let progress = min(1, Date().timeIntervalSince(start) / duration)
            step(progress)
            if progress >= 1 { return }
            try? await Task.sleep(for: .milliseconds(33))
        }
    }

    // MARK: - AutoMix

    /// The playing song's beats as AutoMix measures them, for something drawn in time with the
    /// music (the holidays' lights). Only when that costs no download: measurements already
    /// taken, or the song's audio held whole on the device, which is decoded once and kept.
    public func measuredBeats() async -> TrackAnalysis? {
        guard let song = current, let stream = currentStream, stream.videoId == song.id else { return nil }
        let analyzer = autoMixAnalyzer()
        if let known = await analyzer.known(song.id) { return known }
        let whole = stream.url.isFileURL || audioStore?.entry(song.id)?.isComplete == true
        guard whole else { return nil }
        return await analyzer.analysis(for: stream, title: song.title)
    }

    private func autoMixAnalyzer() -> AutoMixAnalyzer {
        if let analyzer { return analyzer }
        let made = AutoMixAnalyzer(store: audioStore, directory: storage)
        analyzer = made
        return made
    }

    /// Measure the current song and the one on standby, then plan the handover between them
    /// and arm it. Until it's ready the plain crossfade stays armed.
    private func planAutoMix() {
        guard autoMix, phase == .ready, let item = avPlayer.currentItem,
              let fromId = occurrences[ObjectIdentifier(item)], let from = queue.current, from.id == fromId,
              let next = standby, let to = nextPlayable(automatic: true), to.id == next.id,
              let fromStream = currentStream, fromStream.videoId == from.song.id else { return }
        let key = PlanKey(from: fromId, to: next.id, outgoingRate: heardRate)
        if autoMixPlan?.key == key || planning == key { return }
        planning = key
        let analyzer = autoMixAnalyzer()
        let neighbours = !queue.isShuffled && from.song.album != nil && from.song.album?.id == to.song.album?.id
            && from.song.id != to.song.id
        let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime.seconds : duration
        let toStream = next.stream
        Task {
            async let outgoing = analyzer.analysis(for: fromStream, title: from.song.title)
            async let incoming = analyzer.analysis(for: toStream, title: to.song.title)
            let (a, b) = await (outgoing, incoming)
            if planning == key { planning = nil }
            guard autoMix, queue.current?.id == fromId, standby?.id == next.id else { return }
            guard let a, let b else {
                AutoMixLog.note("plan \(from.song.title) → \(to.song.title): no measurements, plain crossfade")
                return
            }
            guard let plan = TransitionPlanner.plan(from: a, to: b, context: .init(outgoingEnd: end, albumNeighbours: neighbours,
                                                                                    outgoingRate: key.outgoingRate)) else {
                AutoMixLog.note("plan \(from.song.title) → \(to.song.title): too short to mix, plain crossfade")
                return
            }
            AutoMixLog.note("plan \(from.song.title) → \(to.song.title): \(plan.summary)")
            // The next song waits at its entry point, decoded and ready to start on the instant.
            let player = next.player
            if plan.inStart > 0.01 {
                await player.seek(to: CMTime(seconds: plan.inStart, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            guard autoMix, queue.current?.id == fromId, standby?.id == next.id else { return }
            if player.status == .readyToPlay, player.rate == 0 {
                player.preroll(atRate: Float(plan.rate * key.outgoingRate)) { ready in
                    if !ready { AutoMixLog.note("preroll of \(to.song.title) didn't finish") }
                }
            }
            autoMixPlan = (key, plan)
            if position() > plan.cue - Self.autoMixLead {
                AutoMixLog.note("plan came after its cue (at \(position().s1) s); plain crossfade this time")
            }
            armCrossfade()
        }
    }

    /// The plan's moment is a breath away: hand the moves to both mixer channels, schedule the
    /// next song to start exactly when the playing one reaches the cue, and make it the main player.
    private func startAutoMix(from id: UUID) {
        guard autoMix, wantsToPlay, !stopsAtEndOfSong, let item = avPlayer.currentItem,
              occurrences[ObjectIdentifier(item)] == id, queue.current?.id == id,
              let next = standby, let to = nextPlayable(automatic: true), next.id == to.id,
              let entry = autoMixPlan, entry.key == PlanKey(from: id, to: next.id, outgoingRate: heardRate) else {
            AutoMixLog.note("cue reached but the queue moved on; no transition")
            return
        }
        let plan = entry.plan
        // The plan is in the songs' own seconds; the outgoing one may be playing stretched.
        let outgoingRate = heardRate
        let playerRate = plan.rate * outgoingRate
        let overlap = plan.overlap / outgoingRate
        let fromTitle = queue.current?.song.title ?? "?"
        let fromArtwork = queue.current?.song.artwork
        let fromDuration = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime.seconds : duration
        let outgoing = avPlayer
        let outgoingDSP = TransitionDSP.of(item)
        let incomingDSP = TransitionDSP.of(next.item)

        // When the playing song reaches the cue, on the host clock both players run on.
        let host = CMClockGetHostTimeClock()
        let cueTime = CMTime(seconds: plan.cue, preferredTimescale: 48_000)
        var hostCue = CMTime.invalid
        if let timebase = item.timebase {
            hostCue = CMSyncConvertTime(cueTime, from: timebase, to: host)
        }
        let wait = hostCue.isValid ? (hostCue - CMClockGetTime(host)).seconds : Self.autoMixLead
        let scheduled = hostCue.isValid && wait > 0.01 && wait < 2 && next.item.status == .readyToPlay
            && !next.player.isExternalPlaybackActive && outgoing.rate > 0

        outgoingDSP?.set(plan.outgoing)
        incomingDSP?.set(plan.incoming)
        autoMixPlan = nil
        standby = nil
        // Without a channel the old song falls back to a volume fade.
        retireMain(fading: outgoingDSP == nil ? max(1, overlap) : 0, hold: max(0, wait) + overlap + 0.4)
        promote(next.item)
        adopt(next.player)
        currentStream = next.stream
        applyLoudness(next.stream.loudnessDb)
        if incomingDSP == nil, plan.style != .gapless { startFadeIn(over: max(0.5, min(overlap, 3))) } else { cancelFadeIn() }
        scheduledStart = Date().addingTimeInterval(max(0, wait))
        // Set before the queue moves on, so the next transition is planned from this rate.
        heardRate = playerRate
        if scheduled {
            avPlayer.automaticallyWaitsToMinimizeStalling = false
            avPlayer.setRate(Float(playerRate), time: .invalid, atHostTime: hostCue)
        } else {
            let player = avPlayer
            let rate = Float(playerRate)
            Task {
                try? await Task.sleep(for: .seconds(max(0, wait)))
                guard self.avPlayer === player, self.wantsToPlay else { return }
                player.rate = rate
            }
        }
        currentItemChanged(ObjectIdentifier(next.item))
        // It starts at its entry point, not at zero.
        timeAnchor = TimeAnchor(position: plan.inStart, date: Date().addingTimeInterval(max(0, wait)), rate: playerRate)
        updateNowPlaying()
        if plan.style != .gapless {
            let started = Date().addingTimeInterval(max(0, wait))
            mixing = Mixing(style: plan.style, from: fromTitle, to: to.song.title, fromArtwork: fromArtwork, started: started,
                            overlap: overlap, fromPosition: plan.cue, fromDuration: fromDuration,
                            beat: plan.firstBeat.map { started.addingTimeInterval(($0 - plan.cue) / outgoingRate) },
                            beatPeriod: plan.beatPeriod.map { $0 / outgoingRate })
        }
        AutoMixLog.note("start \(fromTitle) → \(to.song.title): \(plan.style.rawValue) at rate \(String(format: "%.4f", playerRate)), "
            + (scheduled ? "scheduled on the clock in \(wait.s2) s" : "NOT scheduled (timebase \(item.timebase != nil), ready \(next.item.status == .readyToPlay), airplay \(next.player.isExternalPlaybackActive)); started by timer")
            + ", channels out \(outgoingDSP != nil) in \(incomingDSP != nil)")
        let incoming = avPlayer
        let incomingItem = next.item
        transitionTask = Task { [weak self] in
            await self?.follow(plan, overlap: overlap, outgoing: outgoing, outgoingItem: item, incoming: incoming, incomingItem: incomingItem,
                               wait: max(0, wait), outgoingDSP: outgoingDSP, incomingDSP: incomingDSP)
        }
    }

    /// Watch a transition through: how close the two songs' clocks landed to the plan, both
    /// channels' levels as it goes, then the channel opened. `overlap` is in real seconds.
    private func follow(_ plan: TransitionPlan, overlap: TimeInterval, outgoing: AVQueuePlayer, outgoingItem: AVPlayerItem, incoming: AVQueuePlayer,
                        incomingItem: AVPlayerItem, wait: TimeInterval, outgoingDSP: TransitionDSP?, incomingDSP: TransitionDSP?) async {
        func db(_ level: Float) -> String { level > 0.00001 ? (20 * log10(Double(level))).s1 : "-inf" }
        try? await Task.sleep(for: .seconds(wait + min(0.6, max(0.1, overlap / 2))))
        guard !Task.isCancelled else { return }
        scheduledStart = nil
        let outNow = outgoingItem.currentTime().seconds
        let inNow = incomingItem.currentTime().seconds
        // With no overlap the old song has already stopped at its end; there is nothing to compare.
        if plan.overlap > 0, tail === outgoing, outNow.isFinite, inNow.isFinite {
            let expected = plan.incomingTime(outNow)
            let error = (inNow - expected) * 1000
            AutoMixLog.note("alignment: outgoing at \(outNow.s2), incoming at \(inNow.s2), expected \(expected.s2): "
                + "\(String(format: "%+.0f", error)) ms\(abs(error) > 30 ? "  <-- OFF" : "")")
        }
        sampleTime()
        updateNowPlaying()
        // Levels through the blend, every half second.
        let finish = Date().addingTimeInterval(max(0, overlap - min(0.6, max(0.1, overlap / 2))))
        while Date() < finish, !Task.isCancelled {
            var parts: [String] = []
            if let m = outgoingDSP?.meter, tail === outgoing {
                parts.append("out t=\(m.time.s2) peak \(db(m.peak)) dB gain \(String(format: "%.2f", m.gain)) hp \(Int(m.highPass)) lp \(Int(m.lowPass))")
            }
            if let m = incomingDSP?.meter {
                parts.append("in t=\(m.time.s2) peak \(db(m.peak)) dB gain \(String(format: "%.2f", m.gain)) hp \(Int(m.highPass)) rate \(String(format: "%.3f", incoming.rate))")
            }
            if !parts.isEmpty { AutoMixLog.note("  " + parts.joined(separator: " | ")) }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard !Task.isCancelled else { return }
        if mixing != nil { mixing = nil }
        // Open the channel so seeking back over the entry doesn't play the moves again.
        if avPlayer === incoming { incomingDSP?.clear() }
        // The new song keeps its matched rate, and its scheduled-start buffering, until it next
        // stops. On iOS 27 a playing AVPlayer's rate or stalling mode changed under it makes
        // mediaplaybackd begin an interruption and rebuild the route each time, with no end: it
        // went on "playing" in silence until paused (Espresso looping into itself, eased from
        // 0.9995 to 1, October 2026). `resume` and `loadCurrent` restore both from a standstill.
        AutoMixLog.note("done \(plan.style.rawValue); rate stays \(String(format: "%.4f", incoming.rate)) until the song stops")
    }

    /// Stop following a transition and leave the new song playing plainly: its channel opened
    /// smoothly. Its rate is left alone while it plays (see `follow`).
    private func endTransition() {
        transitionTask?.cancel()
        transitionTask = nil
        scheduledStart = nil
        guard mixing != nil else { return }
        mixing = nil
        if let item = avPlayer.currentItem, let dsp = TransitionDSP.of(item) {
            dsp.release(at: item.currentTime().seconds)
        }
        AutoMixLog.note("transition cut short")
    }

    /// Back to riding out network waits, from a standstill only (see `follow`): a standby set up
    /// for a scheduled start doesn't wait, and a playing player mustn't be switched.
    private func restoreStallWaiting() {
        guard avPlayer.timeControlStatus == .paused, !avPlayer.automaticallyWaitsToMinimizeStalling else { return }
        avPlayer.automaticallyWaitsToMinimizeStalling = true
    }

    /// For trying transitions out: jump to a few seconds before the planned one (or the end).
    public func jumpToTransition(lead: TimeInterval = 10) {
        guard phase == .ready, let id = queue.current?.id else { return }
        let target: TimeInterval
        if let entry = autoMixPlan, entry.key.from == id {
            target = entry.plan.cue - lead
            AutoMixLog.note("jump to \(target.s1) s, \(lead.s1) s before the \(entry.plan.style.rawValue) cue")
        } else {
            target = duration - crossfadeDuration - lead
            AutoMixLog.note("jump to \(target.s1) s; no AutoMix plan yet (planning \(planning != nil), standby \(standby != nil))")
        }
        seek(to: max(0, target))
    }

    /// Move to `item` after a skip: instantly when it is the preloaded one, otherwise by loading it.
    private func move(to item: QueueItem?, afterBurst: Bool = false) {
        guard let item else { return }
        let tap = afterBurst ? lastNext : nil
        cancelPendingNext()
        wantsToPlay = true
        if case .failed = phase { retried.remove(item.id) }
        let queued = avPlayer.items()
        motionCheck?.cancel()
        startup = (.now, "prepared", .zero)
        let slot = preparations[item.id]
        let reusable = slot?.reusable(at: Date(), quality: streamQuality) == true
        if phase == .ready || afterBurst, reusable, let prepared = slot?.item, let player = slot?.player,
           let stream = slot?.stream {
            if standby?.item !== prepared {
                discardStandby()
                occurrences[ObjectIdentifier(prepared)] = item.id
                preloaded[ObjectIdentifier(prepared)] = stream
                standby = (player, prepared, item.id, stream)
            }
            if afterBurst { phase = .ready }
            switchToStandby(fading: avPlayer.timeControlStatus == .playing ? Self.skipFade : 0, manual: true)
        } else if phase == .ready, reusable, queued.count == 2, occurrences[ObjectIdentifier(queued[1])] == item.id {
            occurrences[ObjectIdentifier(queued[0])] = nil
            promote(queued[1])
            avPlayer.advanceToNextItem()
            beginPlayback()
            // currentItem's observer takes it from here.
        } else {
            loadAfterSkip()
        }
        // Include the quiet period in the tap-to-audio measurement.
        if let tap { startup?.at = tap }
    }

    /// The queue ran out: append the radio of the last song and carry on.
    private func extendWithRadio(thenAdvance: Bool) {
        guard autoplay, !extendingWithRadio, let last = queue.items.last else {
            if thenAdvance, queue.repeatMode == .off { seek(to: 0); pause(from: "the queue ending") }
            return
        }
        extendingWithRadio = true
        let anchor = queue.current?.id
        Task {
            defer { extendingWithRadio = false }
            guard let radio = try? await music.radio(for: last.song.id) else {
                if thenAdvance { pause(from: "the queue ending with no radio") }
                return
            }
            guard queue.current?.id == anchor else { return }
            let known = Set(queue.items.suffix(100).map(\.song.id))
            let fresh = radio.songs.filter { !known.contains($0.id) && isUnwanted?($0) != true }
            guard !fresh.isEmpty else { return }
            queue.append(fresh)
            persistQueue()
            if thenAdvance {
                move(to: advancePlayable(automatic: false))
            } else {
                prepareNext()
            }
        }
    }

    // MARK: - Observing AVFoundation

    /// Watch `player` as the main player. Events from a player that is no longer main are
    /// dropped, so a late callback from one fading out never moves the queue.
    private func attach(_ player: AVQueuePlayer) {
        observations.append(player.observe(\.currentItem, options: [.new]) { @Sendable [weak self] player, _ in
            let item = player.currentItem.map(ObjectIdentifier.init)
            let source = ObjectIdentifier(player)
            Task { @MainActor in
                guard let self, ObjectIdentifier(self.avPlayer) == source else { return }
                self.currentItemChanged(item)
            }
        })
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] player, _ in
            let status = player.timeControlStatus
            let source = ObjectIdentifier(player)
            Task { @MainActor in
                guard let self, ObjectIdentifier(self.avPlayer) == source else { return }
                guard self.avPlayer.timeControlStatus == status else { return }
                self.timeControlChanged(status)
            }
        })
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.periodicTick() }
        }
    }

    private func detach(_ player: AVQueuePlayer) {
        disarmCrossfade()
        observations.forEach { $0.invalidate() }
        observations = []
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
    }

    private func observePlayer() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let failed = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            let err = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            trace("FAILED item error=\(err?.domain ?? "-") \(err?.code ?? 0) \(err?.localizedDescription ?? "") underlying=\((err?.userInfo[NSUnderlyingErrorKey] as? NSError)?.description ?? "-")")
            if let log = (note.object as? AVPlayerItem)?.errorLog()?.events.last { trace("errorLog \(log.errorStatusCode) \(log.errorDomain) \(log.errorComment ?? "")") }
            MainActor.assumeIsolated { self?.itemFailed(failed) }
        }
        center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let ended = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.itemEnded(ended) }
        }
        center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main) { note in
            let at = (note.object as? AVPlayerItem)?.currentTime().seconds ?? .nan
            AutoMixLog.note("an item ran out of audio at \(at.s1) s")
        }
        observeAudioSession()
    }

    /// AVQueuePlayer moved on by itself: the preloaded song is now playing.
    private func currentItemChanged(_ item: ObjectIdentifier?) {
        if item == nil, avPlayer.currentItem == nil, let previous = lastAVItem,
           let id = occurrences[ObjectIdentifier(previous)], id == queue.current?.id,
           previous.status == .failed {
            recover(id, at: timeAnchor.position)
            return
        }
        guard let item, avPlayer.currentItem.map(ObjectIdentifier.init) == item,
              let id = occurrences[item] else { return }
        // Its first time reading can still be the previous item's, so a preloaded song starts its clock at zero.
        let preloadedStream = preloaded.removeValue(forKey: item)
        let startsFresh = preloadedStream != nil
        if startsFresh {
            preparations[id] = nil
            if let playing = avPlayer.currentItem { promote(playing) }
        }
        // A preloaded copy of the song already current is repeat one coming round again:
        // a new play for history, stats and Last.fm, though the queue stays where it is.
        let loops = startsFresh && startedReported == id && queue.current?.id == id
        if loops {
            startedReported = nil
            if let closing = ledger.restart(at: ProcessInfo.processInfo.systemUptime) { report([closing]) }
            ledgerItemStarted = Date()
            // The same song again: iOS's Lock Screen keeps its own clock per song and, given the
            // same song with a new elapsed time, can stay at its end (-0:00). A fresh entry
            // makes it start over, as for a new song; `updateNowPlaying` below fills it.
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            nowPlayingArtworkFor = nil
            nowPlayingAnimatedFor = nil
            AutoMixLog.note("repeat one came round: Now Playing restarted")
        }
        trace("currentItemChanged fresh=\(startsFresh) loops=\(loops) queueMatches=\(queue.current?.id == id) t=\(avPlayer.currentTime().seconds)")
        let previous = lastAVItem
        lastAVItem = avPlayer.currentItem
        watchStatus(of: avPlayer.currentItem, id: id)
        // AVQueuePlayer drops a song that fails and moves on to the preloaded one.
        // That is not the song finishing, so the queue must not follow it.
        if let previous, ObjectIdentifier(previous) != item,
           let droppedId = occurrences[ObjectIdentifier(previous)], droppedId == queue.current?.id,
           stoppedEarly(previous) {
            let at = previous.currentTime().seconds
            trace("dropped early at \(at)")
            recover(droppedId, at: at.isFinite ? at : position())
            return
        }
        let moved = queue.current?.id != id
        if moved {
            if nextPlayable(automatic: true)?.id == id {
                advancePlayable(automatic: true)
            } else if !queue.jump(to: id) {
                return
            }
            retried.remove(id)
            queue.trimHistory(keeping: Self.historyLimit)
            persistQueue()
        }
        // A skip moves the queue before the preloaded song takes over, so this runs whether or not
        // the queue moved above: the length and loudness are the new song's, never the last one's.
        if moved || startsFresh, let song = queue.current?.song {
            if let stream = preloadedStream {
                currentStream = stream
                duration = stream.duration ?? song.duration ?? 0
                applyLoudness(stream)
            } else {
                duration = expectedLength(of: song)
                Task {
                    if let stream = try? await audio(for: song, quality: streamQuality), queue.current?.id == id {
                        if let total = stream.duration { duration = total }
                        applyLoudness(stream)
                        updateNowPlaying()
                    }
                }
            }
        }
        if startsFresh {
            timeAnchor = TimeAnchor(position: 0, date: Date(), rate: startup == nil ? Double(avPlayer.rate) : 0)
            monitorStart()
        } else {
            // Our own load of the current song; it may be seeking to a resume position.
            sampleTime()
        }
        if !unavailableUpcoming.isEmpty { unavailableUpcoming.formIntersection(queue.upcoming.map(\.id)) }
        updateNowPlaying()
        prepareNext()
        armCrossfade()
        // Running straight on from the last song, the player never stops being "playing",
        // so the new song's start is reported here rather than on a status change.
        if avPlayer.timeControlStatus == .playing { reportStart() }
    }

    /// Every five seconds while playing, and when playback starts or stops.
    private func periodicTick() {
        sampleTime()
        let now = Date()
        let playing = avPlayer.timeControlStatus == .playing && startup == nil && (handedOccurrence == nil || handedOccurrence != queue.current?.id)
        if playing, !preparations.isEmpty { prepareNext() }
        if playing, let last = lastListenedTick, let song = current {
            // A gap longer than the tick means the app was suspended; that time was not heard.
            let heard = min(now.timeIntervalSince(last), 6)
            onListened?(song, heard)
            if let item = queue.current { onItemHeard?(item, heard) }
        }
        lastListenedTick = playing ? now : nil
        sampleLedger()
        // iOS can end the app in the background without warning; keep the saved position recent.
        if playing, now.timeIntervalSince(lastPersisted) > 20 { persistQueue() }
    }

    /// Tell the ledger what is on and whether it sounds. Runs on every tick (five seconds while
    /// playing, and whenever playback starts or stops) and when a song starts.
    private func sampleLedger() {
        let current = queue.current
        let playing = avPlayer.timeControlStatus == .playing && (handedOccurrence == nil || handedOccurrence != current?.id)
        report(ledger.sample(occurrence: current?.id, playing: playing, at: ProcessInfo.processInfo.systemUptime))
        if current?.id != ledgerItem?.id {
            ledgerItemStarted = playing ? Date() : nil
            ledgerItemRecorded = nil
        } else if ledgerItemStarted == nil, playing {
            ledgerItemStarted = Date()
        }
        ledgerItem = current
    }

    private func report(_ actions: [ListeningLedger.Action]) {
        for action in actions {
            switch action {
            case let .record(play, occurrence, heard):
                // Recorded as it moves on, the play is the occurrence the ledger was counting.
                guard let item = [ledgerItem, queue.current].lazy.compactMap({ $0 }).first(where: { $0.id == occurrence }) else { continue }
                if let carriedPlay, carriedPlay.occurrence == occurrence {
                    self.carriedPlay = nil
                    if item.id == ledgerItem?.id { ledgerItemRecorded = carriedPlay.started }
                    onPlayCarried?(play, item.song, carriedPlay.started, heard)
                    continue
                }
                let started = (item.id == ledgerItem?.id ? ledgerItemStarted : nil) ?? Date().addingTimeInterval(-heard)
                // As the library keeps it, to the whole second: what a later Play Here hands on.
                if item.id == ledgerItem?.id { ledgerItemRecorded = Date(timeIntervalSince1970: started.timeIntervalSince1970.rounded(.down)) }
                onPlayCounted?(play, item.song, started, heard)
            case let .amend(play, heard):
                onPlayHeard?(play, heard)
            }
        }
    }

    /// The play of the current song, handed to another device with Play Here (Koda Cloud's
    /// `handoff_play`): its occurrence, when it started (as the history recorded it, or
    /// will), and how long it has been heard. From now on it isn't counted here, as the other
    /// device counts on from there; `keepPlay` takes it back if the handover doesn't happen.
    public func handOverPlay() -> (occurrence: UUID, started: Date, heard: TimeInterval)? {
        guard let item = queue.current else { return nil }
        sampleLedger()
        guard let current = ledger.current, current.occurrence == item.id else { return nil }
        handedOccurrence = item.id
        let started = ledgerItemRecorded
            ?? (item.id == ledgerItem?.id ? ledgerItemStarted : nil)
            ?? Date().addingTimeInterval(-current.heard)
        // Whole seconds: the moment this device's history records the play at, if it does.
        return (item.id, Date(timeIntervalSince1970: started.timeIntervalSince1970.rounded(.down)), current.heard)
    }

    /// The handover didn't happen: the play is this device's to count again.
    public func keepPlay() {
        guard handedOccurrence != nil else { return }
        handedOccurrence = nil
        lastListenedTick = avPlayer.timeControlStatus == .playing ? Date() : nil
        sampleLedger()
    }

    /// The current song's play was handed over from another device (`take` came first): it
    /// started there at `started` and was heard there for `heard`. Counted on from there,
    /// recorded under the moment it started (`onPlayCarried`).
    public func carryOn(started: Date, heard: TimeInterval) {
        guard let item = queue.current else { return }
        carriedPlay = (item.id, started)
        ledger.carryOn(item.id, heard: heard)
    }

    /// Write down how far the playing song has got: for when the app leaves the screen and may
    /// be ended without another tick.
    public func checkpointListening() {
        if let action = ledger.checkpoint(at: ProcessInfo.processInfo.systemUptime) { report([action]) }
    }

    /// A song ended with nothing preloaded behind it, so AVQueuePlayer stopped.
    /// When something was preloaded, AVQueuePlayer moves on by itself and
    /// `currentItemChanged` advances the queue; doing it here too would skip a song.
    private func itemEnded(_ item: ObjectIdentifier?) {
        trace("itemEnded known=\(item.flatMap { occurrences[$0] } != nil) items=\(avPlayer.items().count)")
        guard let item, let id = occurrences[item], id == queue.current?.id else { return }
        if let previous = lastAVItem, ObjectIdentifier(previous) == item, stoppedEarly(previous) {
            AutoMixLog.note("queue ended prematurely at position \(queue.currentIndex ?? -1)")
            recover(id, at: position())
            return
        }
        if stopsAtEndOfSong {
            // actionAtItemEnd was .pause, so AVQueuePlayer stayed on this song; move the queue on, paused.
            stopsAtEndOfSong = false
            wantsToPlay = false
            occurrences[item] = nil
            if advancePlayable(automatic: true) != nil {
                loadCurrent(at: 0)
            } else {
                seek(to: 0)
                pause(from: "the sleep timer's end of song")
            }
            return
        }
        if avPlayer.items().contains(where: { ObjectIdentifier($0) != item && occurrences[ObjectIdentifier($0)] != nil }) { return }
        // Ended without a crossfade (seeked past it, or a short song): the standby song goes straight on.
        if let standby, standby.id == nextPlayable(automatic: true)?.id {
            occurrences[item] = nil
            switchToStandby(fading: 0)
            return
        }
        occurrences[item] = nil
        if advancePlayable(automatic: true) != nil {
            loadCurrent(at: 0)
        } else {
            extendWithRadio(thenAdvance: true)
        }
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        trace("timeControl \(status.rawValue) t=\(avPlayer.currentTime().seconds)")
        // An AutoMix start scheduled on the clock waits by design, a moment; that isn't buffering.
        let awaitingStart = scheduledStart.map { Date() < $0.addingTimeInterval(0.25) } ?? false
        // Stopped or stuck while the listener wants sound is what a silence is; the log says
        // why, and for how long, since nothing on screen does.
        if wantsToPlay, status != .playing, !awaitingStart, phase == .ready {
            silentSince = silentSince ?? Date()
            AutoMixLog.note("player \(status == .paused ? "stopped" : "waiting") while playing, at \(avPlayer.currentTime().seconds.s1) s: "
                + "rate \(avPlayer.rate), waiting reason \(avPlayer.reasonForWaitingToPlay?.rawValue ?? "none"), "
                + "item status \(avPlayer.currentItem?.status.rawValue ?? -1), likely to keep up \(avPlayer.currentItem?.isPlaybackLikelyToKeepUp ?? false)")
        } else if status == .playing, let since = silentSince {
            silentSince = nil
            AutoMixLog.note("playing again after \(Date().timeIntervalSince(since).s1) s")
        }
        isBuffering = wantsToPlay && !awaitingStart && (startup != nil || status == .waitingToPlayAtSpecifiedRate || phase == .loading)
        if !awaitingStart { armStallWatchdog(status) }
        if status == .playing { reportStart() }
        sampleTime()
        updateNowPlaying()
    }

    /// A warm item already has media available. Avoid another buffering estimate
    /// before starting it. Cold assets use the normal AVFoundation startup path.
    private func beginPlayback() {
        if let item = avPlayer.currentItem, item.status == .readyToPlay, !item.isPlaybackBufferEmpty {
            avPlayer.playImmediately(atRate: 1)
        } else {
            avPlayer.play()
        }
    }

    /// A requested rate of 1 and even .playing can precede actual media time.
    /// Keep the UI and system clocks at the requested position until it moves.
    private func monitorStart() {
        motionCheck?.cancel()
        guard startup != nil, wantsToPlay, let item = avPlayer.currentItem,
              let id = queue.current?.id, occurrences[ObjectIdentifier(item)] == id else { return }
        isBuffering = true
        let began = ContinuousClock.now
        motionCheck = Task { [weak self, weak item] in
            var nudged = false
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let self, let item, self.avPlayer.currentItem === item,
                      self.queue.current?.id == id, self.wantsToPlay, self.phase == .ready,
                      self.startup != nil, !self.isSeeking else { return }
                self.reportStart()
                guard self.startup != nil else { return }
                let elapsed = began.duration(to: .now)
                if elapsed > .seconds(3), !self.retried.contains(id), self.currentStream?.indexedPlaylist != nil {
                    AutoMixLog.note("queue no media progress for three seconds")
                    self.recover(id, at: self.timeAnchor.position, stalled: true)
                    return
                }
                if !nudged, elapsed > .seconds(1), item.status == .readyToPlay {
                    nudged = true
                    self.avPlayer.playImmediately(atRate: 1)
                }
                if elapsed > self.stallTimeout {
                    self.recover(id, at: self.timeAnchor.position, stalled: true)
                    return
                }
            }
        }
    }

    /// Tell history and Last.fm the current song started, once per occurrence.
    private func reportStart() {
        guard let item = queue.current,
              let playing = avPlayer.currentItem, occurrences[ObjectIdentifier(playing)] == item.id,
              avPlayer.timeControlStatus == .playing else { return }
        if let start = startup {
            let actual = playing.currentTime().seconds
            guard !isSeeking, actual.isFinite, actual > timeAnchor.position + 0.015 else { return }
            AutoMixLog.note("queue \(start.mode) lookup \(start.resolved ?? .zero), media moving \(start.at.duration(to: .now)) at position \(queue.currentIndex ?? -1)")
            startup = nil
            isBuffering = false
            sampleTime()
            if !meteredConnection() { playing.preferredForwardBufferDuration = 30 }
            updateNowPlaying()
            if startedReported == item.id { prepareNext() }
        }
        guard startedReported != item.id else { return }
        startedReported = item.id
        prepareNext()
        sampleLedger()
        onSongStarted?(item.song)
        onItemStarted?(item)
    }

    /// A failure of the song AVFoundation is still on. When it has already moved
    /// past it to the preloaded song, `currentItemChanged` sees that instead.
    private func itemFailed(_ item: ObjectIdentifier?) {
        trace("itemFailed known=\(item.flatMap { occurrences[$0] } != nil) isCurrent=\(item.flatMap { occurrences[$0] } == queue.current?.id)")
        guard let item, let id = occurrences[item], id == queue.current?.id,
              avPlayer.currentItem.map(ObjectIdentifier.init) == item else { return }
        recover(id, at: position())
    }

    /// A broken URL does not always post a failure; the item's status turns failed and the player waits forever.
    private func watchStatus(of item: AVPlayerItem?, id: UUID) {
        itemStatusObservation = item?.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] item, _ in
            guard item.status == .failed else { return }
            let key = ObjectIdentifier(item)
            Task { @MainActor in
                guard let self, self.queue.current?.id == id, self.occurrences[key] == id,
                      self.avPlayer.currentItem == nil || self.avPlayer.currentItem.map(ObjectIdentifier.init) == key else { return }
                trace("current item status failed")
                self.recover(id, at: self.position())
            }
        }
    }

    /// Waiting on the network for too long while the listener wants sound: reload the song where it was.
    private func armStallWatchdog(_ status: AVPlayer.TimeControlStatus) {
        stallWatchdog?.cancel()
        guard status == .waitingToPlayAtSpecifiedRate, wantsToPlay, phase == .ready, let id = queue.current?.id else { return }
        // A song that never got going is broken sooner than one that stalled mid-way on a slow network.
        let timeout = avPlayer.currentItem?.status == .readyToPlay ? stallTimeout : stallTimeout * 0.5
        stallWatchdog = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self, self.wantsToPlay, self.queue.current?.id == id,
                  self.avPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
            trace("stalled, reloading")
            self.recover(id, at: self.position(), stalled: true)
        }
    }

    /// Whether `item` stopped short of its end rather than finishing.
    private func stoppedEarly(_ item: AVPlayerItem) -> Bool {
        if item.status == .failed { return true }
        let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime.seconds : item.duration.seconds
        let reached = item.currentTime().seconds
        guard end.isFinite, reached.isFinite, end > 0 else { return false }
        return reached < end - 2
    }

    /// Multiple notifications can describe the same failed item. Retire its
    /// observers once, and never turn a transient failure into a Next command.
    private func recover(_ id: UUID, at seconds: TimeInterval, stalled: Bool = false) {
        guard phase == .ready, let current = queue.current, current.id == id else { return }
        phase = .loading
        stallWatchdog?.cancel()
        itemStatusObservation = nil
        disarmCrossfade()
        avPlayer.pause()
        if let lastAVItem { occurrences[ObjectIdentifier(lastAVItem)] = nil }
        guard retried.insert(id).inserted else {
            AutoMixLog.note("queue retry exhausted at position \(queue.currentIndex ?? -1)")
            phase = .failed("This song stopped loading. Tap Play to retry.")
            timeAnchor = TimeAnchor(position: seconds, date: Date(), rate: 0)
            wantsToPlay = false
            isBuffering = false
            updateNowPlaying()
            return
        }
        AutoMixLog.note("queue retry at position \(queue.currentIndex ?? -1) after \(seconds.s1) seconds of audio")
        generation += 1
        let token = generation
        // A whole file that fails to play is damaged; it is fetched again rather than retried.
        if !stalled, audioStore?.entry(current.song.id)?.isComplete == true { audioStore?.discard(current.song.id) }
        Task {
            // Nothing YouTube served failed, so its identity isn't at fault.
            if !stalled, !current.song.isSoundCloud {
                if let standIn = music.standIns.standIn(for: current.song.id) { await music.streamFailed(standIn.videoId) }
                else if !playingElsewhere.contains(current.song.id) { await music.streamFailed(current.song.id) }
            }
            guard token == generation, queue.current?.id == id else { return }
            loadCurrent(at: seconds)
        }
    }

    private func sampleTime() {
        guard !isSeeking, startup == nil else { return }
        let seconds = avPlayer.currentTime().seconds
        trace("sample t=\(seconds) phase=\(phase) status=\(avPlayer.timeControlStatus.rawValue)")
        guard seconds.isFinite, phase == .ready else {
            if timeAnchor.rate != 0 {
                timeAnchor = TimeAnchor(position: position(), date: Date(), rate: 0)
                updateNowPlaying()
            }
            return
        }
        let rate = avPlayer.timeControlStatus == .playing ? Double(avPlayer.rate) : 0
        let fresh = TimeAnchor(position: seconds, date: Date(), rate: rate)
        let drifted = fresh.rate != timeAnchor.rate || abs(position(at: fresh.date) - fresh.position) > 1
        timeAnchor = fresh
        // The Lock Screen runs its own clock from the last published sample. A periodic sample
        // that corrects the rate or the position has to reach it too, or it stays frozen (a
        // rate 0 caught as repeat one came round) while the app's own bar has moved on.
        if drifted { updateNowPlaying() }
    }

    // MARK: - Audio session

    private static let audioSessionQueue = DispatchQueue(label: "koda.audio-session", qos: .userInitiated)

    /// Off the main thread with the app open: iOS answers when its audio is up, and until then the
    /// whole app stood still, the new song's title beside the last one's cover (#77).
    /// In the background it is waited for, since iOS may put the app to sleep otherwise.
    private func activateAudioSession() {
        #if os(iOS)
        let activate: @Sendable () -> Void = {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            try? session.setActive(true)
        }
        guard UIApplication.shared.applicationState == .active else {
            audioSessionReady = nil
            Self.audioSessionQueue.sync(execute: activate)
            return
        }
        audioSessionReady = Task { await withCheckedContinuation { done in
            Self.audioSessionQueue.async { activate(); done.resume() }
        } }
        #endif
    }

    private func observeAudioSession() {
        #if os(iOS)
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo ?? [:]
            let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (info[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            let reason = (info[AVAudioSessionInterruptionReasonKey] as? UInt).map(String.init) ?? "none"
            MainActor.assumeIsolated {
                guard let self else { return }
                AutoMixLog.note("audio interruption \(type == .began ? "began" : type == .ended ? "ended" : "?"), reason \(reason), "
                    + "should resume \(options.contains(.shouldResume)), wanted to play \(self.wantsToPlay)")
                switch type {
                case .began:
                    // A call or another app took the audio; remember the intent so it can come back.
                    self.resumeAfterInterruption = self.wantsToPlay
                    if self.isSkippingRapidly { self.pause(from: "interruption during Next") }
                    self.finishTail()
                    self.avPlayer.pause()
                    self.sampleTime()
                case .ended:
                    if self.resumeAfterInterruption, options.contains(.shouldResume) { self.resume() } else if self.resumeAfterInterruption { self.pause(from: "an interruption ending without resume") }
                    self.resumeAfterInterruption = false
                default: break
                }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map { "\($0.portType.rawValue) \($0.portName)" }
            AutoMixLog.note("audio route changed, reason \(reason.map { String($0.rawValue) } ?? "?"), now \(outputs.joined(separator: ", "))")
            MainActor.assumeIsolated {
                // Headphones out: stop rather than play out loud.
                if reason == .oldDeviceUnavailable { self?.pause(from: "headphones disconnecting") }
            }
        }
        #endif
    }

    private var resumeAfterInterruption = false
    /// When the player last stopped making sound while the listener wanted it, for the log.
    private var silentSince: Date?

    // MARK: - Now Playing and remote commands

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { @Sendable [weak self] _ in
            AutoMixLog.note("play asked by the system (Lock Screen, Control Center, headphones)")
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { @Sendable [weak self] _ in
            AutoMixLog.note("pause asked by the system (Lock Screen, Control Center, headphones)")
            Task { @MainActor in self?.pause(from: "the system's pause command") }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in self?.togglePlayPause(from: "the system (Lock Screen, Control Center, headphones)") }
            return .success
        }
        center.nextTrackCommand.addTarget { @Sendable [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        center.previousTrackCommand.addTarget { @Sendable [weak self] _ in Task { @MainActor in self?.previous() }; return .success }
        center.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = event.positionTime
            Task { @MainActor in self?.seek(to: time) }
            return .success
        }
        center.changeShuffleModeCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let on = event.shuffleType != .off
            Task { @MainActor in self?.setShuffle(on) }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: RepeatMode = switch event.repeatType { case .one: .one; case .all: .all; default: .off }
            Task { @MainActor in self?.setRepeat(mode) }
            return .success
        }
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
    }

    private func updateRemoteCommandState() {
        let center = MPRemoteCommandCenter.shared()
        // CarPlay and other system remotes must be able to leave an unloaded/failed item.
        // Availability follows the queue, never AVPlayer's loaded item count or ready phase.
        center.nextTrackCommand.isEnabled = queue.current != nil && (nextPlayable(automatic: false) != nil || autoplay)
        center.previousTrackCommand.isEnabled = queue.current != nil
        center.changePlaybackPositionCommand.isEnabled = canSeek
        center.changeShuffleModeCommand.currentShuffleType = queue.isShuffled ? .items : .off
        center.changeRepeatModeCommand.currentRepeatType = switch queue.repeatMode { case .off: .off; case .all: .all; case .one: .one }
    }

    private func updateNowPlaying() {
        guard !isSkippingRapidly else { return }
        let infoCenter = MPNowPlayingInfoCenter.default()
        guard let song = queue.current?.song else {
            infoCenter.nowPlayingInfo = nil
            updateRemoteCommandState()
            return
        }
        var info = infoCenter.nowPlayingInfo ?? [:]
        if info[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String != song.id {
            info = [:]
            nowPlayingArtworkFor = nil
            nowPlayingAnimatedFor = nil
        }
        info[MPNowPlayingInfoPropertyExternalContentIdentifier] = song.id
        info[MPMediaItemPropertyTitle] = song.title
        info[MPMediaItemPropertyArtist] = song.artistLine
        info[MPMediaItemPropertyAlbumTitle] = song.album?.title
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position()
        info[MPNowPlayingInfoPropertyPlaybackRate] = timeAnchor.rate
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState = wantsToPlay ? .playing : .paused
        updateRemoteCommandState()

        if let url = song.artwork?.url(pixels: 320), nowPlayingArtworkFor != url, let loader = artworkLoader {
            nowPlayingArtworkFor = url
            let songId = song.id
            Task {
                guard let artwork = await loader(url) else { return }
                guard queue.current?.song.id == songId else { return }
                var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                info[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
        }
        if startup == nil, nowPlayingAnimatedFor != song.id, let loader = animatedArtworkLoader {
            nowPlayingAnimatedFor = song.id
            let songId = song.id
            Task {
                try? await Task.sleep(for: .milliseconds(750))
                guard queue.current?.song.id == songId else { return }
                let animated = await loader(song)
                guard !animated.isEmpty, queue.current?.song.id == songId else { return }
                var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                for (key, artwork) in animated where MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.contains(key) {
                    info[key] = artwork
                }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
        }
    }

    // MARK: - Persistence

    private struct Saved: Codable, Sendable {
        var queue: PlayQueue
        var position: TimeInterval
    }

    private var queueFile: URL? { storage?.appending(path: "queue.json") }
    private let saveClock = SaveClock()

    /// How many songs already played stay in the queue, for going back.
    static let historyLimit = 100

    /// Save the queue so the app reopens where it was. Encoding and writing happen off the
    /// main thread, a moment later, and only for the newest state: a run of taps on shuffle
    /// or repeat writes once and never holds up the screen.
    public func persistQueue() {
        lastPersisted = Date()
        guard let queueFile else { return }
        let version = saveClock.next()
        let saved = Saved(queue: queue, position: position())
        let clock = saveClock
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(300))
            guard clock.isNewest(version), let data = try? JSONEncoder().encode(saved), clock.isNewest(version) else { return }
            try? data.write(to: queueFile, options: .atomic)
        }
    }

    /// Save right now, on this thread: for when the app is leaving the screen and may be suspended.
    public func persistQueueNow() {
        lastPersisted = Date()
        guard let queueFile else { return }
        _ = saveClock.next()
        if let data = try? JSONEncoder().encode(Saved(queue: queue, position: position())) {
            try? data.write(to: queueFile, options: .atomic)
        }
    }

    private func persistSettings() {
        UserDefaults.standard.set(autoplay, forKey: "koda.autoplay")
        UserDefaults.standard.set(normalizesVolume, forKey: "koda.normalizeVolume")
        UserDefaults.standard.set(cachesWhileStreaming, forKey: "koda.cacheWhileStreaming")
        UserDefaults.standard.set(crossfades, forKey: "koda.crossfade")
        UserDefaults.standard.set(crossfadeDuration, forKey: "koda.crossfadeDuration")
        UserDefaults.standard.set(autoMix, forKey: "koda.autoMix")
        UserDefaults.standard.set(equalizer.rawValue, forKey: "koda.equalizer")
        UserDefaults.standard.set(unmeteredQuality.rawValue, forKey: "koda.streaming.unmetered")
        UserDefaults.standard.set(meteredQuality.rawValue, forKey: "koda.streaming.metered")
    }

    /// The last queue comes back paused; nothing loads until play is pressed.
    private func restore() {
        // Both are read before either is set: setting one saves both.
        let defaults = UserDefaults.standard
        let savedAutoplay = defaults.object(forKey: "koda.autoplay") as? Bool
        let savedNormalize = defaults.object(forKey: "koda.normalizeVolume") as? Bool
        let savedCaching = defaults.object(forKey: "koda.cacheWhileStreaming") as? Bool
        let savedCrossfade = defaults.object(forKey: "koda.crossfade") as? Bool
        let savedCrossfadeDuration = defaults.object(forKey: "koda.crossfadeDuration") as? Double
        let savedAutoMix = defaults.object(forKey: "koda.autoMix") as? Bool
        let savedEqualizer = defaults.string(forKey: "koda.equalizer").flatMap(EqualizerPreset.init(rawValue:))
        let savedUnmetered = defaults.string(forKey: "koda.streaming.unmetered").flatMap(StreamQuality.init(rawValue:))
        let savedMetered = defaults.string(forKey: "koda.streaming.metered").flatMap(StreamQuality.init(rawValue:))
        if let savedEqualizer { equalizer = savedEqualizer }
        if let savedUnmetered { unmeteredQuality = savedUnmetered }
        if let savedMetered { meteredQuality = savedMetered }
        if let savedAutoMix { autoMix = savedAutoMix }
        if let savedAutoplay { autoplay = savedAutoplay }
        if let savedNormalize { normalizesVolume = savedNormalize }
        if let savedCaching { cachesWhileStreaming = savedCaching }
        if let savedCrossfade { crossfades = savedCrossfade }
        if let savedCrossfadeDuration { crossfadeDuration = min(12, max(1, savedCrossfadeDuration)) }
        guard let queueFile, let data = try? Data(contentsOf: queueFile),
              let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.queue.current != nil else { return }
        queue = saved.queue
        // A queue saved by an older version kept every song ever played.
        queue.trimHistory(keeping: Self.historyLimit)
        duration = queue.current.map { expectedLength(of: $0.song) } ?? 0
        timeAnchor = TimeAnchor(position: saved.position, date: Date(), rate: 0)
        phase = .idle
        updateNowPlaying()
    }
}
