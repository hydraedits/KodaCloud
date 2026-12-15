import Foundation

extension SoundCloudRules {
    private static func withoutFeatures(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring|with)\s+[^\)\]]+[\)\]]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+(?:feat\.?|ft\.?|featuring)\s+.*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func artistName(_ text: String) -> String {
        withoutFeatures(text).replacingOccurrences(of: #"(?i)\s+-\s+Topic$"#, with: "", options: .regularExpression)
    }

    private static func words(_ text: String) -> Set<String> {
        let decoration: Set<String> = ["official", "audio", "video", "music", "lyrics", "lyric", "visualizer", "visualiser", "hd", "hq", "4k", "pv", "mv"]
        return Set(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map { $0 == "remastered" ? "remaster" : String($0) }
            .filter { !decoration.contains($0) })
    }

    /// A credited artist in an "Artist - Title" video label can differ from its uploader.
    private static func title(_ text: String, artist: Set<String>) -> (String, Bool) {
        let text = withoutFeatures(text)
        let parts = text.replacingOccurrences(of: " – ", with: " - ").replacingOccurrences(of: " — ", with: " - ").components(separatedBy: " - ")
        if parts.count > 1, words(parts[0]) == artist {
            return (parts.dropFirst().joined(separator: " - "), true)
        }
        return (text, false)
    }

    static func fallbackQueries(for song: Song) -> [String] {
        let artist = artistName(song.artistLine)
        let cleanTitle = title(song.title, artist: words(artist)).0
        var seen = Set<String>()
        return ["\(artist) \(cleanTitle)", "\(song.artistLine) \(song.title)"].map {
            $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func fallbackTextMatches(original: Song, candidate: Song) -> Bool {
        guard !candidate.isSoundCloud else { return false }
        let artist = words(artistName(original.artistLine))
        let sourceTitle = words(title(original.title, artist: artist).0)
        let (label, credited) = title(candidate.title, artist: artist)
        let candidateTitle = words(label)
        let candidateArtist = words(artistName(candidate.artistLine))
        // Version markers survive normalization. A music video must not turn into a remix,
        // clean edit, extended intro, pitch change or another recording of the same name.
        let versions: Set<String> = ["live", "remix", "mix", "cover", "instrumental", "karaoke", "sped", "speed", "slowed", "reverb", "nightcore", "acoustic", "edit", "remaster", "extended", "intro", "outro", "demo", "pitch", "clean", "8d", "boosted"]
        guard !sourceTitle.isEmpty, !artist.isEmpty, !candidateTitle.isEmpty,
              sourceTitle.intersection(versions) == candidateTitle.intersection(versions),
              Double(sourceTitle.intersection(candidateTitle).count) / Double(sourceTitle.union(candidateTitle).count) >= 0.85,
              credited || Double(artist.intersection(candidateArtist).count) / Double(artist.count) >= 0.7 else { return false }
        return true
    }

    static func fallbackDurationMatches(original: TimeInterval?, candidate: TimeInterval?) -> Bool {
        guard let a = original, let b = candidate, a.isFinite, b.isFinite, a > 0, b > 0 else { return false }
        return abs(a - b) <= max(4, a * 0.03)
    }
}

/// Read-only discovery, bounded to two query forms, Songs/All, and six plausible streams.
/// Text is checked before resolving a URL; the resolved duration is checked before playback.
enum SoundCloudFallback {
    static func resolve(original: Song,
                        search: @Sendable (String, SearchFilter) async throws -> SearchResults,
                        stream: @Sendable (String) async throws -> ResolvedStream) async throws -> ResolvedStream {
        var attempted = Set<String>()
        for query in SoundCloudRules.fallbackQueries(for: original) {
            for filter in [SearchFilter.songs, .all] {
                try Task.checkCancellation()
                let found = try await search(query, filter)
                let top: [Song] = if case .song(let song) = found.top { [song] } else { [] }
                for candidate in top + found.topSongs + found.songs + found.videos {
                    try Task.checkCancellation()
                    guard SoundCloudRules.fallbackTextMatches(original: original, candidate: candidate) else { continue }
                    if let duration = candidate.duration,
                       !SoundCloudRules.fallbackDurationMatches(original: original.duration, candidate: duration) { continue }
                    guard attempted.count < 6 else { throw SoundCloudError.noMatch }
                    guard attempted.insert(candidate.id).inserted else { continue }
                    do {
                        var resolved = try await stream(candidate.id)
                        try Task.checkCancellation()
                        guard SoundCloudRules.fallbackDurationMatches(original: original.duration, candidate: resolved.duration ?? candidate.duration) else { continue }
                        // The queue, cache, Likes, artwork and share link keep SoundCloud identity.
                        resolved.videoId = original.id
                        return resolved
                    } catch is CancellationError { throw CancellationError() }
                    catch MusicError.unplayable { continue }
                }
            }
        }
        throw SoundCloudError.noMatch
    }
}
