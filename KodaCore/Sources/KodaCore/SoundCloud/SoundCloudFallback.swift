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

    private static func words(_ text: String, ignoringDecorations: Bool = false) -> Set<String> {
        let decoration: Set<String> = ["official", "audio", "video", "lyrics", "lyric", "visualizer", "visualiser", "hd", "hq", "4k", "pv", "mv"]
        let text = ignoringDecorations ? text.replacingOccurrences(of: #"(?i)\b(?:official\s+)?music\s+video\b"#, with: "", options: .regularExpression) : text
        return Set(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map { $0 == "remastered" ? "remaster" : String($0) }
            .filter { !ignoringDecorations || !decoration.contains($0) })
    }

    /// A credited artist in an "Artist - Title" video label can differ from its uploader.
    /// Japanese labels quote the title instead ("[MV] Artist「Title」"), and some leave out the spaces.
    /// `loosely` reads the artist after the title too.
    private static func title(_ text: String, artist: Set<String>, loosely: Bool = false) -> (String, Bool) {
        let text = withoutFeatures(text).replacingOccurrences(of: " – ", with: " - ").replacingOccurrences(of: " — ", with: " - ")
            .replacingOccurrences(of: "｢", with: "「").replacingOccurrences(of: "｣", with: "」")
        func names(_ label: String) -> Bool { words(label) == artist || words(label, ignoringDecorations: true) == artist }
        for separator in [" - ", "「", "『", " / ", "／", " : ", "-", "/"] {
            guard let found = text.range(of: separator) else { continue }
            let rest = String(text[found.upperBound...])
            if !words(rest).isEmpty, names(String(text[..<found.lowerBound])) { return (rest, true) }
        }
        // "Title - Artist", and "Title / Artist" as Japanese uploads put it.
        for separator in loosely ? [" - ", " / ", "／"] : [] {
            guard let found = text.range(of: separator, options: .backwards) else { continue }
            let rest = String(text[..<found.lowerBound])
            if !words(rest).isEmpty, names(String(text[found.upperBound...])) { return (rest, true) }
        }
        return (text, false)
    }

    /// YouTube Music writes a title in another script twice, as itself and in Latin letters
    /// ("夜の歌 - Yoru No Uta"). Other catalogues and uploads use either one, so each half names the
    /// song too. Not when the Latin half says which version it is rather than what it is called.
    private static func halves(_ title: String) -> [String] {
        func scripts(_ text: String) -> (latin: Bool, other: Bool) {
            let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
            // U+024F ends the accented Latin letters; U+1E00 to U+1EFF holds the rest.
            let latin = letters.filter { $0.value <= 0x24F || (0x1E00...0x1EFF).contains($0.value) }
            return (!latin.isEmpty, latin.count < letters.count)
        }
        guard let dash = title.range(of: " - ") ?? title.range(of: " / ") else { return [] }
        let first = String(title[..<dash.lowerBound]), second = String(title[dash.upperBound...])
        let qualifiers: Set<String> = ["version", "ver", "english", "japanese", "korean", "chinese", "part", "pt"]
        guard scripts(first).other, scripts(second).latin, !scripts(second).other,
              words(second).isDisjoint(with: qualifiers), !words(second).subtracting(versions).isEmpty else { return [] }
        return [first, second]
    }

    /// Version markers survive normalization. A music video must not turn into a remix,
    /// clean edit, extended intro, pitch change or another recording of the same name.
    private static let versions: Set<String> = ["live", "remix", "mix", "cover", "instrumental", "karaoke", "sped", "speed", "slowed", "reverb", "nightcore", "acoustic", "edit", "remaster", "extended", "intro", "outro", "demo", "pitch", "clean", "8d", "boosted",
                                               "short", "teaser", "trailer", "preview", "digest", "medley", "mashup", "bootleg", "daycore", "concert", "tour", "choreography",
                                               "practice", "making", "piano", "orgel", "parody", "fandub", "reaction", "mmd", "acapella", "vocals", "ライブ", "カラオケ", "カバー", "メドレー", "ピアノ", "ティザー"]

    /// An album's own mix of a song, under the names it goes by: "(Album-mix)", or the album's
    /// ("(Cosmic Explorer-mix)"). Both come out as "mix", or as nothing for the song as it was
    /// first released. Nil when the title names no such mix; a remix is somebody else's.
    private static func albumMix(_ title: String, album: AlbumRef?, as replacement: String) -> String? {
        let own = words(album?.title ?? "").union(["album", "original"])
        var result = title, found = false
        for pattern in [#"[\(\[（][^\(\)\[\]（）]*[\)\]）]"#, #"\s-\s?album[\s-]mix-?"#] {
            var from = result.startIndex
            while let group = result.range(of: pattern, options: [.regularExpression, .caseInsensitive], range: from..<result.endIndex) {
                let named = words(String(result[group]))
                guard named.contains("mix"), named.count > 1, named.subtracting(["mix"]).isSubset(of: own) else { from = group.upperBound; continue }
                let offset = result.distance(from: result.startIndex, to: group.lowerBound)
                result.replaceSubrange(group, with: replacement)
                from = result.index(result.startIndex, offsetBy: offset + replacement.count)
                found = true
            }
        }
        return found ? result.trimmingCharacters(in: .whitespaces) : nil
    }

    /// The song an album made its own mix of, as it was first released.
    static func released(_ song: Song) -> Song? {
        guard let title = albumMix(song.title, album: song.album, as: "") else { return nil }
        var song = song
        song.title = title
        return song
    }

    /// The title without the album an upload names beside it: "Album - Title", "Album / Title",
    /// "Title (Album Album)". Nil when it names none.
    private static func withoutAlbum(_ label: String, _ album: AlbumRef?) -> String? {
        let name = words(album?.title ?? "")
        guard !name.isEmpty else { return nil }
        for separator in [" - ", " / ", "／"] {
            if let found = label.range(of: separator), words(String(label[..<found.lowerBound])) == name { return String(label[found.upperBound...]) }
        }
        if let group = label.range(of: #"[\(\[（][^\(\)\[\]（）]*[\)\]）]"#, options: .regularExpression) {
            let named = words(String(label[group]))
            if name.isSubset(of: named), named.subtracting(name).isSubset(of: ["album", "from"]) { return label.replacingCharacters(in: group, with: "") }
        }
        return nil
    }

    static func fallbackQueries(for song: Song) -> [String] {
        let artist = artistName(song.artistLine)
        let cleanTitle = title(song.title, artist: words(artist)).0
        var seen = Set<String>()
        // Uploads named in Latin letters alone don't come up for the title in both scripts.
        let second = halves(cleanTitle).last.map { "\(artist) \($0)" } ?? "\(song.artistLine) \(song.title)"
        return ["\(artist) \(cleanTitle)", second].map {
            $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Uploads are named in one script or the other, and seldom with the album's own mix, so a title
    /// in two scripts is asked for in each: Latin letters first, as most uploads have them.
    static func uploadQueries(for song: Song) -> [String] { queries(for: released(song) ?? song) }

    /// The few uploads that do name an album's own mix only turn up when asked for by it.
    static func albumMixQuery(for song: Song) -> String? { released(song) == nil ? nil : queries(for: song).first }

    /// Asks for a song by its release too: "Artist Title 2006 Album". The one way to a song named
    /// after its artist, where "Perfume Perfume" brings anything but, and to uploads that few have
    /// played. Nil for a song without an album.
    static func releaseQuery(for song: Song, year: Int?) -> String? {
        guard let year, let album = song.album?.title, let query = uploadQueries(for: song).first else { return nil }
        // Only the words that add something, and no punctuation: "-Best-" asks for uploads without the word.
        let asked = words(query)
        let rest = album.split { !$0.isLetter && !$0.isNumber }.filter { !words(String($0)).isSubset(of: asked) }
        return ([query, String(year)] + rest.map(String.init)).joined(separator: " ")
    }

    private static func queries(for song: Song) -> [String] {
        let artist = artistName(song.artistLine)
        let title = title(song.title, artist: words(artist)).0
        let names = halves(title)
        return (names.isEmpty ? [title] : names.reversed()).map {
            "\(artist) \($0)".split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }

    /// Other uploads of a YouTube song: also read as "Perfume 宝石の雨" and "Edge - Perfume", as
    /// long as the rest is the title and no more.
    static func uploadMatches(original: Song, candidate: Song) -> Bool {
        !candidate.isSoundCloud && (sameRecording(original, candidate) || sameRecording(original, candidate, exactly: true, loosely: true))
    }

    /// Released under the artist's name, rather than a cover or tribute that credits them.
    static func isByArtist(_ candidate: Song, of original: Song) -> Bool {
        isArtist(candidate.artistLine, words(artistName(original.artistLine)))
    }

    /// How far a fan's upload can be taken at its word, best first: names and lengths alone let
    /// some covers and concert recordings through. When the audio of Perfume's uploads was compared
    /// (December 2026), those filed under their album were the album's recording. The few that
    /// weren't were among the rest, where YouTube's order did better than the closest length.
    enum UploadLabel {
        case album, plain, annotated
        /// A "music video" that isn't the artist's: concert footage as often as not.
        case video
    }

    static func label(of candidate: Song, original: Song) -> UploadLabel {
        if let release = withoutRelease(candidate.title, original) { return release.isAlbum ? .album : .plain }
        let artist = words(artistName(original.artistLine))
        let (label, credited) = title(candidate.title, artist: artist, loosely: true)
        if candidate.title.range(of: #"(?i)\b(?:mv|pv|m/v|music\s+video|official)\b"#, options: .regularExpression) != nil { return .video }
        if credited, withoutAlbum(label, original.album) != nil { return .album }
        return credited && withoutSubtitleNote(candidate.title) == nil ? .plain : .annotated
    }

    /// The title without the release a careful uploader ends it with: "Yoru 夜 2003 (Complete Best)",
    /// "Yoru 夜 2003 (Complete Album)", "Yoru 夜 2003 (Music Single)". Nil when it ends any other
    /// way ("(Live Concert)", "(DVD-Audio)").
    private static func withoutRelease(_ text: String, _ original: Song) -> (title: String, isAlbum: Bool)? {
        guard let end = text.range(of: #"\s(?:19|20)\d\d\s*\([^\(\)]+\)\s*$"#, options: .regularExpression),
              let bracket = text.range(of: #"\([^\(\)]+\)"#, options: .regularExpression, range: end) else { return nil }
        let named = words(String(text[bracket])), album = words(original.album?.title ?? "").subtracting(words(artistName(original.artistLine)))
        let isSingle = named == ["music", "single"] || named == ["single"]
        let isAlbum = named == ["album"] || named == ["complete", "album"] || named == ["full", "album"]
        guard isSingle || isAlbum || !album.isEmpty && named == album else { return nil }
        return (String(text[..<end.lowerBound]), !isSingle)
    }

    /// "Edge「Edge」": a title followed by itself in quotes.
    private static func quotesItself(_ label: String) -> Bool {
        guard let quote = label.range(of: "「") else { return false }
        let name = words(String(label[..<quote.lowerBound]))
        return !name.isEmpty && name == words(String(label[quote.upperBound...]))
    }

    /// Without the brackets that say a video has its words on screen, which isn't a version of the
    /// song. Nil when there are none.
    private static func withoutSubtitleNote(_ text: String) -> String? {
        var result = text, found = false, from = text.startIndex
        while let group = result.range(of: #"[\(\[（][^\(\)\[\]（）]*[\)\]）]"#, options: .regularExpression, range: from..<result.endIndex) {
            let inside = String(result[group]), named = words(inside)
            let isNote = inside.contains("字幕") || inside.contains("자막") || !named.isDisjoint(with: ["sub", "subs", "subtitled", "subtitles", "lyrics"])
            guard isNote, named.isDisjoint(with: versions) else { from = group.upperBound; continue }
            let offset = result.distance(from: result.startIndex, to: group.lowerBound)
            result.removeSubrange(group)
            from = result.index(result.startIndex, offsetBy: offset)
            found = true
        }
        return found ? result.trimmingCharacters(in: .whitespaces) : nil
    }

    static func fallbackTextMatches(original: Song, candidate: Song) -> Bool {
        guard !candidate.isSoundCloud else { return false }
        return sameRecording(original, candidate)
    }

    /// The other way round, a SoundCloud upload of a YouTube song, is held to the same rules and
    /// must also be on the artist's own account: search is full of edits and re-uploads.
    static func artistUploadMatches(original: Song, candidate: Song, uploader: String) -> Bool {
        let account = words(artistName(uploader))
        return candidate.isSoundCloud && !account.isEmpty
            && account.isSubset(of: words(artistName(original.artistLine)))
            && sameRecording(original, candidate)
            && fallbackDurationMatches(original: original.duration, candidate: candidate.duration)
    }

    /// Every name a credited artist goes by has to be among the song's own: "Perfume Genius" is
    /// not Perfume, while "Baby Keem" does stand for "Baby Keem & Kendrick Lamar".
    private static func isArtist(_ line: String, _ artist: Set<String>) -> Bool {
        let extra: Set<String> = ["official", "vevo", "channel", "music", "the"]
        let names = artistName(line).components(separatedBy: CharacterSet(charactersIn: ",&、・/×")).map { words($0).subtracting(extra.subtracting(artist)) }
        let credited = names.filter { !$0.isEmpty && $0.isSubset(of: artist) }.reduce(into: Set<String>()) { $0.formUnion($1) }
        return Double(credited.count) / Double(artist.count) >= 0.7 || !credited.isEmpty && credited == names.first
    }

    /// `exactly` leaves no room for a stray word: used where the length can't tell versions apart.
    /// `loosely` lets the artist's name follow the title, or stand before it with only a space between.
    private static func sameRecording(_ original: Song, _ candidate: Song, exactly: Bool = false, loosely: Bool = false) -> Bool {
        let artist = words(artistName(original.artistLine))
        let first = title(original.title, artist: artist).0
        let source = albumMix(first, album: original.album, as: "(mix)") ?? first
        let release = loosely ? withoutRelease(candidate.title, original)?.title : nil
        var (label, credited) = title(release ?? withoutSubtitleNote(candidate.title) ?? candidate.title, artist: artist, loosely: loosely)
        // The artist's own channel does that too, and nobody doubts whose song it is.
        if !credited, loosely || words(artistName(candidate.artistLine)) == artist,
           let name = label.range(of: artistName(original.artistLine), options: [.caseInsensitive, .anchored]),
           label[name.upperBound...].first?.isWhitespace == true, !words(String(label[name.upperBound...]), ignoringDecorations: true).isEmpty {
            label = String(label[name.upperBound...])
            credited = true
        }
        label = albumMix(label, album: original.album, as: "(mix)") ?? label
        if credited, let track = withoutAlbum(label, original.album) {
            // Filed under the album, it is the album's mix of the song whether it says so or not.
            label = source != first && !words(track).contains("mix") ? track + " (mix)" : track
        }
        let sourceTitle = words(source, ignoringDecorations: true)
        let candidateTitle = words(label, ignoringDecorations: true)
        // A fan channel named after the artist leaves the name out of its titles; one with the
        // song's name in both scripts, or twice where it has one ("Edge「Edge」"), and its release
        // can only be that song.
        let twice = halves(source).isEmpty ? quotesItself(label) && sourceTitle == candidateTitle
            : halves(source).reduce(into: Set()) { $0.formUnion(words($1, ignoringDecorations: true)) } == candidateTitle
        let namedTwice = release != nil && artist.isSubset(of: words(candidate.artistLine)) && twice
        guard !sourceTitle.isEmpty, !artist.isEmpty, !candidateTitle.isEmpty,
              // Read from the whole title: a marker is often on only one of its two halves.
              sourceTitle.intersection(versions) == candidateTitle.intersection(versions),
              namedTwice || credited || isArtist(candidate.artistLine, artist) else { return false }
        if namedTwice { return true }
        let marks = sourceTitle.intersection(versions)
        func same(_ a: Set<String>, _ b: Set<String>) -> Bool {
            a == b || !exactly && Double(a.intersection(b).count) / Double(a.union(b).count) >= 0.85
        }
        /// A name's words, and its letters in a row: "Houseki no Ame" is also written "Housekino Ame".
        func reads(_ a: String, _ b: String) -> Bool {
            func letters(_ text: String) -> String {
                let kept = words(text, ignoringDecorations: true).subtracting(versions)
                return text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    .split { !$0.isLetter && !$0.isNumber }.map(String.init).filter(kept.contains).joined()
            }
            let written = letters(a)
            return same(words(a, ignoringDecorations: true).union(marks), words(b, ignoringDecorations: true).union(marks))
                || written.count >= 4 && written == letters(b)
        }
        let names = [source] + halves(source)
        if ([label] + halves(label)).contains(where: { name in names.contains { reads($0, name) } }) { return true }
        // "夜の歌 (Yoru no Uta)": both have to be the song's names, as a bracket mostly says which version it is.
        guard names.count > 1, let group = label.range(of: #"[\(\[（][^\(\)\[\]（）]*[\)\]）]"#, options: .regularExpression) else { return false }
        return [String(label[group]), label.replacingCharacters(in: group, with: " ")].allSatisfy { part in names.dropFirst().contains { reads($0, part) } }
    }

    /// The song itself, but not in the album's mix or cut: text alone, as the length won't match.
    static func isReleasedVersion(of original: Song, _ candidate: Song) -> Bool {
        !candidate.isSoundCloud && sameRecording(released(original) ?? original, candidate, exactly: true)
    }

    /// Uploads made from the album often end on a few seconds of picture: 5 or 6 for the two
    /// channels that have most of Perfume's.
    static func uploadDurationMatches(original: TimeInterval?, candidate: TimeInterval?) -> Bool {
        if fallbackDurationMatches(original: original, candidate: candidate) { return true }
        guard let a = original, let b = candidate, a > 0 else { return false }
        return (0...6.5).contains(b - a)
    }

    /// How far a single's or a music video's length may be from the album's. Perfume's run from a
    /// quarter shorter to 39% longer; their "short ver." and dance clips are under 60%.
    static func versionDurationMatches(original: TimeInterval?, candidate: TimeInterval?) -> Bool {
        guard let a = original, let b = candidate, a.isFinite, b.isFinite, a > 0, b > 0 else { return false }
        return (0.65...1.4).contains(b / a)
    }

    /// The uploader's own title names no version the song itself doesn't.
    static func namesNoOtherVersion(_ title: String?, than original: Song) -> Bool {
        words(title ?? "").intersection(versions).isSubset(of: words(original.title))
    }

    static func fallbackDurationMatches(original: TimeInterval?, candidate: TimeInterval?) -> Bool {
        guard let a = original, let b = candidate, a.isFinite, b.isFinite, a > 0, b > 0 else { return false }
        return abs(a - b) <= max(4, a * 0.03)
    }
}

/// Read-only discovery, bounded to two query forms, Songs/All, and six plausible streams.
/// Text is checked before resolving a URL; the resolved duration is checked before playback.
/// Serves SoundCloud songs; `OtherUpload` looks for YouTube's own.
enum SoundCloudFallback {
    private static func diagnose(_ message: @autoclosure () -> String) {
        guard ProcessInfo.processInfo.environment["KODA_FALLBACK_DIAGNOSTICS"] == "1" else { return }
        AutoMixLog.note("SoundCloud fallback: " + message())
    }

    static func resolve(original: Song,
                        search: @Sendable (String, SearchFilter) async throws -> SearchResults,
                        stream: @Sendable (String) async throws -> ResolvedStream) async throws -> ResolvedStream {
        var resolved = try await find(original: original, search: search, stream: stream)
        // The queue, cache, Likes, artwork and share link keep SoundCloud identity.
        resolved.videoId = original.id
        return resolved
    }

    /// The matching upload's stream, under that upload's own id.
    static func find(original: Song,
                     search: @Sendable (String, SearchFilter) async throws -> SearchResults,
                     stream: @Sendable (String) async throws -> ResolvedStream) async throws -> ResolvedStream {
        var attempted = Set<String>()
        for query in SoundCloudRules.fallbackQueries(for: original) {
            for filter in [SearchFilter.songs, .all] {
                try Task.checkCancellation()
                let found = try await search(query, filter)
                diagnose("\(original.id) \(filter.rawValue) results songs=\(found.songs.count) videos=\(found.videos.count) topSongs=\(found.topSongs.count)")
                let top: [Song] = if case .song(let song) = found.top { [song] } else { [] }
                for candidate in top + found.topSongs + found.songs + found.videos {
                    try Task.checkCancellation()
                    let matches = SoundCloudRules.fallbackTextMatches(original: original, candidate: candidate)
                    diagnose("candidate \(candidate.id): \(candidate.title) / \(candidate.artistLine); duration=\(candidate.duration ?? -1); text=\(matches)")
                    guard matches else { continue }
                    if let duration = candidate.duration,
                       !SoundCloudRules.fallbackDurationMatches(original: original.duration, candidate: duration) { continue }
                    guard attempted.count < 6 else { throw SoundCloudError.noMatch }
                    guard attempted.insert(candidate.id).inserted else { continue }
                    do {
                        let resolved = try await stream(candidate.id)
                        try Task.checkCancellation()
                        diagnose("resolved \(candidate.id) duration=\(resolved.duration ?? -1), source=\(original.duration ?? -1)")
                        guard SoundCloudRules.fallbackDurationMatches(original: original.duration, candidate: resolved.duration ?? candidate.duration) else { continue }
                        return resolved
                    } catch is CancellationError { throw CancellationError() }
                    catch MusicError.unplayable { continue }
                    catch MusicError.ageRestricted, MusicError.accountAudioUnavailable { continue }
                }
            }
        }
        throw SoundCloudError.noMatch
    }
}
