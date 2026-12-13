import Foundation
import Testing
@testable import KodaCore

@Suite struct LyricsTests {
    @Test func parsesStampsAndRepeatedLines() {
        let lines = Lyrics.parseLRC("""
        [ar:Someone]
        [00:13.13] Yeah
        [00:27.16] I've been tryna call
        [01:02.50][02:10.00] Chorus
        not a lyric
        """)
        #expect(lines.map(\.text) == ["Yeah", "I've been tryna call", "Chorus", "Chorus"])
        #expect(lines[0].time == 13.13)
        #expect(lines[3].time == 130)
        #expect(lines.map(\.id) == [0, 1, 2, 3])
    }

    @Test func findsTheLineThatHasStarted() {
        let lines = Lyrics.parseLRC("[00:10.00] a\n[00:20.00] b\n[00:30.00] c")
        #expect(Lyrics.index(of: 5, in: lines) == nil)
        #expect(Lyrics.index(of: 10, in: lines) == 0)
        #expect(Lyrics.index(of: 29.9, in: lines) == 1)
        #expect(Lyrics.index(of: 500, in: lines) == 2)
    }
}

@Suite struct WordLyricsTests {
    private func text(_ name: String, _ ext: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Both services return the same Apple-timed lyrics for Blinding Lights, in different shapes.
    private func checkBlindingLights(_ lines: [LyricLine]) throws {
        #expect(lines.count == 35)
        let first = try #require(lines.first)
        #expect(first.text == "I been tryna call")
        #expect(first.words.map(\.text) == ["I", "been", "tryna", "call"])
        #expect(abs(first.words[0].start - 27.395) < 0.001)
        #expect(abs(first.words[0].end - 27.549) < 0.001)
        // "e" and "nough" are two syllables of one word.
        let second = lines[1]
        #expect(second.text == "I've been on my own for long enough")
        #expect(second.words.first { $0.text == "e" }?.spaceAfter == false)
        // Backing vocals stay out of the line and keep their own timing.
        let echoed = try #require(lines.first { !$0.background.isEmpty })
        #expect(echoed.text == "I'm just calling back to let you know")
        #expect(echoed.background.map(\.text) == ["(Back", "to", "let", "you", "know)"])
        #expect(lines.map(\.id) == Array(0..<35))
        #expect(lines.allSatisfy { $0.voice == .lead })
    }

    @Test func readsAppleTTML() throws {
        let lines = try #require(Lyrics.parseTTML(try text("lyrics-ttml", "xml")))
        try checkBlindingLights(lines)
    }

    @Test func readsYouLyPlusJSON() throws {
        let lines = try #require(Lyrics.parseYouLyPlus(try fixture("lyrics-youlyplus")))
        try checkBlindingLights(lines)
    }

    @Test func unwrapsTTMLInsideJSON() throws {
        let ttml = try text("lyrics-ttml", "xml")
        let body = try JSONSerialization.data(withJSONObject: ["ttml": ttml])
        let lyrics = try #require(LyricsClient.decodeWrapped(body))
        #expect(lyrics.quality == 2)
    }

    @Test func readsEnhancedLRC() {
        let lines = Lyrics.parseLRC("[00:10.00]<00:10.00>Hello <00:10.50>world\n[00:20.00]Next")
        #expect(lines[0].text == "Hello world")
        #expect(lines[0].words.map(\.text) == ["Hello", "world"])
        #expect(lines[0].words[0].end == 10.5)
        #expect(lines[0].words[1].end == 20)
        #expect(lines[1].words.isEmpty)
    }

    @Test func alternatesDuetSingers() {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><head><metadata>
        <ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/><ttm:agent type="group" xml:id="v1000"/>
        </metadata></head><body>
        <p begin="1.0" end="2.0" ttm:agent="v1">One</p>
        <p begin="3.0" end="4.0" ttm:agent="v2">Two</p>
        <p begin="5.0" end="6.0" ttm:agent="v1000">All</p>
        </body></tt>
        """
        let lines = Lyrics.parseTTML(ttml)
        #expect(lines?.map(\.voice) == [.lead, .duet, .together])
        #expect(lines?.map(\.text) == ["One", "Two", "All"])
        #expect(lines?.allSatisfy { !$0.isWordTimed } == true)
    }

    @Test func readsTTMLTimes() {
        #expect(Lyrics.ttmlTime("27.395") == 27.395)
        #expect(Lyrics.ttmlTime("2:19.5") == 139.5)
        #expect(Lyrics.ttmlTime("1:00:00") == 3600)
        #expect(Lyrics.ttmlTime("500ms") == 0.5)
        #expect(Lyrics.ttmlTime("12s") == 12)
        #expect(Lyrics.ttmlTime("abc") == nil)
    }
}

@Suite struct LyricsRomanizerTests {
    private func isLatin(_ text: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        return text.unicodeScalars.allSatisfy { $0.isASCII || (0xC0...0x24F).contains($0.value) }
    }

    @Test func latinLyricsNeedNothing() {
        #expect(LyricsRomanizer.romanize("I been tryna call", language: "en") == nil)
        #expect(LyricsRomanizer.romanize("Corazón, ¿dónde estás?", language: "es") == nil)
        #expect(!LyricsRomanizer.needsRomanization(["I been tryna call", "Café"]))
    }

    @Test func otherScriptsComeOutInLatinLetters() {
        #expect(LyricsRomanizer.romanize("привет", language: "ru") == "privet")
        #expect(isLatin(LyricsRomanizer.romanize("사랑해", language: "ko")))
        #expect(isLatin(LyricsRomanizer.romanize("नमस्ते दुनिया", language: "hi")))
        #expect(isLatin(LyricsRomanizer.romanize("我爱你", language: "zh-Hans")))
        #expect(LyricsRomanizer.needsRomanization(["Hello", "사랑해"]))
    }

    /// Kanji read the Japanese way: 君 is "kimi", not the Chinese "jun".
    @Test func japaneseIsReadAsJapanese() throws {
        let romaji = try #require(LyricsRomanizer.romanize("君の名は", language: "ja"))
        #expect(isLatin(romaji))
        #expect(romaji.lowercased().hasPrefix("kimi"))
    }

    @Test func tellsTheLanguageFromAllTheLines() {
        let lines = ["君の名前を呼んだ", "夜空に星が光る", "ずっと一緒にいたい"]
        #expect(LyricsRomanizer.language(of: lines) == "ja")
    }
}

@Suite struct LyricsTimingFallbackTests {
    @Test func zeroStampedProviderRowsArePlainAndNeverFollowTheLastRow() throws {
        // The reported YouLyPlus response has type None and 69 zero-stamped rows, without words.
        let rows = (0..<69).map { ["time": 0, "duration": 0, "text": "Fixture line \($0)", "syllabus": []] as [String: Any] }
        let data = try JSONSerialization.data(withJSONObject: ["type": "None", "lyrics": rows])
        let lines = try #require(Lyrics.parseYouLyPlus(try JSON(data: data)))
        guard case .plain(let text) = Lyrics.synced(lines).normalized else {
            Issue.record("Untimed provider rows must use the plain reader")
            return
        }
        #expect(text.components(separatedBy: "\n").count == 69)
        #expect(text.hasPrefix("Fixture line 0\n"))
        #expect(text.hasSuffix("Fixture line 68"))
        #expect(Lyrics.index(of: 0, in: lines) == nil)
        #expect(Lyrics.index(of: 90, in: lines) == nil)
        #expect(Lyrics.synced(lines).quality == 0)
    }

    @Test func timestampWrappersCannotUpgradePlainTextToSyncedQuality() throws {
        let lrc = "[00:00.00]First fixture line\n[00:00.00]Second fixture line"
        #expect(Lyrics.parseAny(lrc) == .plain("First fixture line\nSecond fixture line"))
        let body = try JSONSerialization.data(withJSONObject: ["syncedLyrics": lrc])
        #expect(LyricsClient.lrclibLyrics(from: try JSON(data: body))?.quality == 0)
        let wrapped = try JSONSerialization.data(withJSONObject: ["ttml": "<tt><body><p begin='0'>First fixture line</p><p begin='0'>Second fixture line</p></body></tt>"])
        #expect(LyricsClient.decodeWrapped(wrapped)?.quality == 0)
    }

    @Test func brokenWordsFallBackToLineTimingWithoutLosingText() throws {
        let lines = Lyrics.parseLRC("[00:10.00]<00:00.00>First <00:00.00>fixture\n[00:20.00]Next fixture")
        let normalized = Lyrics.synced(lines).normalized
        guard case .synced(let usable) = normalized else {
            Issue.record("Valid line timing must survive broken word timing")
            return
        }
        #expect(normalized.quality == 1)
        #expect(usable[0].text == "First fixture")
        #expect(usable[0].words.isEmpty)
        #expect(Lyrics.index(of: 15, in: usable) == 0)
        #expect(Lyrics.index(of: 20, in: usable) == 1)
    }

    @Test func invalidAndUnorderedTimesKeepTextButDisableFollowing() {
        for times in [[0.0, .nan], [-1.0, 10], [20.0, 10], [5.0, 5]] {
            let lines = zip(times.indices, times).map { LyricLine(id: $0, time: $1, text: "Fixture \($0)") }
            #expect(Lyrics.synced(lines).normalized == .plain("Fixture 0\nFixture 1"))
            #expect(Lyrics.index(of: 100, in: lines) == nil)
        }
    }

    @Test func realLineWordAndSimultaneousDuetTimingRemainUsable() {
        let lines = Lyrics.parseLRC("[00:10.00]Lead\n[00:10.00]Duet\n[00:20.00]<00:20.00>Word <00:20.50>timing")
        guard case .synced(let usable) = Lyrics.synced(lines).normalized else {
            Issue.record("Usable timings must remain synced")
            return
        }
        #expect(usable[2].isWordTimed)
        #expect(Lyrics.index(of: 5, in: usable) == nil)
        #expect(Lyrics.index(of: 10, in: usable) == 1)
        #expect(Lyrics.index(of: 21, in: usable) == 2)
        #expect(Lyrics.index(of: .nan, in: usable) == nil)
        let single = [LyricLine(id: 0, time: 0, text: "Fixture", words: [LyricWord(text: "Fixture", start: 0, end: 1)])]
        #expect(Lyrics.index(of: 0, in: single) == 0)
    }
}

@Suite struct LyricsLanguageHintTests {
    @Test func providerEnglishHintWinsOverAmbiguousRefrains() {
        let text = ["Fixture refrain", "Me", "Up"]
        #expect(LyricsRomanizer.language(of: text, hint: "en") == "en")
        let regional = LyricsRomanizer.language(of: text, hint: "en-US")
        #expect(regional.map { Locale.Language(identifier: $0).languageCode?.identifier } == "en")
    }

    @Test func invalidHintsKeepLanguageDetectionAsTheFallback() {
        let text = ["君の名前を呼んだ", "夜空に星が光る", "ずっと一緒にいたい"]
        let detected = LyricsRomanizer.language(of: text)
        for hint in ["", "und", "not_a_language"] {
            #expect(LyricsRomanizer.language(of: text, hint: hint) == detected)
        }
        let hinted = LyricsRomanizer.language(of: text, hint: "ja-JP")
        #expect(hinted.map { Locale.Language(identifier: $0).languageCode?.identifier } == "ja")
    }
}

@Suite struct LyricsTranslationDisplayTests {
    @Test func unchangedEnglishLinesAreNotRepeatedBesideActualTranslations() {
        let lines = [LyricLine(id: 0, time: 0, text: "A fixture line"),
                     LyricLine(id: 1, time: 10, text: "テスト"),
                     LyricLine(id: 2, time: 20, text: "Another fixture")]
        let extras = Lyrics.translationExtras([0: "A fixture line", 1: "Test", 2: "ANOTHER fixture!"], for: lines)
        #expect(extras == [1: "Test"])
    }

    @Test func cosmeticChangesDoNotCreateDuplicateSubtitles() {
        let lines = [LyricLine(id: 0, time: 0, text: "We’re testing"),
                     LyricLine(id: 1, time: 10, text: "Ｆｉｘｔｕｒｅ １２"),
                     LyricLine(id: 2, time: 20, text: "Café")]
        let extras = Lyrics.translationExtras([0: "  We're testing.\n", 1: "fixture12", 2: "Cafe"], for: lines)
        // Accents can change a word's meaning; don't hide a different translation by stripping them.
        #expect(extras == [2: "Cafe"])
    }

    @Test func emptyAndUnmatchedTranslationsAreDiscarded() {
        let lines = [LyricLine(id: 7, time: 0, text: "テスト"), LyricLine(id: 8, time: 1, text: "♪")]
        #expect(Lyrics.translationExtras([7: "  ", 8: "Music", 99: "Unknown line"], for: lines).isEmpty)
        #expect(Lyrics.translationExtras([7: "  Test  "], for: lines) == [7: "Test"])
    }
}
