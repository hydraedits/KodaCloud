import AVFoundation
import Foundation
import Testing
@testable import KodaCore

@MainActor
@Suite(.serialized)
struct QueuePreparationTests {
    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000 * 30)!
        samples.frameLength = samples.frameCapacity
        samples.floatChannelData![0].update(repeating: 0, count: Int(samples.frameLength))
        try file.write(from: samples)
        return url
    }

    private func waitFor(timeout: Duration = .seconds(5), _ condition: () -> Bool,
                         sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            if ContinuousClock.now >= deadline {
                Issue.record("Player condition timed out after \(timeout)", sourceLocation: sourceLocation)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func player() -> Player {
        let player = Player(music: YouTubeMusic(defaultsSuite: "koda.queue-tests"))
        player.autoplay = false
        player.lowDataMode = { false }
        player.isMuted = true
        player.transitions = .crossfade
        return player
    }

    private var songs: [Song] {
        (1...6).map { Song(id: "sc:\($0)", title: "Fixture \($0)", artistLine: "Silent") }
    }

    private func stream(_ song: Song, _ url: URL) -> ResolvedStream {
        ResolvedStream(videoId: song.id, url: url, userAgent: "test", itag: 0, duration: 30, expiresAt: nil)
    }

    @Test func timedJump() async throws {
        let url = try fixture()
        let p = player()
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        var calls = [String]()
        p.externalStream = { song, _ in
            calls.append(song.id)
            try await Task.sleep(for: .milliseconds(500))
            return stream(song, url)
        }
        var started = ""
        var began = ContinuousClock.now
        p.onItemStarted = {
            began = .now
            started = $0.song.id
        }
        p.play(songs)
        // The first audio session competes for the main actor with the other
        // suites at process startup. Measure each skip only after preparation.
        try await waitFor(timeout: .seconds(30)) { started == "sc:1" }
        try await waitFor { p.loadedItemCount >= 2 }
        try await waitFor { p.preparedCount == 3 }
        #expect(Set(calls) == Set(["sc:1", "sc:2", "sc:3", "sc:4"]))
        let t = ContinuousClock.now
        p.jump(to: p.upcoming[1].id)
        try await waitFor { started == "sc:3" }
        print("Jump to prepared track", t.duration(to: began))
        let t2 = ContinuousClock.now
        p.next()
        try await waitFor { started == "sc:4" }
        print("Skip to prepared track", t2.duration(to: began))
        #expect(calls.count == Set(calls).count)
    }

    @Test(arguments: [true, false])
    func immediateTripleSkipEndsOnFinalSelection(crossfade: Bool) async throws {
        let url = try fixture()
        let p = player()
        p.transitions = crossfade ? .crossfade : .off
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        var calls: [String] = []
        var starts: [String] = []
        p.onItemStarted = { starts.append($0.song.id) }
        p.externalStream = { song, _ in
            calls.append(song.id)
            return stream(song, url)
        }
        p.play(Array(songs.prefix(4)))
        try await waitFor { p.preparedCount == 3 }
        p.next()
        p.next()
        p.next()
        try await waitFor { starts.last == "sc:4" }
        #expect(p.current?.id == "sc:4")
        #expect(calls.count == 4)
        #expect(starts == starts.sorted())
        #expect(starts.filter { $0 == "sc:4" }.count == 1)
    }

    @Test(arguments: [true, false])
    func pausedNextStartsImmediatelyAndRapidTapsOnlyLoadFinalTarget(crossfade: Bool) async throws {
        let url = try fixture()
        let p = player()
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        p.transitions = crossfade ? .crossfade : .off
        p.lowDataMode = { true } // Only the first skip is prepared.
        var calls: [String] = []
        var starts: [String] = []
        p.onItemStarted = { starts.append($0.song.id) }
        p.externalStream = { song, _ in
            calls.append(song.id)
            return stream(song, url)
        }
        p.play(songs)
        try await waitFor { starts == ["sc:1"] && p.loadedItemCount == 2 }
        p.pause()
        p.next()
        #expect(p.wantsToPlay && !p.isSkippingRapidly && p.defersArtworkEffects)
        #expect(p.current == songs[1])
        for index in 2...5 {
            p.next()
            #expect(p.current == songs[index])
            #expect(p.isSkippingRapidly)
            #expect(p.timeAnchor.rate == 0)
        }
        try await waitFor { starts.last == "sc:6" }
        #expect(!p.isSkippingRapidly)
        try await waitFor { !p.defersArtworkEffects }
        #expect(calls == ["sc:1", "sc:2", "sc:6"])
        #expect(starts.filter { $0 == "sc:6" }.count == 1)
        #expect(p.wantsToPlay)
    }

    @Test func pauseOrReplacementCancelsDelayedSkipEvenWithDuplicateSongs() async throws {
        let url = try fixture()
        let p = player()
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        p.externalStream = { song, _ in stream(song, url) }
        p.play(Array(repeating: songs[0], count: 6))
        let target = p.upcoming[2].id
        p.next()
        p.next()
        p.next()
        #expect(p.queue.current?.id == target)
        p.pause()
        try await Task.sleep(for: .milliseconds(260))
        #expect(!p.wantsToPlay && !p.isSkippingRapidly && p.canSeek)
        #expect(p.queue.current?.id == target)
        p.resume()
        try await waitFor { p.phase == .ready && p.timeAnchor.rate > 0 }
        p.next()
        p.next()
        p.play([songs[5]])
        try await waitFor { p.phase == .ready }
        try await Task.sleep(for: .milliseconds(260))
        #expect(!p.isSkippingRapidly && p.current == songs[5])
    }

    @Test func ageDenialAdvancesOnceOrExplainsAtEnd() async throws {
        let url = try fixture()
        let p = player()
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        p.externalStream = { song, _ in
            if song.id == "sc:1" { throw StreamResolver.ageError }
            return stream(song, url)
        }
        p.play(Array(songs.prefix(2)))
        try await waitFor { p.current?.id == "sc:2" && p.phase == .ready }
        #expect(p.wantsToPlay)
        p.play([songs[0]])
        try await waitFor { p.phase == .failed(StreamResolver.ageMessage) }
        #expect(!p.wantsToPlay)
    }

    @Test func repeatAndShuffleFollowQueueOrder() {
        var q = PlayQueue()
        q.replace(with: songs, startAt: 4)
        #expect(q.preparationWindow(limit: 3, excluding: []) == [q.items[5]])
        q.repeatMode = .all
        #expect(q.preparationWindow(limit: 3, excluding: [q.items[5].id]) == Array(q.items.prefix(3)))
        q.repeatMode = .one
        #expect(q.preparationWindow(limit: 3, excluding: []) == [q.items[4], q.items[5], q.items[0]])
        #expect(q.preparationWindow(limit: 1, excluding: [], automatic: false) == [q.items[5]])
        q.repeatMode = .off
        q.setShuffle(true)
        #expect(q.preparationWindow(limit: 3, excluding: []) == Array(q.upcoming.prefix(3)))
        q.replace(with: [songs[0]])
        q.repeatMode = .all
        #expect(q.preparationWindow(limit: 3, excluding: []) == q.items)
    }

    @Test func openingReadIsBoundedEvenForRequestsToEndOfFile() {
        let size: Int64 = 4_000_000
        let cap = CachingLoader.openingBytes
        #expect(CachingLoader.speculativeRange(0..<size, length: size) == 0..<cap)
        #expect(CachingLoader.speculativeRange(512..<size, length: size) == 512..<cap)
        #expect(CachingLoader.speculativeRange(cap..<size, length: size) == nil)
        #expect(CachingLoader.speculativeRange((size - 128)..<size, length: size) == (size - 128)..<size)
    }

    @Test func shortLivedLinksAndQuality() async throws {
        let now = Date()
        let slot = QueuePreparation(quality: .high) { throw CancellationError() }
        var result = stream(songs[0], URL(fileURLWithPath: "/unused"))
        result.expiresAt = now.addingTimeInterval(240)
        slot.stream = result
        #expect(slot.reusable(at: now, quality: .high))
        #expect(!slot.reusable(at: now.addingTimeInterval(221), quality: .high))
        #expect(!slot.reusable(at: now, quality: .dataSaver))
    }

    @Test func nextSharesPendingLookupAndCancelsRemovedSongs() async throws {
        let url = try fixture()
        let p = player()
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        var calls: [String] = []
        var cancelled = Set<String>()
        var started = ""
        p.onItemStarted = { started = $0.song.id }
        p.externalStream = { song, _ in
            calls.append(song.id)
            if song.id != "sc:1" {
                do { try await Task.sleep(for: .milliseconds(song.id == "sc:2" ? 300 : 3000)) }
                catch { cancelled.insert(song.id); throw error }
            }
            return stream(song, url)
        }
        p.play(Array(songs.prefix(4)))
        try await waitFor { calls.count >= 4 }
        p.next()
        p.clearUpcoming()
        try await waitFor { started == "sc:2" && cancelled.count == 2 }
        #expect(cancelled == ["sc:3", "sc:4"])
        #expect(calls.count == 4)
        #expect(p.preparedCount == 0)
    }

    @Test(arguments: [true, false])
    func reorderingReusesItemsAndRespectsNewOrder(crossfade: Bool) async throws {
        let url = try fixture()
        let p = player()
        p.transitions = crossfade ? .crossfade : .off
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        var calls: [String] = []
        var started: [String] = []
        p.onItemStarted = { started.append($0.song.id) }
        p.externalStream = { song, _ in
            calls.append(song.id)
            return stream(song, url)
        }
        p.play(Array(songs.prefix(4)))
        try await waitFor { p.preparedCount == 3 }
        p.moveUpcoming(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        p.next()
        try await waitFor { started.last == "sc:4" }
        p.next()
        try await waitFor { started.last == "sc:2" }
        #expect(started == ["sc:1", "sc:4", "sc:2"])
        #expect(calls.count == 4)
    }

    @Test func transientFailureRetriesOnceAndNoMatchSkipsOnNaturalEnd() async throws {
        let url = try fixture()
        let p = player()
        p.transitions = .off
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        var calls: [String: Int] = [:]
        var started: [String] = []
        p.onItemStarted = { started.append($0.song.id) }
        p.externalStream = { song, _ in
            calls[song.id, default: 0] += 1
            if song.id == "sc:2" { throw SoundCloudError.noMatch }
            if song.id == "sc:3", calls[song.id] == 1 { throw URLError(.timedOut) }
            return stream(song, url)
        }
        p.play(Array(songs.prefix(3)))
        try await waitFor { p.loadedItemCount == 2 }
        #expect(p.unavailableUpcoming == [p.upcoming[0].id])
        p.seek(to: 29)
        try await waitFor { started.last == "sc:3" }
        #expect(started == ["sc:1", "sc:3"])
        #expect(calls == ["sc:1": 1, "sc:2": 1, "sc:3": 2])
        #expect(p.unavailableUpcoming.isEmpty)
    }

    @Test func lowDataModeAndClientChangeDiscardOldLink() async throws {
        let url = try fixture()
        let p = player()
        p.lowDataMode = { true }
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        var calls: [String] = []
        p.externalStream = { song, quality in
            #expect(quality == .dataSaver)
            calls.append(song.id)
            return stream(song, url)
        }
        p.play(songs)
        try await waitFor { p.preparedCount == 1 }
        p.resetQueuePreparation()
        try await waitFor { p.preparedCount == 1 }
        #expect(calls == ["sc:1", "sc:2", "sc:2"])
    }

    @Test func cellularStartAndReadsAreBounded() {
        let end: Int64 = 4_000_000
        #expect(CachingLoader.playbackRange(0..<end) == 0..<65_536)
        #expect(CachingLoader.playbackRange(65_536..<end) == 65_536..<589_824)
        #expect(CachingLoader.playbackRange(65_536..<70_000) == 65_536..<70_000)
    }

    @Test func artworkFollowsPreparedOccurrences() async throws {
        let url = try fixture()
        let p = player()
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        var tracks = songs
        for index in tracks.indices {
            tracks[index].artwork = Artwork(url: URL(string: "https://example.org/\(index).jpg")!)
        }
        var covers = Set<URL>()
        p.prepareArtwork = { covers.insert($0) }
        p.externalStream = { song, _ in stream(song, url) }
        p.play(tracks)
        try await waitFor { covers.count == 3 && p.preparedCount == 3 }
        #expect(covers == Set(tracks[1...3].compactMap { $0.artwork?.url(pixels: 320) }))
        p.next()
        try await waitFor { covers.count == 4 }
        #expect(covers.contains(tracks[4].artwork!.url(pixels: 320)))
    }

    @Test func repeatedMediaFailureDoesNotSkipSelection() async throws {
        let url = try fixture()
        let p = player()
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        var calls = 0
        p.externalStream = { song, _ in
            calls += 1
            return stream(song, calls <= 2 ? url.appendingPathExtension("missing") : url)
        }
        p.play(Array(songs.prefix(2)))
        try await waitFor {
            if case .failed = p.phase { return true }
            return false
        }
        #expect(p.current?.id == "sc:1")
        #expect(calls == 2)
        #expect(!p.wantsToPlay)
        p.resume()
        try await waitFor { p.phase == .ready && p.timeAnchor.rate > 0 }
        #expect(p.current?.id == "sc:1")
    }

    @Test func clockAndHistoryWaitForRealProgressOnSelectionAndSkip() async throws {
        let url = try fixture()
        let p = player()
        defer { p.stop(); try? FileManager.default.removeItem(at: url) }
        var starts: [String] = []
        p.onItemStarted = { [weak p] item in
            starts.append(item.song.id)
            #expect((p?.timeAnchor.position ?? 0) > 0)
            #expect(p?.isBuffering == false)
        }
        p.externalStream = { song, _ in stream(song, url) }
        p.play(Array(songs.prefix(2)))
        #expect(p.timeAnchor.rate == 0)
        try await waitFor { starts.count == 1 && p.preparedCount == 1 }
        p.next()
        if starts.count == 1 { #expect(p.timeAnchor.rate == 0) }
        try await waitFor { starts.count == 2 }
        #expect(starts == ["sc:1", "sc:2"])
    }

    @Test func indexedAudioOnlyAcceptsCompleteFlatRanges() throws {
        let url = URL(string: "https://example.org/track.m4a")!
        func word(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        func box(_ name: String, _ body: Data) -> Data {
            var data = word(UInt32(body.count + 8))
            data.append(Data(name.utf8))
            data.append(body)
            return data
        }
        var prefix = box("ftyp", Data("dash".utf8))
        prefix.append(box("moov", Data()))
        var fields = [UInt32(0), 1, 1000, 0, 0, 2, 120, 9500, 0, 100, 3000, 0]
        func header() -> Data {
            var body = Data()
            for value in fields { body.append(word(value)) }
            return prefix + box("sidx", body)
        }
        let full = header()
        let playlist = try #require(IndexedAudio.playlist(header: full, url: url, length: 296))
        #expect(playlist.contains("#EXT-X-TARGETDURATION:10"))
        #expect(playlist.contains("BYTERANGE=\"20@0\""))
        #expect(playlist.contains("#EXT-X-BYTERANGE:120@76"))
        #expect(playlist.contains("#EXT-X-BYTERANGE:100@196"))
        #expect(playlist.hasSuffix("#EXT-X-ENDLIST\n"))
        for n in 0..<full.count {
            #expect(IndexedAudio.playlist(header: full.prefix(n), url: url, length: 296) == nil)
        }
        #expect(IndexedAudio.playlist(header: full, url: url, length: 295) == nil)
        fields[6] |= 0x8000_0000
        #expect(IndexedAudio.playlist(header: header(), url: url, length: 296) == nil)
        fields[6] = 120
        fields[2] = 0
        #expect(IndexedAudio.playlist(header: header(), url: url, length: 296) == nil)
    }
}
