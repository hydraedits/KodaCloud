import KodaCore
import SwiftUI
import WebKit

struct SoundCloudSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var signingIn = false
    @State private var signingOut = false
    var body: some View {
        @Bindable var cloud = app.soundCloud
        Form {
            Section {
                if let name = cloud.accountName { LabeledContent("Account", value: name) }
                Button(cloud.needsVerification ? "Verify SoundCloud" : cloud.connected ? "Reconnect SoundCloud" : "Connect SoundCloud") {
                    cloud.webSession?.openSignIn()
                    signingIn = true
                }
                if cloud.connected {
                    Button("Sign Out…", role: .destructive) { signingOut = true }
                }
            }
            Section("Library") {
                if !cloud.connected {
                    TextField("https://soundcloud.com/username", text: $cloud.publicURL)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                }
                Button {
                    Task { await cloud.sync() }
                } label: {
                    HStack {
                        Text(cloud.syncing ? "Syncing…" : "Sync Library Now")
                        Spacer()
                        if cloud.syncing { ProgressView() }
                    }
                }
                .disabled(cloud.syncing || !cloud.canRefreshLikes || (!cloud.connected && cloud.publicURL.isEmpty))
                // Only the songs that synced are shown. SoundCloud's own Like count also covers
                // liked playlists and uploads it no longer serves, so comparing the two looked
                // like a sync error to the owner.
                NavigationLink { SavedSongsView(title: "Liked Songs", source: .liked, filter: .soundCloud).routeDestinations(zoomCollections: false) } label: {
                    LabeledContent("Liked Songs", value: "\(library.liked.filter(\.isSoundCloud).count)")
                }
                if cloud.pendingCount > 0 {
                    Text("\(cloud.pendingCount) account change\(cloud.pendingCount == 1 ? "" : "s") waiting to sync").font(.footnote).foregroundStyle(.secondary)
                }
                if cloud.syncing {
                    Text("Refreshing your SoundCloud library…").font(.footnote).foregroundStyle(.secondary)
                } else if let blocked = cloud.webSession?.blockedOperation {
                    Group {
                        switch blocked {
                        case .account: Text("SoundCloud needs verification to confirm your account.")
                        case .readLikes: Text("SoundCloud needs verification to refresh Likes.")
                        case .saveLikes: Text("SoundCloud paused saving Likes. They'll send automatically when it allows, or you can verify now.")
                        }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                } else if let message = cloud.message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                } else if cloud.pendingCount > 0 {
                    Text("Waiting for SoundCloud to confirm your changes.").font(.footnote).foregroundStyle(.secondary)
                } else if let date = cloud.lastSync {
                    MusicSyncConfirmation(date: date)
                } else {
                    Text("No successful sync yet.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("SoundCloud")
        .confirmationDialog("Sign out of SoundCloud?", isPresented: $signingOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                cloud.disconnect()
                WKWebsiteDataStore(forIdentifier: app.roster.activeID).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
            }
        } message: { Text("Your saved songs stay on this device.") }
        .sheet(isPresented: $signingIn) {
            let profile = app.roster.activeID
            if let session = cloud.webSession {
                SoundCloudSignIn(session: session, pendingTrack: cloud.pendingTrackURL) { token, check in
                    guard profile == app.roster.activeID, cloud.webSession === session else { throw CancellationError() }
                    try await cloud.connect(token: token, checking: check)
                }
                .appEnvironment(app)
            }
        }
        // Only the account button presents the sheet. A successful /me may be followed
        // by another challenge on a Likes request, including during dismissal.
        .onChange(of: app.roster.activeID) { _, _ in signingOut = false; signingIn = false }
    }
}

/// The person signs in themselves; a validated website session closes the sheet automatically.
private struct SoundCloudSignIn: View {
    let session: SoundCloudWebSession
    let pendingTrack: URL?
    let complete: (String, UUID?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    private var webView: WKWebView { session.webView }
    @State private var busy = false
    @State private var checkingSession = false
    @State private var finished = false
    @State private var attemptedTokens: Set<String> = []
    @State private var manualAttempt = 0
    @State private var message: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let status = message ?? (session.needsVerification ? "Complete any verification on SoundCloud, then tap Check." : nil) {
                    VStack(spacing: 8) {
                        Text(status)
                        if session.needsVerification && !busy {
                            Button(pendingTrack == nil ? "Open SoundCloud Likes" : "Open pending track on SoundCloud") {
                                message = nil
                                session.openWebsite(track: pendingTrack)
                            }
                        }
                    }
                    .font(.footnote).padding().frame(maxWidth: .infinity).background(.bar)
                }
                SoundCloudBrowser(webView: webView)
            }
            .navigationTitle(session.needsVerification ? "Verify SoundCloud" : "Sign in to SoundCloud")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView().accessibilityLabel("Connecting to SoundCloud")
                    } else if session.needsVerification {
                        Button("Check") { manualAttempt += 1 }
                            .accessibilityLabel("Check SoundCloud verification")
                    } else if message != nil {
                        Button("Try Again") { manualAttempt += 1 }
                    }
                }
            }
            .onAppear { if webView.url == nil { webView.load(URLRequest(url: URL(string: "https://soundcloud.com/signin")!)) } }
            .task(id: manualAttempt) {
                // Cookie changes can happen without navigation in SoundCloud's mobile app.
                // Keep checking only while this sheet is open; never log or export the token.
                var manual = manualAttempt > 0
                while !Task.isCancelled && !finished {
                    await finishSignIn(manual: manual)
                    manual = false
                    do { try await Task.sleep(for: .seconds(1)) }
                    catch { break }
                }
            }
        }
    }

    @MainActor private func finishSignIn(manual: Bool) async {
        guard !checkingSession, !finished else { return }
        checkingSession = true
        defer { checkingSession = false; busy = false }
        guard session.shouldCheckAccount(manual: manual) else { return }
        let check = session.verificationID
        if let check {
            busy = true; message = "Checking verification…"
            do { try await session.waitForSoundCloud(for: check) }
            catch {
                if !Task.isCancelled { message = "Finish verification on SoundCloud before checking again." }
                return
            }
        }
        guard SoundCloudRules.isAccountPage(webView.url), check == nil || !webView.isLoading else { return }
        let tokens = await session.sessionTokens()
        guard !Task.isCancelled, session.verificationID == check, SoundCloudRules.isAccountPage(webView.url) else { return }
        guard !tokens.isEmpty else {
            if manual { message = "Sign in on SoundCloud to continue." }
            return
        }
        // A completed challenge need not change the account cookie.
        let candidates = tokens.filter { manual || check != nil || !attemptedTokens.contains($0) }
        guard !candidates.isEmpty else { return }
        busy = true; message = check == nil ? "Connecting to SoundCloud…" : "Checking verification…"
        for token in candidates {
            guard !Task.isCancelled else { return }
            attemptedTokens.insert(token)
            do {
                try await complete(token, check)
                guard !Task.isCancelled else { return }
                finished = true
                dismiss()
                return
            } catch is CancellationError {
                message = nil
                return
            } catch SoundCloudError.verificationRequired {
                message = session.blockedOperation == .saveLikes
                    ? "SoundCloud still needs verification to save Likes. Unsent changes are queued."
                    : "Complete verification on SoundCloud, then tap Check."
                return
            } catch {
                message = (error as? SoundCloudError)?.localizedDescription
                    ?? "SoundCloud could not confirm the connection. Try again."
                if session.verificationID != check { return }
            }
        }
    }
}

#if os(iOS)
private struct SoundCloudBrowser: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#else
private struct SoundCloudBrowser: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif
