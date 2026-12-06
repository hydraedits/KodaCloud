import Foundation
import ImageIO
import Testing
@testable import KodaCore

/// Read-only checks against the public sample approved for this integration. No sign-in or writes.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KODACLOUD_LIVE"] == "1"))
struct SoundCloudLiveTests {
    @Test func publicSearchFullStreamAndOriginalArtwork() async throws {
        let client = SoundCloudClient()
        let songs = try await client.search("Kane Parsons Still Life")
        let song = try #require(songs.first { $0.id == "sc:1918400846" })
        let stream = try await client.stream(for: song)
        #expect(stream.videoId == song.id)
        #expect((stream.duration ?? 0) > 270)
        if stream.isHLS {
            let (data, response) = try await URLSession.shared.data(from: stream.url)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            let manifest = String(decoding: data, as: UTF8.self)
            #expect(manifest.contains("#EXTM3U"))
            let seconds = manifest.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }.reduce(0.0) { sum, line in
                sum + (Double(line.dropFirst(8).split(separator: ",")[0]) ?? 0)
            }
            #expect(seconds > 270 && seconds < 285)
        }
        let art = try #require(song.artwork?.url)
        let (bytes, response) = try await URLSession.shared.data(from: art)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        let width = try #require(properties[kCGImagePropertyPixelWidth as String] as? Int)
        #expect(width >= 1000)
        print("SoundCloud live: exact sample found; full stream \(Int(stream.duration ?? 0))s; original artwork \(width)px")
    }
}
