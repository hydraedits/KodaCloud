import Foundation

/// What plays for a song whose own video YouTube won't play here: often an album is held back
/// while its singles and other uploads are not. In order:
///  1. the same recording on another release;
///  2. the same recording in another upload, the artist's before a fan's;
///  3. for an album's own mix, the song as it was released;
///  4. the artist's official music video, whatever its opening and ending add;
///  5. a fan's music video of the song, which has to run as long as the song.
/// Names decide what is the same song, and all but 3 and 4 have to match its length too. A miss is
/// better than another song. `Player` asks the artist's SoundCloud after these.
struct OtherUpload: Sendable {
    var stream: ResolvedStream
    var standIn: StandIn

    enum Scope: Sendable { case songs, videos, all }

    /// Streams tried for each step, so that a wall of refused uploads ends.
    private static let tries = 5

    /// - Parameter year: when the song's album came out, asked for only when the other searches find nothing.
    static func find(original: Song, songsOnly: Bool = false,
                     year: @Sendable () async throws -> Int? = { nil },
                     search: @Sendable (String, Scope) async throws -> SearchResults,
                     stream: @Sendable (String) async throws -> ResolvedStream) async throws -> OtherUpload {
        var tried: Set<String> = [original.id]
        var released: [Song] = [], videos: [Song] = [], fanVideos: [Song] = []

        func first(of candidates: [Song], as kind: StandIn.Kind, fits: (ResolvedStream, Song) -> Bool) async throws -> OtherUpload? {
            for candidate in candidates.filter({ tried.insert($0.id).inserted }).prefix(tries) {
                try Task.checkCancellation()
                do {
                    let found = try await stream(candidate.id)
                    try Task.checkCancellation()
                    guard fits(found, candidate) else { continue }
                    return OtherUpload(stream: found, standIn: StandIn(videoId: candidate.id, kind: kind, duration: found.duration ?? candidate.duration))
                } catch MusicError.unplayable, MusicError.ageRestricted, MusicError.accountAudioUnavailable { continue }
            }
            return nil
        }

        let sameLength: (ResolvedStream, Song) -> Bool = { found, candidate in
            SoundCloudRules.uploadDurationMatches(original: original.duration, candidate: found.duration ?? candidate.duration)
                && SoundCloudRules.namesNoOtherVersion(found.title, than: original)
        }
        let anyCut: (ResolvedStream, Song) -> Bool = { found, candidate in
            SoundCloudRules.versionDurationMatches(original: original.duration, candidate: found.duration ?? candidate.duration)
                && SoundCloudRules.namesNoOtherVersion(found.title, than: original)
        }

        let missesSeconds: (Song) -> Bool = { candidate in
            guard let length = original.duration, let own = candidate.duration else { return false }
            return length - own > 3
        }

        let queries = SoundCloudRules.uploadQueries(for: original)
        let videoQueries = [SoundCloudRules.albumMixQuery(for: original)].compactMap { $0 } + queries
        let pages = queries.map { ($0, Scope.songs) } + (songsOnly ? [] : videoQueries.map { ($0, .videos) } + [(queries[0], .all)])
        var plain: [Song] = [], annotated: [Song] = [], listed = false
        /// `isLast` when the same scope isn't searched again under the title's other script.
        func look(for query: String, in scope: Scope, isLast: Bool) async throws -> OtherUpload? {
            try Task.checkCancellation()
            let page = try await search(query, scope)
            let top: [Song] = if case .song(let song) = page.top { [song] } else { [] }
            let candidates = top + page.topSongs + page.songs + page.videos
            if !candidates.isEmpty { listed = true }
            var sure: [Song] = [], filed: [Song] = []
            for candidate in candidates where !(scope == .songs && candidate.isVideo) {
                let theirs = SoundCloudRules.isByArtist(candidate, of: original)
                // A release by somebody else is a cover, whomever its title credits.
                if !candidate.isVideo, !theirs { continue }
                let official = theirs && (!candidate.isVideo || page.officialVideos.contains(candidate.id))
                if SoundCloudRules.uploadMatches(original: original, candidate: candidate),
                   candidate.duration == nil || SoundCloudRules.uploadDurationMatches(original: original.duration, candidate: candidate.duration) {
                    if official { sure.append(candidate); continue }
                    switch SoundCloudRules.label(of: candidate, original: original) {
                    case .album: filed.append(candidate)
                    case .plain: plain.append(candidate)
                    case .annotated: annotated.append(candidate)
                    case .video: fanVideos.append(candidate)
                    }
                } else if official, !songsOnly, SoundCloudRules.isReleasedVersion(of: original, candidate),
                          candidate.duration == nil || SoundCloudRules.versionDurationMatches(original: original.duration, candidate: candidate.duration) {
                    if candidate.isVideo { videos.append(candidate) } else { released.append(candidate) }
                }
            }
            if let found = try await first(of: sure + filed, as: .recording, fits: sameLength) { return found }
            // The rest wait for the title's other script, which can bring a surer one.
            guard isLast else { return nil }
            // One that misses seconds of the song is an edit or a broadcast more often than the others.
            let rest = plain + annotated, whole = rest.filter { !missesSeconds($0) }
            return try await first(of: whole + rest.filter(missesSeconds), as: .recording, fits: sameLength)
        }
        for (index, (query, scope)) in pages.enumerated() {
            let isLast = index + 1 == pages.count || pages[index + 1].1 != scope
            if let found = try await look(for: query, in: scope, isLast: isLast) { return found }
        }
        // It costs two more requests, so only now.
        if !songsOnly, original.album != nil, let query = SoundCloudRules.releaseQuery(for: original, year: try await year()),
           let found = try await look(for: query, in: .videos, isLast: true) { return found }

        // Without a mix of the album's own, a song of another length is another recording.
        if SoundCloudRules.released(original) != nil, let found = try await first(of: released, as: .otherMix, fits: anyCut) { return found }
        if let found = try await first(of: videos, as: .musicVideo, fits: anyCut) { return found }
        if let found = try await first(of: fanVideos, as: .musicVideo, fits: sameLength) { return found }
        // YouTube always has something to show for a search; pages with nothing on them are no answer.
        guard listed else { throw MusicError.badResponse(200) }
        throw SoundCloudError.noMatch
    }
}

extension YouTubeMusic {
    /// Another public upload to play for `song`; see `OtherUpload`. Throws `SoundCloudError.noMatch`
    /// when there is none. `songsOnly` leaves out videos and other versions.
    func otherUpload(of song: Song, quality: StreamQuality, songsOnly: Bool = false) async throws -> OtherUpload {
        try await OtherUpload.find(original: await withKnownLength(song), songsOnly: songsOnly, year: {
            guard let album = song.album else { return nil }
            // An album page that can't be read says nothing about the song; a refusal or a lost
            // connection does, as it does for a search.
            do { return try await self.album(album.id).album.year }
            catch MusicError.badResponse(let code) where code != 403 && code != 429 { return nil }
        }, search: { query, scope in
            switch scope {
            case .songs: try await self.searchForFallback(query, filter: .songs)
            case .videos: try await self.videosForFallback(query)
            case .all: try await self.searchForFallback(query, filter: .all)
            }
        }, stream: { id in
            try await self.stream(for: id, quality: quality)
        })
    }

    /// The song under the length YouTube gave with its refusal. Cards on Home and in Search have
    /// none, and nothing matches without one; an album's list can be a second or two out.
    func withKnownLength(_ song: Song) async -> Song {
        var song = song
        song.duration = await streams.refusedLength(song.id) ?? song.duration
        return song
    }
}
