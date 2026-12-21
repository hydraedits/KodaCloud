import Foundation
import KodaCore
import Observation
import WebKit
#if os(iOS)
import UIKit
#endif

/// Account writes use the person's own SoundCloud browser session, including its verification.
/// The website and session are isolated by Koda profile, as they are during sign-in.
@MainActor @Observable
final class SoundCloudWebSession {
    private let profile: UUID
    // WebKit installs gesture recognizers when this is created. Wait until the app
    // has a window rather than creating the browser during AppModel initialization.
    @ObservationIgnored private(set) lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: profile)
        #if os(iOS)
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        #endif
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private var verification = SoundCloudVerification()
    var verificationID: UUID? { verification.id }
    var blockedOperation: SoundCloudVerification.Operation? { verification.blocked }
    func shouldCheckAccount(manual: Bool) -> Bool { verification.shouldCheckAccount(manual: manual) }
    var needsVerification: Bool { verificationID != nil }

    init(profile: UUID) {
        self.profile = profile
    }

    func openSignIn() {
        guard !needsVerification else { return }
        webView.load(URLRequest(url: URL(string: "https://soundcloud.com/signin")!))
    }

    func confirm(_ check: UUID?, owner: String, expected: String?, save: () throws -> Void) throws {
        var confirmed = verification
        try confirmed.confirm(check, owner: owner, expected: expected)
        try save()
        verification = confirmed
    }

    /// A challenge can remain on its own domain after the person finishes it.
    /// Only leave that page on explicit request. A page load alone never verifies the account.
    func returnToSoundCloud(for check: UUID) async throws {
        guard check == verificationID else { throw CancellationError() }
        if !trustedPage {
            webView.load(URLRequest(url: URL(string: "https://soundcloud.com/")!, cachePolicy: .reloadIgnoringLocalCacheData))
        }
        try await waitForPage()
        guard check == verificationID else { throw CancellationError() }
    }

    func reloadForSessionRefresh() async throws {
        guard !needsVerification else { throw SoundCloudError.verificationRequired }
        try await waitForWindow()
        // Let SoundCloud renew its own website cookies; never construct a refresh grant
        // using a developer secret or copy another browser's session.
        webView.load(URLRequest(url: URL(string: "https://soundcloud.com/")!, cachePolicy: .reloadIgnoringLocalCacheData))
        try await waitForPage()
    }

    func sessionTokens() async -> [String] {
        SoundCloudRules.sessionTokens(from: await WKWebsiteDataStore(forIdentifier: profile).httpCookieStore.allCookies())
    }

    func request(_ request: URLRequest, checking check: UUID? = nil) async throws -> SoundCloudAccountResponse {
        guard verification.permits(request, checking: check) else { throw SoundCloudError.verificationRequired }
        guard let url = request.url, url.scheme == "https",
              ["api-v2.soundcloud.com", "api-mobi.soundcloud.com"].contains(url.host ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              (request.httpMethod == "GET" && (url.path == "/me" || url.path.range(of: #"^/users/[0-9]+/track_likes$"#, options: .regularExpression) != nil))
                || (["PUT", "DELETE"].contains(request.httpMethod ?? "")
                    && url.path.range(of: #"^/(users/[0-9]+/track_likes/[0-9]+|me/likes/[0-9]+)$"#, options: .regularExpression) != nil) else {
            throw SoundCloudError.incomplete
        }
        try await waitForWindow()
        if webView.url == nil { webView.load(URLRequest(url: URL(string: "https://soundcloud.com/")!)) }
        try await waitForPage()
        guard verification.permits(request, checking: check) else { throw SoundCloudError.verificationRequired }

        var headers = ["Accept": "application/json"]
        if let authorization = request.value(forHTTPHeaderField: "Authorization") { headers["Authorization"] = authorization }
        if let contentType = request.value(forHTTPHeaderField: "Content-Type") { headers["Content-Type"] = contentType }
        let arguments: [String: Any] = ["url": url.absoluteString, "method": request.httpMethod!, "headers": headers,
            "body": request.httpBody.flatMap { String(data: $0, encoding: .utf8) } as Any? ?? NSNull()]
        // Arguments are passed separately from the script. Session data never enters URLs or logs.
        let result = try await webView.callAsyncJavaScript("""
            const options = {method, headers, credentials: 'include', redirect: 'error', signal: AbortSignal.timeout(20000)};
            if (body !== null) options.body = body;
            const response = await fetch(url, options);
            return {status: response.status, body: await response.text()};
            """, arguments: arguments, in: nil, contentWorld: .page)
        try Task.checkCancellation()
        guard verification.permits(request, checking: check) else { throw SoundCloudError.verificationRequired }
        guard let result = result as? [String: Any], let status = result["status"] as? Int,
              let body = result["body"] as? String, body.utf8.count <= 20 * 1024 * 1024 else { throw SoundCloudError.incomplete }
        let data = Data(body.utf8)
        if status == 403, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let address = object["url"] as? String, let challenge = URL(string: address),
           challenge.scheme == "https", challenge.user == nil, challenge.password == nil, challenge.port == nil,
           challenge.host == "captcha-delivery.com" || challenge.host?.hasSuffix(".captcha-delivery.com") == true {
            verification.requireCheck(for: request)
            webView.load(URLRequest(url: challenge))
            throw SoundCloudError.verificationRequired
        }
        return SoundCloudAccountResponse(data: data, status: status)
    }

    private func waitForWindow() async throws {
        #if os(iOS)
        for _ in 0..<200 {
            try Task.checkCancellation()
            if UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .contains(where: { $0.windows.contains(where: \.isKeyWindow) }) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw SoundCloudError.network
        #endif
    }

    private func waitForPage() async throws {
        for _ in 0..<200 {
            try Task.checkCancellation()
            if !webView.isLoading, trustedPage { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw SoundCloudError.network
    }

    private var trustedPage: Bool {
        SoundCloudRules.isAccountPage(webView.url)
    }
}
