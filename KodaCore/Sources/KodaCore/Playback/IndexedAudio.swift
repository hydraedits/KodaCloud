import AVFoundation
import Foundation

/// Some YouTube AAC files consist of a movie header, a segment index (sidx),
/// then independently addressable audio fragments. Opening these as a single
/// local M4A can make AVFoundation scan to EOF before producing any sound.
/// Give its native HLS reader the same bytes as indexed HTTPS ranges instead.
/// The playlist and its signed media address exist only for this asset's life.
final class IndexedAudio: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let data: Data
    private static let headerSize = 8192

    private init(_ playlist: String) {
        data = Data(playlist.utf8)
    }

    static func load(_ stream: ResolvedStream) async -> String? {
        guard let length = stream.contentLength, length > headerSize,
              stream.url.scheme == "https", let host = stream.url.host,
              host.hasSuffix(".googlevideo.com"), stream.url.user == nil, stream.url.password == nil else { return nil }
        var request = URLRequest(url: stream.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("bytes=0-\(headerSize - 1)", forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: request),
              (response as? HTTPURLResponse)?.statusCode == 206 else { return nil }
        defer { bytes.task.cancel() }
        var header = Data()
        do {
            for try await byte in bytes {
                header.append(byte)
                if header.count == headerSize { break }
            }
        } catch { return nil }
        return playlist(header: header, url: stream.url, length: length)
    }

    /// Only accept flat, complete, version-zero indexes. Everything else keeps
    /// the ordinary player path. Never infer a segment from a partial box.
    static func playlist(header: Data, url: URL, length: Int64) -> String? {
        let bytes = Array(header.prefix(headerSize))
        func number(_ offset: Int, _ width: Int = 4) -> Int64 {
            bytes[offset..<(offset + width)].reduce(0) { ($0 << 8) | Int64($1) }
        }
        var start = 0
        var hasMovie = false
        while start + 8 <= bytes.count {
            let size = Int(number(start))
            guard size >= 8, size <= bytes.count - start else { return nil }
            let type = String(decoding: bytes[(start + 4)..<(start + 8)], as: UTF8.self)
            if type == "moov" { hasMovie = true }
            if type == "sidx" { break }
            start += size
        }
        guard hasMovie, start + 32 <= bytes.count, bytes[start + 8] == 0 else { return nil }
        let size = Int(number(start))
        let count = Int(number(start + 30, 2))
        let scale = number(start + 16)
        guard count > 0, scale > 0, size == 32 + count * 12, start + size <= bytes.count else { return nil }
        let media = url.absoluteString
        var offset = Int64(start + size) + number(start + 24)
        var target = 0
        var lines = [String]()
        for index in 0..<count {
            let reference = start + 32 + index * 12
            let size = number(reference)
            let duration = Double(number(reference + 4)) / Double(scale)
            guard size > 0, size < 0x8000_0000, offset + size <= length,
                  duration > 0, duration <= 60 else { return nil }
            target = max(target, Int(ceil(duration)))
            lines.append("#EXTINF:\(duration),\n#EXT-X-BYTERANGE:\(size)@\(offset)\n\(media)")
            offset += size
        }
        return """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:\(target)
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-MAP:URI="\(media)",BYTERANGE="\(start)@0"
        \(lines.joined(separator: "\n"))
        #EXT-X-ENDLIST

        """
    }

    static func asset(playlist: String, userAgent: String) -> AVURLAsset {
        let loader = IndexedAudio(playlist)
        let url = URL(string: "koda-playlist://audio/\(UUID()).m3u8")!
        let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPUserAgentKey: userAgent])
        asset.resourceLoader.setDelegate(loader, queue: .global(qos: .userInitiated))
        objc_setAssociatedObject(asset, &indexLoaderKey, loader, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return asset
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url?.scheme == "koda-playlist" else { return false }
        request.contentInformationRequest?.contentType = "com.apple.mpegurl"
        request.contentInformationRequest?.contentLength = Int64(data.count)
        request.contentInformationRequest?.isByteRangeAccessSupported = true
        if let read = request.dataRequest {
            let offset = Int(read.currentOffset)
            guard offset >= 0, offset <= data.count else { return false }
            let count = read.requestsAllDataToEndOfResource ? data.count - offset : min(read.requestedLength, data.count - offset)
            read.respond(with: data.subdata(in: offset..<(offset + count)))
        }
        request.finishLoading()
        return true
    }
}

nonisolated(unsafe) private var indexLoaderKey: UInt8 = 0
