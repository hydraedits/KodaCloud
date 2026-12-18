import AVFoundation
import Foundation
import ObjectiveC

/// Feeds AVFoundation a song from YouTube while keeping every byte that arrives, so next
/// time the song plays from the phone.
///
/// The asset gets a `koda-cache:` URL, which AVFoundation can't load by itself, so it asks
/// this loader for each byte range it wants. Bytes already on disk are answered from the
/// file. For the rest one ranged request runs at a time, from the first byte any waiting
/// request needs to the next byte already held; what arrives is written to the file and
/// answered from there. When nobody is waiting it fills the song's remaining gaps, so a
/// song that was skipped through still ends up whole. Everything runs on one serial queue.
final class CachingLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let stream: ResolvedStream
    private let length: Int64
    private let store: AudioStore
    private let queue = DispatchQueue(label: "koda.cachingloader", qos: .userInitiated)
    private var session: URLSession!
    private var requests: [AVAssetResourceLoadingRequest] = []
    private var task: URLSessionDataTask?
    /// Where the running request's next byte belongs, and where it stops.
    private var taskOffset: Int64 = 0
    private var taskEnd: Int64 = 0
    private var taskAccepted = false
    private var failure: Error?
    private let metered: Bool
    private var retriedOpening = false
    private var beganRequest = ContinuousClock.now
    private var rangeIgnored = false
    private var preparing: Bool
    // About eight seconds of 128 kbps AAC. Speculative items must not trigger
    // the whole-file background fill, particularly on a cellular connection.
    static let openingBytes: Int64 = 128 * 1024

    /// A waiting request this close ahead of the running one is left to it rather than
    /// starting a request of its own.
    private static let reachAhead: Int64 = 512 * 1024
    /// The most handed to AVFoundation in one go.
    private static let slice: Int64 = 512 * 1024

    /// Nil when the stream's length isn't known: without it the file can't be laid out.
    init?(stream: ResolvedStream, song: Song?, store: AudioStore, preparing: Bool = false, metered: Bool = false) {
        guard let length = stream.contentLength, length > 0 else { return nil }
        self.metered = metered
        self.preparing = preparing
        self.stream = stream
        self.length = length
        self.store = store
        super.init()
        store.prepare(stream, song: song)
        store.beginUse(stream.videoId)
        let operations = OperationQueue()
        operations.underlyingQueue = queue
        operations.maxConcurrentOperationCount = 1
        let configuration = URLSessionConfiguration.default
        // The file is the cache; URLCache keeping a second copy would only take space.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: SessionEvents(loader: self), delegateQueue: operations)
    }

    deinit {
        session.invalidateAndCancel()
        store.endUse(stream.videoId)
    }

    /// An asset reading through this loader; the asset keeps the loader alive, since its
    /// resource loader holds its delegate weakly.
    func makeAsset() -> AVURLAsset {
        let asset = AVURLAsset(url: URL(string: "koda-cache://audio/\(stream.videoId).m4a")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        objc_setAssociatedObject(asset, &loaderKey, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        queue.async { [weak self] in
            guard let self, self.task == nil else { return }
            if self.preparing { self.fetchIfNeeded() }
            else if let gap = self.store.firstGap(self.stream.videoId), gap.lowerBound == 0 {
                self.start(gap)
            }
        }
        return asset
    }

    static func promote(_ asset: AVAsset) {
        guard let loader = objc_getAssociatedObject(asset, &loaderKey) as? CachingLoader else { return }
        loader.queue.async {
            guard loader.preparing else { return }
            loader.preparing = false
            loader.task?.priority = URLSessionTask.highPriority
            loader.serve()
        }
    }

    // MARK: AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        requests.append(loadingRequest)
        serve()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        // The running request keeps going: what it fetches is kept either way.
        requests.removeAll { $0 === loadingRequest }
    }

    // MARK: Answering

    private func serve() {
        requests.removeAll { answer($0) }
        fetchIfNeeded()
    }

    /// Answer as much of `request` as the file holds; true once it is finished.
    private func answer(_ request: AVAssetResourceLoadingRequest) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentType = AVFileType.m4a.rawValue
            info.contentLength = length
            info.isByteRangeAccessSupported = true
        }
        guard let data = request.dataRequest else {
            request.finishLoading()
            return true
        }
        let end = data.requestsAllDataToEndOfResource ? length : min(length, data.requestedOffset + Int64(data.requestedLength))
        while data.currentOffset < end {
            let count = min(store.contiguousLength(stream.videoId, from: data.currentOffset), end - data.currentOffset, Self.slice)
            guard count > 0, let bytes = store.read(stream.videoId, at: data.currentOffset, count: count) else { break }
            data.respond(with: bytes)
        }
        if data.currentOffset >= end {
            request.finishLoading()
            return true
        }
        if let failure {
            request.finishLoading(with: failure)
            return true
        }
        return false
    }

    // MARK: Fetching

    /// Fixed absolute windows, even when AVFoundation asks for the entire file.
    /// Allow a small tail read for MP4 metadata. Other reads wait for promotion.
    static func speculativeRange(_ gap: Range<Int64>, length: Int64) -> Range<Int64>? {
        if gap.lowerBound < openingBytes { return gap.lowerBound..<min(openingBytes, gap.upperBound) }
        if gap.lowerBound >= length - 32 * 1024 { return gap }
        return nil
    }

    private func fetchIfNeeded() {
        guard failure == nil else { return }
        if preparing {
            guard task == nil, !rangeIgnored else { return }
            if let gap = store.firstGap(stream.videoId), gap.lowerBound < Self.openingBytes,
               let opening = Self.speculativeRange(gap, length: length) {
                start(opening)
                return
            }
            for request in requests {
                guard let offset = request.dataRequest?.currentOffset,
                      let gap = store.firstGap(stream.videoId, from: offset),
                      let range = Self.speculativeRange(gap, length: length) else { continue }
                start(range)
                return
            }
            return
        }
        guard let needed = requests.compactMap({ $0.dataRequest?.currentOffset }).min() else {
            if !metered, task == nil, let gap = store.firstGap(stream.videoId) { start(gap) }
            return
        }
        if task != nil, needed >= taskOffset, rangeIgnored || needed < min(taskEnd, taskOffset + Self.reachAhead) { return }
        guard let gap = store.firstGap(stream.videoId, from: needed) else { return }
        task?.cancel()
        start(gap)
    }

    /// Keep a slow connection from having to deliver a multi-megabyte response
    /// before playback can begin. The first request covers roughly four seconds.
    static func playbackRange(_ gap: Range<Int64>) -> Range<Int64> {
        let size: Int64 = gap.lowerBound == 0 ? 64 * 1024 : 512 * 1024
        return gap.lowerBound..<min(gap.upperBound, gap.lowerBound + size)
    }

    private func start(_ gap: Range<Int64>) {
        // Path classification can lag a network switch. Use the small opening
        // request on all paths, retaining full-file fill on Wi-Fi after startup.
        let range = !preparing && (metered || gap.lowerBound == 0) ? Self.playbackRange(gap) : gap
        var request = URLRequest(url: stream.url)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        request.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
        taskOffset = range.lowerBound
        taskEnd = range.upperBound
        taskAccepted = false
        beganRequest = .now
        let task = session.dataTask(with: request)
        task.priority = preparing ? URLSessionTask.lowPriority : URLSessionTask.highPriority
        self.task = task
        task.resume()
        // Reissue only a request that has delivered no bytes. Do not invalidate
        // the stream identity or tear down a working buffer on a slow link.
        if range.lowerBound == 0, !retriedOpening {
            queue.asyncAfter(deadline: .now() + 2) { [weak self, weak task] in
                guard let self, let task, task === self.task, !self.taskAccepted, !self.preparing else { return }
                self.retriedOpening = true
                task.cancel()
                AutoMixLog.note("queue opening had no bytes after 2 seconds, retrying range")
                self.start(range)
            }
        }
    }

    /// Whether the response is audio for the range asked; checked once, on its first bytes.
    private func accepts(_ response: URLResponse?) -> Bool {
        switch (response as? HTTPURLResponse)?.statusCode {
        case 206:
            return true
        case 200:
            // The range was ignored and the whole file is coming.
            rangeIgnored = true
            taskOffset = 0
            taskEnd = length
            return true
        default:
            return false
        }
    }

    fileprivate func received(_ data: Data, from task: URLSessionTask) {
        guard task === self.task else { return }
        if !taskAccepted {
            guard accepts(task.response) else {
                // googlevideo refused the URL; AVFoundation fails the item and the player reloads it.
                fail(URLError(.badServerResponse))
                return
            }
            if taskOffset == 0 {
                AutoMixLog.note("queue first bytes metered=\(metered) preparing=\(preparing) after \(beganRequest.duration(to: .now))")
            }
            taskAccepted = true
        }
        do {
            if preparing, rangeIgnored, taskOffset + Int64(data.count) >= Self.openingBytes {
                try store.write(data.prefix(Int(Self.openingBytes - taskOffset)), at: taskOffset, for: stream.videoId)
                task.cancel()
                self.task = nil
                serve()
                return
            }
            try store.write(data, at: taskOffset, for: stream.videoId)
        } catch {
            fail(error)
            return
        }
        taskOffset += Int64(data.count)
        serve()
    }

    fileprivate func completed(_ task: URLSessionTask, error: Error?) {
        guard task === self.task else { return }
        self.task = nil
        if let error, (error as? URLError)?.code != .cancelled {
            fail(error)
            return
        }
        // A refusal can come with no body, and so without any bytes to check it on; retrying
        // it would loop.
        if error == nil, !taskAccepted, !accepts(task.response) {
            fail(URLError(.badServerResponse))
            return
        }
        serve()
    }

    private func fail(_ error: Error) {
        failure = error
        task?.cancel()
        task = nil
        serve()
    }
}

nonisolated(unsafe) private var loaderKey: UInt8 = 0

/// The session's delegate. A session keeps its delegate until invalidated, so this holds the
/// loader weakly, letting it go with its asset.
private final class SessionEvents: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    weak var loader: CachingLoader?

    init(loader: CachingLoader) {
        self.loader = loader
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        loader?.received(data, from: dataTask)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        loader?.completed(task, error: error)
    }
}
