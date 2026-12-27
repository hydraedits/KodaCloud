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
/// afford, so images are downsampled while decoding and cached per size.
/// Downloads go through `URLCache`, so a relaunch draws from disk.
actor ImagePipeline {
    static let shared = ImagePipeline()

    private let session: URLSession
    // Artwork for the current queue must not sit behind the Home feed's
    // requests. Both sessions share the same disk cache and in-flight keys.
    private let playbackSession: URLSession
    // NSCache is thread-safe; it is read without hopping onto the actor for a view's first frame.
    private nonisolated(unsafe) let memory = NSCache<NSString, PlatformImage>()
    /// The key in `memory` of each picture's largest size, under its address without a size.
    private nonisolated(unsafe) let largest = NSCache<NSString, NSString>()
    private var inFlight: [String: Task<PlatformImage?, Never>] = [:]
    private var warming: Set<URL> = []

    init() {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 300 << 20, directory: URL.cachesDirectory.appending(path: "artwork"))
        config.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: config)
        config.httpMaximumConnectionsPerHost = 3
        config.timeoutIntervalForRequest = 4
        playbackSession = URLSession(configuration: config)
        memory.totalCostLimit = 80 << 20
        largest.countLimit = 2048
    }

    #if DEBUG && targetEnvironment(simulator)
    // A paused UI fixture with a bundled cover. Never request music or cover art from a provider.
    @MainActor func playerFixture() -> Artwork {
        let url = URL(string: "fixture://player/cover")!
        if let image = UIImage(named: "KodaIcon") {
            let key = Self.key(url, Int(image.size.width)) as NSString
            memory.setObject(image, forKey: key)
            largest.setObject(key, forKey: Self.sizeless(url))
        }
        return Artwork(url: url)
    }
    #endif

    /// Bytes of artwork kept on disk.
    func diskUsage() -> Int {
        session.configuration.urlCache?.currentDiskUsage ?? 0
    }

    /// Forget every downloaded cover; they download again as they are shown.
    func clear() {
        session.configuration.urlCache?.removeAllCachedResponses()
        memory.removeAllObjects()
        largest.removeAllObjects()
    }

    /// A cached image, without waiting; for the first frame of a view.
    nonisolated func cached(_ url: URL, pixels: Int) -> PlatformImage? {
        memory.object(forKey: Self.key(url, pixels) as NSString)
    }

    /// The same picture at the largest size in memory, to show until the right size has loaded.
    nonisolated func cachedAtAnySize(_ url: URL) -> PlatformImage? {
        largest.object(forKey: Self.sizeless(url)).flatMap(memory.object(forKey:))
    }

    func image(_ url: URL, pixels: Int, playback: Bool = false) async -> PlatformImage? {
        let key = Self.key(url, pixels)
        if let hit = memory.object(forKey: key as NSString) { return hit }
        if let running = inFlight[key] { return await running.value }
        let transport = playback ? playbackSession : session
        let task = Task<PlatformImage?, Never> {
            for candidate in SoundCloudRules.artworkURLs(url) {
                guard let (data, response) = try? await transport.data(from: candidate),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let image = Self.downsample(data, pixels: pixels) else { continue }
                return image
            }
            return nil
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image {
            memory.setObject(image, forKey: key as NSString, cost: Self.cost(image))
            if (cachedAtAnySize(url)?.size.width ?? 0) <= image.size.width {
                largest.setObject(key as NSString, forKey: Self.sizeless(url))
            }
        }
        return image
    }

    /// Download into the disk cache without decoding: for pictures wanted soon, not yet, so they
    /// draw from disk when they're shown without holding memory until then.
    func warm(_ url: URL) async {
        guard !warming.contains(url), session.configuration.urlCache?.cachedResponse(for: URLRequest(url: url)) == nil else { return }
        warming.insert(url)
        _ = try? await session.data(from: url)
        warming.remove(url)
    }

    /// The request handler runs on a MediaPlayer queue, so it must not be main-actor isolated.
    nonisolated static func nowPlayingArtwork(_ image: PlatformImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    /// Bytes the decoded image holds: images are made one point per pixel.
    private nonisolated static func cost(_ image: PlatformImage) -> Int {
        Int(image.size.width * image.size.height * 4)
    }

    private static func key(_ url: URL, _ pixels: Int) -> String { "\(pixels)|\(url.absoluteString)" }

    private static func sizeless(_ url: URL) -> NSString { Artwork(url: url).url(pixels: 0).absoluteString as NSString }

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
