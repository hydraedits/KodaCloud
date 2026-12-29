import AVFoundation
import Foundation

extension PlayQueue {
    /// The automatic handoff comes first. Repeat One still allows a manual skip.
    /// Stop after one lap, even if every remaining track is unavailable.
    func preparationWindow(limit: Int, excluding unavailable: Set<UUID>, automatic: Bool = true) -> [QueueItem] {
        guard let start = currentIndex, limit > 0 else { return [] }
        var result: [QueueItem] = []
        if automatic, repeatMode == .one { result.append(items[start]) }
        for offset in 1...items.count {
            if result.count == limit { break }
            let index = start + offset
            if index >= items.count, repeatMode == .off { break }
            let candidate = items[index % items.count]
            if index % items.count == start, items.count > 1 || !result.isEmpty { break }
            if !unavailable.contains(candidate.id) { result.append(candidate) }
        }
        return result
    }

    /// The nearest song before the current one that `fits`. Repeating, it goes on round from the end.
    func itemBefore(where fits: (QueueItem) -> Bool) -> QueueItem? {
        guard let start = currentIndex else { return nil }
        return items[..<start].last(where: fits) ?? (repeatMode == .off ? nil : items[(start + 1)...].last(where: fits))
    }
}

/// A short-lived reservation for one queue occurrence. The foreground can take
/// over an unfinished lookup without starting a second SoundCloud fallback search.
@MainActor
final class QueuePreparation {
    static let expiryMargin: TimeInterval = 20
    let quality: StreamQuality
    let lookup: Task<ResolvedStream, Error>
    var stream: ResolvedStream?
    var artwork: Task<Void, Never>?
    var item: AVPlayerItem?
    var player: AVQueuePlayer?
    var failed = false

    init(quality: StreamQuality, resolve: @escaping @MainActor () async throws -> ResolvedStream) {
        self.quality = quality
        lookup = Task {
            do {
                return try await resolve()
            } catch {
                try Task.checkCancellation()
                guard Self.transient(error) else { throw error }
                try await Task.sleep(for: .milliseconds(250))
                return try await resolve()
            }
        }
    }

    deinit { artwork?.cancel() }

    private static func transient(_ error: Error) -> Bool {
        if case .network = error as? MusicError { return true }
        if case .network = error as? SoundCloudError { return true }
        return (error as? URLError).map { [.networkConnectionLost, .timedOut, .cannotConnectToHost].contains($0.code) } ?? false
    }

    static func unavailable(_ error: Error) -> Bool {
        if case .unplayable = error as? MusicError { return true }
        if case .ageRestricted = error as? MusicError { return true }
        if case .accountAudioUnavailable = error as? MusicError { return true }
        return (error as? SoundCloudError) == .noMatch
    }

    func reusable(at now: Date, quality: StreamQuality) -> Bool {
        guard quality == self.quality, item?.status != .failed else { return false }
        // SoundCloud links can last only four minutes. YouTube's ten-minute
        // resolver cache margin would reject every one of them immediately.
        return stream?.expiresAt.map { $0.timeIntervalSince(now) > Self.expiryMargin } ?? true
    }
}
