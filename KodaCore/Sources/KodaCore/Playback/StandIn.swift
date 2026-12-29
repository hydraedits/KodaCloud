import Foundation
import os

/// The public upload that plays in place of a song YouTube holds back.
public struct StandIn: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// The same recording: another release of it, or another upload.
        case recording
        /// The song as released, for an album's own mix of it that is nowhere to be had.
        case otherMix
        /// The music video, which can have its own opening, ending or cut.
        case musicVideo
    }

    public var videoId: String
    public var kind: Kind
    /// How long it really runs.
    public var duration: TimeInterval?

    public init(videoId: String, kind: Kind, duration: TimeInterval?) {
        self.videoId = videoId
        self.kind = kind
        self.duration = duration
    }

    /// What to tell the listener; nil when they hear the recording they chose.
    public var note: String? {
        switch kind {
        case .recording: nil
        case .otherMix: "Playing the single version"
        case .musicVideo: "Playing the music video version"
        }
    }
}

/// What was found for songs YouTube holds back, kept between launches so a second play starts at
/// once. It names public videos only and holds no links, so every profile can share it. Each
/// answer runs out: YouTube can release a song again, and somebody can upload one.
final class StandIns: Sendable {
    enum Answer: Codable, Equatable {
        case found(StandIn)
        /// The artist's own SoundCloud upload, looked up there by the length YouTube gave.
        case artistUpload(TimeInterval?)
        /// An album track listed as its music video, which turned out to be the best there is.
        case ownVideo
        /// Nothing public anywhere.
        case nothing
    }

    private struct Entry: Codable {
        var answer: Answer
        var at: Date
        /// The search that gave it; nil before they were counted.
        var search: Int?
    }

    /// Raised when the search finds more than it did: a miss by an older one says nothing now.
    static let searchVersion = 2

    static let foundLasts: TimeInterval = 7 * 24 * 60 * 60
    static let nothingLasts: TimeInterval = 24 * 60 * 60
    static let limit = 400
    private static let key = "koda.standIns"

    private let suite: String?
    private let entries: OSAllocatedUnfairLock<[String: Entry]>

    /// - Parameter suite: a `UserDefaults` suite, so tests keep their own.
    init(suite: String?) {
        self.suite = suite
        let saved = Self.defaults(suite).data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) }
        entries = OSAllocatedUnfairLock(initialState: saved ?? [:])
    }

    private static func defaults(_ suite: String?) -> UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    func answer(for id: String, now: Date = Date()) -> Answer? {
        guard let entry = entries.withLock({ $0[id] }) else { return nil }
        let age = now.timeIntervalSince(entry.at)
        let lasts = switch entry.answer {
        case .found, .artistUpload: Self.foundLasts
        case .ownVideo, .nothing: entry.search == Self.searchVersion ? Self.nothingLasts : 0
        }
        return age >= 0 && age < lasts ? entry.answer : nil
    }

    func standIn(for id: String) -> StandIn? {
        if case .found(let standIn) = answer(for: id) { standIn } else { nil }
    }

    /// Nil forgets the song, so the next play looks again.
    func set(_ answer: Answer?, for id: String, now: Date = Date()) {
        let data = entries.withLock { entries -> Data? in
            if answer == nil, entries[id] == nil { return nil }
            entries[id] = answer.map { Entry(answer: $0, at: now, search: Self.searchVersion) }
            while entries.count > Self.limit, let oldest = entries.min(by: { $0.value.at < $1.value.at }) { entries[oldest.key] = nil }
            return try? JSONEncoder().encode(entries)
        }
        if let data { Self.defaults(suite).set(data, forKey: Self.key) }
    }
}
