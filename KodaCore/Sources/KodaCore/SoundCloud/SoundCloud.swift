import Foundation

public struct SoundCloudIdentity: Codable, Hashable, Sendable {
    public var trackID: String
    public var permalink: URL?
    public var policy: String?
    public init(trackID: String, permalink: URL? = nil, policy: String? = nil) {
        self.trackID = trackID; self.permalink = permalink; self.policy = policy
    }
}

extension Song {
    public var isSoundCloud: Bool { id.hasPrefix("sc:") }
    public var soundCloudID: String? {
        guard isSoundCloud else { return nil }
        let value = String(id.dropFirst(3))
        return !value.isEmpty && value.allSatisfy(\.isNumber) ? value : nil
    }
    public var shareURL: URL? {
        isSoundCloud ? soundCloud?.permalink : URL(string: "https://music.youtube.com/watch?v=\(id)")
    }
}

public enum SoundCloudError: LocalizedError, Equatable {
    case signedOut, unavailable, invalidProfile, incomplete, network, noMatch
    case verificationRequired
    case requestFailed(Int)
    case secureStorage(Int32)
    public var errorDescription: String? {
        switch self {
        case .signedOut: "Connect to SoundCloud again to sync your account."
        case .unavailable: "A full SoundCloud stream is unavailable."
        case .invalidProfile: "Use an https://soundcloud.com/username profile link."
        case .incomplete: "SoundCloud did not return a complete Likes list. Your library has not changed."
        case .network: "SoundCloud could not be reached. Please try again."
        case .noMatch: "No confident full-length YouTube match was found for this SoundCloud upload."
        case .verificationRequired: "SoundCloud needs verification. Your saved Likes are still here."
        case .requestFailed(429): "SoundCloud is limiting requests (HTTP 429). Try syncing again later."
        case .requestFailed(let status): "SoundCloud rejected the request (HTTP \(status))."
        case .secureStorage(let status): "Could not save SoundCloud sign-in securely on this device (Keychain error \(status))."
        }
    }
}

public struct SoundCloudProfile: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var url: URL
    public var reportedLikes: Int?
}

public struct SoundCloudSnapshot: Sendable {
    public var profile: SoundCloudProfile
    public var songs: [Song]
    public var likeDates: [String: Date] = [:]

    /// A failed/ambiguous write may already have reached SoundCloud, or the listener may
    /// have made the same change there. Only confirm changes captured before this read.
    public func confirmPendingLikes(in mirror: inout AccountMirror, captured: [LibraryChange]) {
        for song in songs where song.isSoundCloud {
            if let date = likeDates[song.id] { mirror.observeLike(song, at: date) }
        }
        let liked = Set(songs.map(\.id))
        for change in captured {
            guard case .liked(let song, let on) = change, song.isSoundCloud,
                  liked.contains(song.id) == on else { continue }
            // Presence proves a Like. Absence cannot prove an Unlike when SoundCloud
            // omits inaccessible uploads and reports more Likes than it returns.
            guard on || profile.reportedLikes == songs.count else { continue }
            mirror.sent(change)
        }
    }
}

/// A pending challenge only permits an explicit account check. Concurrent syncs,
/// stale results and writes must all wait for the current check to succeed.
public struct SoundCloudVerification: Sendable {
    public enum Operation: Sendable {
        case account, readLikes, saveLikes
    }
    public private(set) var id: UUID?
    public private(set) var blocked: Operation?
    private var blockedAt: Date?
    public init() {}

    public mutating func requireCheck(for request: URLRequest, at now: Date = Date()) {
        id = UUID()
        blockedAt = now
        if request.httpMethod != "GET" { blocked = .saveLikes }
        else if request.url?.path != "/me" { blocked = .readLikes }
        else { blocked = .account }
    }

    /// A write challenge only pauses sending. Queued Likes retry on their own after a short
    /// wait, as they did before #94, rather than waiting for the owner to verify by hand.
    /// Account and Likes-list challenges still wait for a deliberate check.
    public mutating func resumeWrites(now: Date = Date(), after wait: TimeInterval) -> Bool {
        guard blocked == .saveLikes, let blockedAt, now.timeIntervalSince(blockedAt) >= wait else { return false }
        self = SoundCloudVerification()
        return true
    }

    // A new challenge is a sync status, never a reason to present or submit a sheet.
    // Ordinary sign-in still observes cookies without requiring a tap.
    public func shouldCheckAccount(manual: Bool) -> Bool { id == nil || manual }

    public func permits(_ request: URLRequest, checking: UUID?) -> Bool {
        guard id == checking else { return false }
        return id == nil || (request.httpMethod == "GET" && request.url?.path == "/me")
    }

    public mutating func confirm(_ check: UUID?, owner: String, expected: String?) throws {
        guard check == id else { throw CancellationError() }
        if check != nil, let expected, owner != expected { throw SoundCloudError.signedOut }
        id = nil
        blocked = nil
    }
}

/// Shared parsing and matching rules are also used by the fixture tests.
public enum SoundCloudRules {
    public static func isAccountPage(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil, url.port == nil else { return false }
        return ["soundcloud.com", "m.soundcloud.com", "www.soundcloud.com"].contains(url.host ?? "")
    }

    /// Never navigate to arbitrary URLs from track metadata or copy private link parameters.
    public static func verificationTrackURL(_ url: URL?) -> URL? {
        guard let url, isAccountPage(url), url.query == nil, url.fragment == nil,
              url.path(percentEncoded: true).range(of: #"^/[A-Za-z0-9_-]+/[A-Za-z0-9_-]+$"#,
                                                   options: .regularExpression) != nil else { return nil }
        return url
    }

    /// Mobile sign-in sets a host-scoped cookie rather than the desktop domain cookie.
    public static func sessionTokens(from cookies: [HTTPCookie]) -> [String] {
        let hosts: Set<String> = ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com", "secure.soundcloud.com"]
        var tokens: [String] = []
        for cookie in cookies where cookie.name == "oauth_token" {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard hosts.contains(domain), cookie.expiresDate.map({ $0 > Date() }) ?? true else { continue }
            let value = cookie.value.removingPercentEncoding ?? cookie.value
            if !value.isEmpty && !tokens.contains(value) { tokens.append(value) }
        }
        return tokens
    }

    /// Mobile website JWTs are bound to their issuing public client, not the desktop client.
    /// This claim only selects a client ID; the server still validates the complete token.
    public static func sessionClientID(_ token: String) -> String? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1].count <= 16_384 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let identifier = object["client_id"] as? String,
              (20...128).contains(identifier.count),
              identifier.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
        return identifier
    }

    public static func likeDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: text) { return date }
        iso.formatOptions.insert(.withFractionalSeconds)
        if let date = iso.date(from: text) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss Z"
        return formatter.date(from: text)
    }

    public static func profileURL(_ input: String) throws -> URL {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"].contains(url.host ?? ""),
              url.user == nil, url.password == nil, url.port == nil else { throw SoundCloudError.invalidProfile }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 1 || (parts.count == 2 && parts[1] == "likes"), let name = parts.first,
              name.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
              !["you", "discover", "stream", "search", "charts", "upload", "settings"].contains(name.lowercased()) else {
            throw SoundCloudError.invalidProfile
        }
        return URL(string: "https://soundcloud.com/\(name)")!
    }

    public static func mediaURL(_ input: String) -> URL? {
        guard let url = URL(string: input), url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host, host == "playback.media-streaming.soundcloud.cloud" || host.hasSuffix(".sndcdn.com"),
              !host.contains("preview"), !url.path.lowercased().contains("/preview/") else { return nil }
        return url
    }

    public static func artworkURLs(_ input: URL) -> [URL] {
        guard input.scheme == "https", input.host?.hasSuffix(".sndcdn.com") == true else { return [input] }
        let path = input.path.replacingOccurrences(of: "-(large|small|badge|crop|t[0-9]+x[0-9]+|original)\\.[A-Za-z0-9]+$", with: "", options: .regularExpression)
        guard path != input.path, let host = input.host else { return [input] }
        let root = "https://\(host)\(path)"
        return [root + "-original.jpg", root + "-original.png", root + "-t500x500.jpg", input.absoluteString]
            .compactMap(URL.init(string:)).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// The same addresses in the order to try for a picture drawn at `pixels`. An original can be
    /// several megabytes, and is missing for many tracks, so a row or card asks for the 500-pixel
    /// copy first.
    public static func artworkURLs(_ input: URL, pixels: Int) -> [URL] {
        let all = artworkURLs(input)
        guard pixels <= 500 else { return all }
        let small = all.filter { $0.absoluteString.contains("-t500x500.") }
        return small + all.filter { !small.contains($0) }
    }

    public static func song(_ track: JSON) -> Song? {
        guard let numeric = track["id"].int, numeric > 0 else { return nil }
        let id = String(numeric)
        let title = track["title"].nonEmpty ?? "Unavailable SoundCloud track \(id)"
        let artist = track["publisher_metadata"]["artist"].nonEmpty ?? track["user"]["username"].nonEmpty ?? "Unknown artist"
        let image = (track["artwork_url"].nonEmpty ?? track["user"]["avatar_url"].nonEmpty).flatMap(URL.init(string:))
        return Song(id: "sc:\(id)", title: title, artistLine: artist,
                    duration: (track["full_duration"].double ?? track["duration"].double).map { $0 / 1000 },
                    artwork: image.map { Artwork(url: artworkURLs($0).first ?? $0) },
                    soundCloud: SoundCloudIdentity(trackID: id, permalink: track["permalink_url"].string.flatMap(URL.init(string:)),
                                                   policy: track["policy"].string),
                    // Only what a distributor delivered says so; a listener's own upload seldom does.
                    isExplicit: track["publisher_metadata"]["explicit"].bool == true ? true : nil)
    }

    public static func renditionScore(_ rendition: JSON, durationMS: Double) -> Int? {
        let mime = rendition["format"]["mime_type"].string ?? ""
        let transport = rendition["format"]["protocol"].string ?? ""
        guard ["hls", "progressive"].contains(transport), rendition["snipped"].bool != true,
              mime.hasPrefix("audio/mp4") || mime.hasPrefix("audio/mpeg"),
              rendition["duration"].double.map({ $0 + 4000 >= durationMS }) ?? true else { return nil }
        let preset = rendition["preset"].string ?? ""
        let rate = preset.range(of: "(64|96|128|160|192|256|320)k", options: .regularExpression)
            .flatMap { Int(preset[$0].dropLast()) }
            ?? (rendition["quality"].string == "hq" ? 256 : mime.hasPrefix("audio/mpeg") ? 128 : 96)
        return rate * 10 + (mime.hasPrefix("audio/mp4") ? 1 : 0)
    }

    /// Matching never silently substitutes a live, sped-up or otherwise different version.
    public static func fallbackMatch(original: Song, candidates: [Song]) -> Song? {
        candidates.filter {
            fallbackTextMatches(original: original, candidate: $0)
                && fallbackDurationMatches(original: original.duration, candidate: $0.duration)
        }.min { abs(($0.duration ?? 0) - (original.duration ?? 0)) < abs(($1.duration ?? 0) - (original.duration ?? 0)) }
    }
}

private final class SoundCloudRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Public reads and user-approved web-session writes go directly to SoundCloud. No token reaches our hosting.
public struct SoundCloudAccountResponse: Sendable {
    public var data: Data
    public var status: Int
    public init(data: Data, status: Int) { self.data = data; self.status = status }
}

public typealias SoundCloudAccountRequest = @Sendable (URLRequest) async throws -> SoundCloudAccountResponse
public typealias SoundCloudAccountWrite = SoundCloudAccountRequest
public typealias SoundCloudSessionRefresh = @Sendable () async throws -> String

public actor SoundCloudClient {
    private let session: URLSession
    private var token: String?
    private let accountWrite: SoundCloudAccountWrite?
    private let accountRead: SoundCloudAccountRequest?
    private let sessionRefresh: SoundCloudSessionRefresh?
    private var renewal: Task<String, Error>?
    private var publicID: String?
    private var publicIDAt = Date.distantPast
    private var discovery: Task<String, Error>?

    public init(token: String? = nil, session: URLSession? = nil, clientID: String? = nil,
                accountWrite: SoundCloudAccountWrite? = nil, accountRead: SoundCloudAccountRequest? = nil,
                sessionRefresh: SoundCloudSessionRefresh? = nil) {
        self.token = token
        self.accountWrite = accountWrite
        self.accountRead = accountRead
        self.sessionRefresh = sessionRefresh
        self.publicID = clientID
        if clientID != nil { self.publicIDAt = Date() }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        self.session = session ?? URLSession(configuration: config, delegate: SoundCloudRedirects(), delegateQueue: nil)
    }

    public var connected: Bool { token != nil }

    private func clientID(for token: String?) async throws -> String {
        if let token, let identifier = SoundCloudRules.sessionClientID(token) { return identifier }
        if let publicID, Date().timeIntervalSince(publicIDAt) < 6 * 3600 { return publicID }
        if let discovery { return try await discovery.value }
        let session = session
        let work = Task<String, Error> {
            let (page, response) = try await session.data(from: URL(string: "https://soundcloud.com/")!)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SoundCloudError.network }
            let html = String(decoding: page, as: UTF8.self)
            let regex = try NSRegularExpression(pattern: "https://a-v2\\.sndcdn\\.com/assets/[^\"\\s]+\\.js")
            let scripts = regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { Range($0.range, in: html).map { String(html[$0]) } }
            for script in scripts.reversed().prefix(16) {
                try Task.checkCancellation()
                let (data, response) = try await session.data(from: URL(string: script)!)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                let body = String(decoding: data, as: UTF8.self)
                let pattern = try NSRegularExpression(pattern: "client_id\\s*[:=]\\s*[\"']([A-Za-z0-9]{20,})[\"']")
                if let match = pattern.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)), let range = Range(match.range(at: 1), in: body) {
                    return String(body[range])
                }
            }
            throw SoundCloudError.network
        }
        discovery = work
        defer { discovery = nil }
        let found = try await work.value
        publicID = found; publicIDAt = Date()
        return found
    }

    private func renewSession(replacing failedToken: String) async throws {
        guard token == failedToken else { return }
        guard let sessionRefresh else { throw SoundCloudError.signedOut }
        let ownsRenewal = renewal == nil
        let work = renewal ?? Task { try await sessionRefresh() }
        renewal = work
        defer { if ownsRenewal { renewal = nil } }
        let replacement = try await work.value
        try Task.checkCancellation()
        guard !replacement.isEmpty, replacement != failedToken else { throw SoundCloudError.signedOut }
        if token == failedToken { token = replacement }
    }

    private func api(_ path: String, query: [URLQueryItem] = [], method: String = "GET", authenticated: Bool = false,
                     anonymous: Bool = false, body: Data? = nil, decodeResponse: Bool = true,
                     timeout: TimeInterval? = nil, browserCheck: Bool = false) async throws -> JSON {
        let host = method != "GET" && token.flatMap(SoundCloudRules.sessionClientID) != nil ? "api-mobi.soundcloud.com" : "api-v2.soundcloud.com"
        guard var url = URLComponents(string: path.hasPrefix("https:") ? path : "https://" + host + path),
              url.scheme == "https", url.host == host, url.user == nil, url.password == nil, url.port == nil else { throw SoundCloudError.incomplete }
        if authenticated, token == nil { throw SoundCloudError.signedOut }
        for attempt in 0..<2 {
            // An anonymous read carries no session, so a rejected session can't block it.
            let requestToken = anonymous ? nil : token
            let mobileAccountWrite = method != "GET" && requestToken.flatMap(SoundCloudRules.sessionClientID) != nil
            if method != "GET" { url.host = mobileAccountWrite ? "api-mobi.soundcloud.com" : "api-v2.soundcloud.com" }
            let identifier = try await clientID(for: requestToken)
            let names = Set(query.map(\.name) + ["client_id"])
            url.queryItems = (url.queryItems ?? []).filter { !names.contains($0.name) } + query + [URLQueryItem(name: "client_id", value: identifier)]
            guard let address = url.url else { throw SoundCloudError.network }
            var request = URLRequest(url: address)
            if let timeout { request.timeoutInterval = timeout }
            request.httpMethod = method
            request.httpBody = body
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            if method != "GET" { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            if mobileAccountWrite {
                request.setValue("https://m.soundcloud.com", forHTTPHeaderField: "Origin")
                request.setValue("https://m.soundcloud.com/", forHTTPHeaderField: "Referer")
            }
            if let requestToken { request.setValue("OAuth " + requestToken, forHTTPHeaderField: "Authorization") }
            var data: Data, status: Int
            if browserCheck {
                guard authenticated, method == "GET", path == "/me", let accountRead else { throw SoundCloudError.verificationRequired }
                let result = try await accountRead(request)
                data = result.data; status = result.status
            } else if authenticated, method != "GET", let accountWrite {
                let result = try await accountWrite(request)
                data = result.data; status = result.status
            } else {
                let result = try await session.data(for: request)
                data = result.0; status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            }
            // Some account reads require the same verified browser context as writes.
            // Public search, streams and arbitrary API paths never enter this transport.
            if !browserCheck, status == 403, requestToken != nil, method == "GET", let accountRead,
               url.path == "/me" || url.path.range(of: #"^/users/[0-9]+/track_likes$"#, options: .regularExpression) != nil {
                let result = try await accountRead(request)
                data = result.data; status = result.status
            }
            if !browserCheck, status == 401, let requestToken, sessionRefresh != nil, attempt == 0 {
                try await renewSession(replacing: requestToken)
                continue
            }
            if status == 401 || status == 403 {
                if requestToken != nil {
                    throw status == 401 ? SoundCloudError.signedOut : SoundCloudError.requestFailed(status)
                }
                if attempt == 0 { publicID = nil; continue }
            }
            guard (200..<300).contains(status) else {
                throw status == 404 && method == "GET" ? SoundCloudError.unavailable : SoundCloudError.requestFailed(status)
            }
            guard data.count <= 20 * 1024 * 1024 else { throw SoundCloudError.incomplete }
            // Write acknowledgements need no JSON; a successful response can have an empty
            // or non-JSON body and must not be retried as though the mutation failed.
            if !decodeResponse { return .null }
            return data.isEmpty ? .null : try JSON(data: data)
        }
        throw SoundCloudError.network
    }

    private func profile(_ value: JSON) throws -> SoundCloudProfile {
        guard let id = value["id"].int, let link = value["permalink_url"].string.flatMap(URL.init(string:)),
              value["kind"].string == "user" else { throw SoundCloudError.invalidProfile }
        return SoundCloudProfile(id: String(id), name: value["username"].string ?? "SoundCloud", url: link,
                                 reportedLikes: value["track_likes_count"].int ?? value["likes_count"].int)
    }

    /// A successful URLSession read alone says nothing about the browser's challenge.
    public func verifyBrowserAccount() async throws -> SoundCloudProfile {
        try profile(await api("/me", authenticated: true, browserCheck: true))
    }

    public func me() async throws -> SoundCloudProfile { try profile(await api("/me", authenticated: true)) }

    public func search(_ text: String) async throws -> [Song] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 300 else { return [] }
        let root = try await api("/search/tracks", query: [.init(name: "q", value: trimmed), .init(name: "limit", value: "40")])
        return root["collection"].array.filter { $0["kind"].string == "track" }.compactMap { value in
            guard let song = SoundCloudRules.song(value) else { return nil }
            return song
        }
    }

    public func likes(publicProfile: String? = nil) async throws -> SoundCloudSnapshot {
        let owner: SoundCloudProfile
        if let publicProfile { owner = try profile(await api("/resolve", query: [.init(name: "url", value: try SoundCloudRules.profileURL(publicProfile).absoluteString)])) }
        else { owner = try await me() }
        return try await likes(of: owner)
    }

    /// Use the verified browser owner for every page. No writes until the whole read succeeds.
    public func verifyBrowserLikes(expectedOwner: String) async throws -> SoundCloudSnapshot {
        let owner = try await verifyBrowserAccount()
        guard owner.id == expectedOwner else { throw SoundCloudError.signedOut }
        return try await likes(of: owner)
    }

    private func likes(of owner: SoundCloudProfile) async throws -> SoundCloudSnapshot {
        let expected = "/users/\(owner.id)/track_likes"
        var page: String? = expected + "?limit=200&linked_partitioning=1"
        var visited = Set<String>(), seen = Set<String>(), songs: [Song] = [], likeDates: [String: Date] = [:]
        while let next = page {
            try Task.checkCancellation()
            guard visited.insert(next).inserted, visited.count <= 1000,
                  let url = URL(string: next, relativeTo: URL(string: "https://api-v2.soundcloud.com")!),
                  url.host == "api-v2.soundcloud.com", url.scheme == "https", url.path == expected else { throw SoundCloudError.incomplete }
            let root = try await api(url.absoluteString)
            guard root["collection"].exists else { throw SoundCloudError.incomplete }
            for row in root["collection"].array {
                let value = row["track"]
                guard let song = SoundCloudRules.song(value) else { throw SoundCloudError.incomplete }
                if seen.insert(song.id).inserted { songs.append(song) }
                if let date = SoundCloudRules.likeDate(row["created_at"].string ?? row["liked_at"].string),
                   likeDates[song.id].map({ date > $0 }) ?? true { likeDates[song.id] = date }
            }
            page = root["next_href"].nonEmpty
        }
        guard !songs.isEmpty || (owner.reportedLikes ?? 0) == 0 else { throw SoundCloudError.incomplete }
        return SoundCloudSnapshot(profile: owner, songs: songs, likeDates: likeDates)
    }

    public func setLiked(trackID: String, userID: String, liked: Bool) async throws {
        guard !trackID.isEmpty, trackID.allSatisfy(\.isNumber), !userID.isEmpty, userID.allSatisfy(\.isNumber) else { throw SoundCloudError.incomplete }
        let method = liked ? "PUT" : "DELETE"
        // SoundCloud's mobile website uses ApiWeb's mobile host for these account writes.
        do {
            _ = try await api("/users/\(userID)/track_likes/\(trackID)", method: method, authenticated: true, decodeResponse: false)
        } catch SoundCloudError.requestFailed(let status) where [404, 405, 422].contains(status) {
            // SoundCloud's website has used both routes. Only try the alternate on an
            // unsupported route/schema, never on auth, rate-limit, or transient failures.
            guard try await me().id == userID else { throw SoundCloudError.signedOut }
            let body = liked ? try JSONSerialization.data(withJSONObject: ["item_urn": "soundcloud:tracks:\(trackID)"]) : nil
            _ = try await api("/me/likes/\(trackID)", method: method, authenticated: true, body: body, decodeResponse: false)
        }
    }

    /// A public song streams without the account, so an expired or rejected session can't stop it
    /// playing. The session is tried only when the public stream fails: a private song, or a Go+
    /// song the account may unlock in full.
    public func stream(for song: Song, quality: StreamQuality = .high) async throws -> ResolvedStream {
        do { return try await stream(for: song, quality: quality, anonymous: true) }
        catch is CancellationError { throw CancellationError() }
        catch where token != nil {
            try Task.checkCancellation()
            return try await stream(for: song, quality: quality, anonymous: false)
        }
    }

    private func stream(for song: Song, quality: StreamQuality, anonymous: Bool) async throws -> ResolvedStream {
        guard let id = song.soundCloudID else { throw SoundCloudError.unavailable }
        // Give stalled playback metadata a shorter inactivity timeout than library
        // sync so the authenticated or matched fallback can start promptly.
        let track = try await api("/tracks/\(id)", anonymous: anonymous, timeout: 5)
        guard !["SNIP", "BLOCK"].contains(track["policy"].string ?? ""), track["streamable"].bool != false else { throw SoundCloudError.unavailable }
        let duration = track["full_duration"].double ?? track["duration"].double ?? 0
        let renditions = track["media"]["transcodings"].array.compactMap { row -> (JSON, Int)? in
            SoundCloudRules.renditionScore(row, durationMS: duration).map { (row, $0) }
        }.sorted { quality == .high ? $0.1 > $1.1 : $0.1 < $1.1 }
        for (row, _) in renditions {
            guard let path = row["url"].string, var parts = URLComponents(string: path), parts.host == "api-v2.soundcloud.com" else { continue }
            if let authorization = track["track_authorization"].string { parts.queryItems = (parts.queryItems ?? []) + [.init(name: "track_authorization", value: authorization)] }
            guard let request = parts.url else { continue }
            let result: JSON
            do { result = try await api(request.absoluteString, anonymous: anonymous, timeout: 5) }
            catch SoundCloudError.unavailable { continue }
            guard let address = result["url"].string.flatMap(SoundCloudRules.mediaURL) else { continue }
            var stream = ResolvedStream(videoId: song.id, url: address, userAgent: "Mozilla/5.0", itag: 0,
                                        duration: duration > 0 ? duration / 1000 : song.duration, expiresAt: Date().addingTimeInterval(240))
            stream.isDataSaver = quality == .dataSaver
            stream.isHLS = row["format"]["protocol"].string == "hls"
            return stream
        }
        throw SoundCloudError.unavailable
    }

    /// The artist's own public upload of a YouTube song, in full, kept under the song's own id.
    /// Read without the account, as every public stream is.
    public func artistUpload(of song: Song, quality: StreamQuality) async throws -> ResolvedStream {
        var tried = Set<String>()
        for query in SoundCloudRules.fallbackQueries(for: song) {
            let root = try await api("/search/tracks", query: [.init(name: "q", value: String(query.prefix(300))), .init(name: "limit", value: "20")],
                                     anonymous: true, timeout: 5)
            for row in root["collection"].array where row["kind"].string == "track" {
                try Task.checkCancellation()
                guard let candidate = SoundCloudRules.song(row),
                      SoundCloudRules.artistUploadMatches(original: song, candidate: candidate, uploader: row["user"]["username"].string ?? ""),
                      tried.insert(candidate.id).inserted, tried.count <= 3 else { continue }
                do {
                    var found = try await stream(for: candidate, quality: quality, anonymous: true)
                    found.videoId = song.id
                    return found
                } catch SoundCloudError.unavailable { continue }
            }
        }
        throw SoundCloudError.noMatch
    }

    public func streamWithFallback(for song: Song, quality: StreamQuality, youtube: YouTubeMusic) async throws -> ResolvedStream {
        do { return try await stream(for: song, quality: quality) }
        catch is CancellationError { throw CancellationError() }
        catch {
            return try await SoundCloudFallback.resolve(original: song, search: { query, filter in
                try await youtube.searchForFallback(query, filter: filter)
            }, stream: { id in
                try await youtube.stream(for: id, quality: quality)
            })
        }
    }
}
