import ImageIO
import KodaCore
import MediaPlayer
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Loads artwork once, at the size it is drawn.
///
/// Decoding a 544px cover for a 48pt row wastes memory a long shelf cannot
/// afford, so images are downsampled while decoding and cached per size. Sizes go in steps
/// (`Artwork.steps`), so a row, a card and a page's header share a few downloads of a cover.
/// Downloads go through `URLCache`, so a relaunch draws from disk: read directly, which takes a
/// millisecond or two where a round through `URLSession` took twenty, and decoded a few at a time
/// off this actor, where they used to wait in line for each other.
actor ImagePipeline {
    static let shared = ImagePipeline()

    private let session: URLSession
    // Artwork for the current queue must not sit behind the Home feed's
    // requests. Both sessions share the same disk cache and in-flight keys.
    private let playbackSession: URLSession
    /// Covers nobody is looking at yet, a few at a time so they never crowd out those on screen.
    private let aheadSession: URLSession
    private nonisolated let disk: URLCache
    /// Reads and decodes. Not on Swift's own threads, which it would block, and not as wide as the
    /// processor: a page's worth of covers mustn't take every core while it is being pushed.
    private nonisolated let reader: OperationQueue
    // NSCache is thread-safe; it is read without hopping onto the actor for a view's first frame.
    private nonisolated(unsafe) let memory = NSCache<NSString, PlatformImage>()
    /// The key in `memory` of each picture's largest size, under its address without a size.
    private nonisolated(unsafe) let largest = NSCache<NSString, NSString>()
    private var inFlight: [String: Task<(image: PlatformImage?, downloaded: Bool), Never>] = [:]
    /// Downloads on their way, by address: a cover being fetched ahead when its view appears is
    /// waited for, not fetched again.
    private var downloads: [URL: Task<Data?, Never>] = [:]
    /// Addresses to fetch ahead, next first.
    private var ahead: [URL] = []
    private var fetchingAhead = 0
    private static let aheadAtOnce = 3
    private static let aheadLimit = 150

    init() {
        disk = URLCache(memoryCapacity: 16 << 20, diskCapacity: 300 << 20, directory: URL.cachesDirectory.appending(path: "artwork"))
        reader = OperationQueue()
        reader.maxConcurrentOperationCount = 3
        reader.qualityOfService = .userInitiated
        let config = URLSessionConfiguration.default
        config.urlCache = disk
        config.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: config)
        config.httpMaximumConnectionsPerHost = 3
        config.timeoutIntervalForRequest = 4
        playbackSession = URLSession(configuration: config)
        config.httpMaximumConnectionsPerHost = Self.aheadAtOnce
        config.timeoutIntervalForRequest = 20
        aheadSession = URLSession(configuration: config)
        // About two screens' more covers than the 80 MB there was, on phones with room for it.
        memory.totalCostLimit = Int(min(128 << 20, max(64 << 20, ProcessInfo.processInfo.physicalMemory / 48)))
        largest.countLimit = 2048
    }

    #if DEBUG && targetEnvironment(simulator)
    // A paused UI fixture with a bundled cover. Never request music or cover art from a provider.
    @MainActor func playerFixture() -> Artwork {
        let url = URL(string: "fixture://player/cover")!
        if let image = UIImage(named: "KodaIcon") {
            let key = Self.key(url, Artwork.step(for: Int(image.size.width))) as NSString
            memory.setObject(image, forKey: key)
            largest.setObject(key, forKey: Self.sizeless(url))
        }
        return Artwork(url: url)
    }
    #endif

    /// Bytes of artwork kept on disk.
    func diskUsage() -> Int {
        disk.currentDiskUsage
    }

    /// Forget every downloaded cover; they download again as they are shown.
    func clear() {
        ahead = []
        disk.removeAllCachedResponses()
        memory.removeAllObjects()
        largest.removeAllObjects()
    }

    /// A cached image, without waiting; for the first frame of a view.
    nonisolated func cached(_ url: URL, pixels: Int) -> PlatformImage? {
        let step = Artwork.step(for: pixels)
        return memory.object(forKey: Self.key(Self.address(url, step), step) as NSString)
    }

    /// The same picture at the largest size in memory, to show until the right size has loaded.
    nonisolated func cachedAtAnySize(_ url: URL) -> PlatformImage? {
        largest.object(forKey: Self.sizeless(url)).flatMap(memory.object(forKey:))
    }

    /// The picture at `pixels` or the step above it. `keeps` off leaves it out of memory, for one
    /// only looked at in passing.
    func image(_ url: URL, pixels: Int, playback: Bool = false, keeps: Bool = true) async -> PlatformImage? {
        await load(url, pixels: pixels, playback: playback, keeps: keeps).image
    }

    /// The same, and whether it had to be downloaded: only such a picture fades in. Told from the
    /// time it took, one on disk faded in whenever the main thread was busy building its page.
    /// `ahead`: read behind everything on screen.
    func load(_ url: URL, pixels: Int, playback: Bool = false, keeps: Bool = true, ahead: Bool = false) async -> (image: PlatformImage?, downloaded: Bool) {
        let step = Artwork.step(for: pixels)
        let address = Self.address(url, step)
        let key = Self.key(address, step)
        if let hit = memory.object(forKey: key as NSString) { return (hit, false) }
        if let running = inFlight[key] { return await running.value }
        let task = Task.detached(priority: .userInitiated) { [self] () -> (image: PlatformImage?, downloaded: Bool) in
            if let found = await saved(address, step: step, asked: url, ahead: ahead) { return (found, false) }
            for candidate in SoundCloudRules.artworkURLs(address, pixels: step) {
                guard let data = await download(candidate, over: playback ? playbackSession : session),
                      let image = await onReader({ Self.downsample(data, pixels: step) }) else { continue }
                return (image, true)
            }
            return (nil, true)
        }
        inFlight[key] = task
        let loaded = await task.value
        inFlight[key] = nil
        if keeps, let image = loaded.image { remember(image, for: url, key: key) }
        return loaded
    }

    /// Decodes covers already on disk, to be there in the first frame of a page not opened yet.
    /// Never asks the network. `urgent` for the page about to be drawn; otherwise behind every
    /// cover on screen, and one at a time.
    func hold(_ covers: [Artwork], points: CGFloat, scale: CGFloat, urgent: Bool = false) async {
        let step = Artwork.step(for: Int((points * scale).rounded(.up)))
        await withTaskGroup(of: Void.self) { group in
            for cover in covers {
                let url = cover.url, address = Self.address(url, step), key = Self.key(address, step)
                guard memory.object(forKey: key as NSString) == nil, inFlight[key] == nil else { continue }
                if !urgent {
                    await playerOpeningFinished()
                    guard !Task.isCancelled else { return }
                }
                group.addTask {
                    guard await self.onReader(ahead: !urgent, { [self] in isSaved(address, step: step) }) else { return }
                    // As a view would ask, so one that asks meanwhile waits for this rather than reading it again.
                    _ = await self.load(url, pixels: step, ahead: !urgent)
                }
                if !urgent { await group.next() }
            }
        }
    }

    /// The same picture smaller, from disk, for a first look while the right size downloads: a page
    /// opened from a card after a relaunch has the card's. Nil when the right size, or a larger one,
    /// is on disk too, since that is as quick to show.
    func standIn(_ url: URL, pixels: Int) async -> PlatformImage? {
        let step = Artwork.step(for: pixels)
        // Only Google's image hosts have a picture at several sizes.
        guard Artwork(url: url).askedPixels != nil else { return nil }
        let found = await onReader { [self] () -> (image: PlatformImage, step: Int)? in
            guard !isSaved(Self.address(url, step), step: step) else { return nil }
            for smaller in Artwork.steps.reversed() where smaller < step {
                if let data = data(at: Self.address(url, smaller)), let image = Self.downsample(data, pixels: smaller) { return (image, smaller) }
            }
            return nil
        }
        guard let found else { return nil }
        remember(found.image, for: url, key: Self.key(Self.address(url, found.step), found.step))
        return found.image
    }

    /// Whether the picture at exactly this address is on disk.
    func isOnDisk(_ url: URL) async -> Bool { await onReader(ahead: true) { [self] in data(at: url) != nil } }

    /// Download into the disk cache without decoding: for pictures wanted soon, not yet, so they
    /// draw from disk when they're shown without holding memory until then.
    func warm(_ url: URL) async {
        await fetch(Self.address(url, Artwork(url: url).askedPixels.map { Artwork.step(for: $0) }), over: session)
    }

    /// Covers a page will show as it is scrolled, the likeliest first, fetched to disk a few at a
    /// time behind everything on screen. As many as the connection allows (`PrefetchAllowance`).
    /// The page asked for last goes first: it is the one being looked at.
    func prefetch(_ covers: [URL], pixels: Int) {
        let step = Artwork.step(for: pixels)
        let wanted = covers.prefix(PrefetchAllowance.current.covers).map { Self.address($0, step) }
        guard !wanted.isEmpty else { return }
        let asked = Set(wanted)
        ahead = Array((wanted + ahead.filter { !asked.contains($0) }).prefix(Self.aheadLimit))
        while fetchingAhead < min(Self.aheadAtOnce, ahead.count) {
            fetchingAhead += 1
            Task(priority: .utility) { await fetchAhead() }
        }
    }

    /// The same for covers drawn `points` wide.
    func prefetch(_ covers: [Artwork], points: CGFloat, scale: CGFloat) {
        prefetch(covers.map(\.url), pixels: Int((points * scale).rounded(.up)))
    }

    private func fetchAhead() async {
        // Asked again each time: the listener may have left Wi-Fi with a page's worth still to come.
        while !ahead.isEmpty, PrefetchAllowance.current.covers > 0 {
            await fetch(ahead.removeFirst(), over: aheadSession)
        }
        fetchingAhead -= 1
    }

    /// Gets `address` onto the disk unless it, or the same picture larger, is there.
    private func fetch(_ address: URL, over session: URLSession) async {
        let step = Artwork(url: address).askedPixels ?? 0
        guard await !onReader({ [self] in isSaved(address, step: step) }) else { return }
        for candidate in SoundCloudRules.artworkURLs(address, pixels: step) {
            if await download(candidate, over: session) != nil { return }
        }
    }

    private func download(_ url: URL, over session: URLSession) async -> Data? {
        // One that failed may have been given up on sooner than this one would be: ask again.
        if let running = downloads[url], let data = await running.value { return data }
        let task = Task.detached { () -> Data? in
            guard let (data, response) = try? await session.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return data
        }
        downloads[url] = task
        let data = await task.value
        downloads[url] = nil
        return data
    }

    private func remember(_ image: PlatformImage, for url: URL, key: String) {
        memory.setObject(image, forKey: key as NSString, cost: Self.cost(image))
        if (cachedAtAnySize(url)?.size.width ?? 0) <= image.size.width {
            largest.setObject(key as NSString, forKey: Self.sizeless(url))
        }
    }

    // MARK: Disk

    /// `ahead`: nobody is waiting for it, so it lets what is on screen go first.
    private nonisolated func onReader<T: Sendable>(ahead: Bool = false, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let operation = BlockOperation { continuation.resume(returning: work()) }
            if ahead {
                operation.queuePriority = .low
                operation.qualityOfService = .utility
            }
            reader.addOperation(operation)
        }
    }

    /// The picture from disk at `step`, from a larger one that is there, or at exactly the size
    /// `asked` names: what versions before the steps saved, which an update shouldn't fetch again.
    private nonisolated func saved(_ address: URL, step: Int, asked: URL, ahead: Bool = false) async -> PlatformImage? {
        await onReader(ahead: ahead) { [self] () -> PlatformImage? in
            for url in Self.onDisk(address, step: step) + (asked == address ? [] : [asked]) {
                if let data = data(at: url), let image = Self.downsample(data, pixels: step) { return image }
            }
            return nil
        }
    }

    private nonisolated func isSaved(_ address: URL, step: Int) -> Bool {
        Self.onDisk(address, step: step).contains { data(at: $0) != nil }
    }

    private nonisolated func data(at url: URL) -> Data? {
        guard let found = disk.cachedResponse(for: URLRequest(url: url)), (found.response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return found.data
    }

    /// Where the picture may be on disk large enough for `step`, nearest size first.
    private nonisolated static func onDisk(_ address: URL, step: Int) -> [URL] {
        guard Artwork(url: address).askedPixels != nil else {
            // SoundCloud's 500-pixel copy doesn't stand for the original where that is wanted.
            return SoundCloudRules.artworkURLs(address, pixels: step).filter { step <= 500 || !$0.absoluteString.contains("-t500x500.") }
        }
        return [address] + Artwork.steps.filter { $0 > step }.map { Self.address(address, $0) }
    }

    /// The request handler runs on a MediaPlayer queue, so it must not be main-actor isolated.
    nonisolated static func nowPlayingArtwork(_ image: PlatformImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    /// Bytes the decoded image holds: images are made one point per pixel.
    private nonisolated static func cost(_ image: PlatformImage) -> Int {
        Int(image.size.width * image.size.height * 4)
    }

    private nonisolated static func key(_ url: URL, _ pixels: Int) -> String { "\(pixels)|\(url.absoluteString)" }

    /// `url` asking for `step` pixels; as it is when its host takes no size.
    private nonisolated static func address(_ url: URL, _ step: Int?) -> URL { step.map { Artwork(url: url).url(pixels: $0) } ?? url }

    private nonisolated static func sizeless(_ url: URL) -> NSString { Artwork(url: url).url(pixels: 0).absoluteString as NSString }

    private nonisolated static func downsample(_ data: Data, pixels: Int) -> PlatformImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return PlatformImage(cgImage: cg)
    }
}
