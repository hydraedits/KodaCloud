import Foundation

/// What says whether a song is explicit, from the surest down: the badge on the song itself, the
/// badge on a music video's song version, and only where YouTube says nothing either way, the
/// words of its title. [verified December 2026: 73 of 73 songs have the same badge in search and
/// in `music/get_queue`; none of 141 music videos and uploads has one in either]
enum ExplicitRules {
    enum Answer: Equatable, Sendable {
        case explicit
        /// YouTube lists the song itself, without the badge.
        case clean
        /// Not settled yet: a music video or an upload, or a song that swears in its title and has
        /// no badge, which some labels leave out.
        case unknown
    }

    /// The answer for `id` in its `music/get_queue` entry, which holds the song asked for and
    /// may hold its other version (the song of a video, or the video of a song).
    static func answer(for id: String, in versions: [Song]) -> Answer {
        guard let asked = versions.first(where: { $0.id == id }) else { return .unknown }
        if asked.isExplicit == true { return .explicit }
        if isMarkedClean(asked.title) { return .clean }
        guard asked.isVideo else { return titleSaysExplicit(asked.title) ? .unknown : .clean }
        let songs = versions.filter { !$0.isVideo }
        if songs.contains(where: { $0.isExplicit == true }) { return .explicit }
        return songs.isEmpty ? .unknown : .clean
    }

    /// The answer a search for `song` gives it.
    static func answer(for song: Song, among found: [Song]) -> Answer {
        if isMarkedClean(song.title) { return .clean }
        let listed = found.filter { !$0.isVideo && !$0.isSoundCloud && !isMarkedClean($0.title) }
        return song.isVideo || song.isSoundCloud ? songVersion(of: song, among: listed) : unbadged(song, among: listed)
    }

    /// A video or an upload takes the badge of its song: the same title, version and artist, at
    /// about the same length. Where songs of just its length are among them, those decide: a video
    /// cut like the radio edit is one.
    private static func songVersion(of video: Song, among listed: [Song]) -> Answer {
        let queries = readings(of: video).map(SongQuery.init).filter(\.isSearchable)
        let same = listed.filter { song in
            queries.contains { matches(song, $0) } || isOfficialVideo(video, of: song)
        }
        let exact = same.filter { song in
            guard let ours = video.duration, let theirs = song.duration else { return false }
            return abs(ours - theirs) <= 3
        }
        let deciding = exact.isEmpty ? same : exact
        // Made and edited for radio, an album is often listed twice under one name. Nothing says
        // which of the two a video plays; one that is the clean one nearly always says so.
        if deciding.contains(where: { $0.isExplicit == true }) { return .explicit }
        return deciding.isEmpty ? .unknown : .clean
    }

    /// A song YouTube lists without the badge though its title swears. Some labels badge only a
    /// later pressing, so a badge on another release of the same song counts for this one. On the
    /// very same release it does not: this is then its clean edition. With no badge anywhere it
    /// stays as YouTube lists it; the title alone is not enough.
    private static func unbadged(_ song: Song, among listed: [Song]) -> Answer {
        guard titleSaysExplicit(song.title) else { return .unknown }
        let query = SongQuery(song)
        guard query.isSearchable, let release = song.album?.title else { return .clean }
        let badged = listed.filter { $0.id != song.id && $0.isExplicit == true && matches($0, query) }
        let isCleanEdition = badged.contains { other in
            other.album.map { SongMatching.comparable($0.title) == SongMatching.comparable(release) } ?? false
        }
        return badged.isEmpty || isCleanEdition ? .clean : .explicit
    }

    private static func matches(_ song: Song, _ query: SongQuery) -> Bool { rank(song, query) != nil }

    private static func rank(_ song: Song, _ query: SongQuery) -> [Int]? {
        guard let url = song.shareURL else { return nil }
        return SongMatching.rank(SongCandidate(title: song.title, artist: song.artistLine, duration: song.duration, url: url), for: query)
    }

    /// The artist's own video of the song, which can run minutes longer than it (a scene before
    /// it, credits after): posted by the very artist YouTube links the song to, under exactly its
    /// name, and never shorter.
    private static func isOfficialVideo(_ video: Song, of song: Song) -> Bool {
        guard video.isVideo, let ours = video.duration, let theirs = song.duration, ours >= theirs,
              !Set(video.artists.compactMap(\.id)).isDisjoint(with: song.artists.compactMap(\.id)) else { return false }
        var query = SongQuery(video)
        query.duration = nil
        guard query.isSearchable, let rank = rank(song, query) else { return false }
        // Title and version both exactly the same.
        return rank[0] == 0 && rank[1] == 0
    }

    /// What to search for to find a video's or an upload's song.
    static func searchText(for song: Song) -> String? {
        let readings = readings(of: song)
        let query = SongQuery(readings.count > 1 ? readings[1] : song)
        return query.isSearchable ? query.searchText : nil
    }

    /// A song as it is credited, and for an upload whose title names the artist, posted by
    /// somebody else, as the title has it: "Artist - Song", or now and then "Song - Artist".
    static func readings(of song: Song) -> [Song] {
        guard song.isVideo || song.isSoundCloud,
              let dash = song.title.range(of: #"\s+[-–—]\s+"#, options: .regularExpression) else { return [song] }
        let before = song.title[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
        let after = song.title[dash.upperBound...].trimmingCharacters(in: .whitespaces)
        // A dash inside brackets separates nothing: "Song (Official Video - Clean Version)".
        guard !before.isEmpty, !after.isEmpty, !before.contains(where: { "([{".contains($0) }) || SongMatching.bracketGroups(before + " x").outside.hasSuffix("x"),
              SongMatching.artist(before) != SongMatching.artist(song.artistLine) else { return [song] }
        func reading(title: String, artist: String) -> Song {
            var named = song
            named.title = title
            named.artistLine = artist
            named.artists = []
            return named
        }
        return [song, reading(title: after, artist: before), reading(title: before, artist: SongMatching.bracketGroups(after).outside)]
    }

    /// The title says it is the version without the words: "(Clean)", "[Radio Edit]", "- Edited",
    /// "(Super Clean Version)". Only in brackets or after a dash: "Clean" is also a song's name.
    static func isMarkedClean(_ title: String) -> Bool {
        let (outside, groups) = SongMatching.bracketGroups(title)
        let tails = outside.replacingOccurrences(of: #"\s+[-–—]\s+"#, with: "\u{1F}", options: .regularExpression)
            .split(separator: "\u{1F}").dropFirst().map(String.init)
        return (groups + tails).contains { part in
            let words = SongMatching.normalized(part)
            return words.range(of: #"\b(clean|cleaned|censored|edited|radio (edit|version|mix)|clean edit|family friendly)\b"#,
                               options: .regularExpression) != nil
                && words.range(of: #"\b(uncensored|not clean|explicit)\b"#, options: .regularExpression) == nil
        }
    }

    /// The last resort, for a video or an upload whose song YouTube does not have: a swear word written out in the
    /// title, or "(Explicit)". Whole words only, and only the ones no clean hit is named after
    /// (there are several called "Bitch").
    static func titleSaysExplicit(_ title: String) -> Bool {
        guard !isMarkedClean(title) else { return false }
        let words = " " + SongMatching.normalized(title) + " "
        if words.range(of: #" (mother)?fuck(s|a|ah|as|az|er|ers|ed|in|ing|boy|boys)? | (bull)?shit(s|ty)? | nigg(a|as|az|ah) | cunts? "#,
                       options: .regularExpression) != nil { return true }
        return SongMatching.bracketGroups(title).groups.contains { group in
            let group = SongMatching.normalized(group)
            return group == "explicit" || group.hasPrefix("explicit ") || group.hasSuffix(" explicit")
        }
    }
}
