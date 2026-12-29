import KodaCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var tuningTaste = false
    /// The snow's switch shows only while it can snow, from 1 December to 6 January.
    private let isFestive = FestiveSeason.isSnowing(on: .now)

    private var lookAndFeelFooter: String {
        "The colours of the playing song's cover drift behind Now Playing. Turned off, they hold still. They always hold still with Reduce Motion on.\n\nAnimated Art plays album covers that move, in Now Playing and on the Lock Screen. Koda finds them by looking up the playing song's title and artist in Apple Music's catalogue. Covers already downloaded play on any network."
    }

    var body: some View {
        @Bindable var player = player
        @Bindable var settings = app.settings
        NavigationStack {
            Form {
                Section {
                    NavigationLink { MusicSourcesView() } label: {
                        SettingLabel("Music Sources", systemImage: "music.note.list", tint: .blue)
                    }
                    NavigationLink {
                        CloudSettingsView()
                    } label: {
                        LabeledContent {
                            Text(app.cloud.hasAccount ? "On" : "Off")
                        } label: {
                            SettingLabel("Koda Cloud", systemImage: "cloud.fill", tint: .cyan)
                        }
                    }
                } header: { Text("Accounts") }
                Section {
                    Toggle(isOn: $player.autoplay) {
                        SettingLabel("Autoplay", systemImage: "infinity", tint: .indigo)
                    }
                    Toggle(isOn: $player.normalizesVolume) {
                        SettingLabel("Normalize Volume", systemImage: "speaker.wave.2.fill", tint: .pink)
                    }
                    Picker(selection: $player.transitions) {
                        Text("AutoMix").tag(Player.Transitions.autoMix)
                        Text("Crossfade").tag(Player.Transitions.crossfade)
                        Text("Off").tag(Player.Transitions.off)
                    } label: {
                        SettingLabel("Song Transitions", systemImage: "wave.3.right", tint: .teal)
                    }
                    if player.transitions == .crossfade {
                        VStack(alignment: .leading, spacing: 4) {
                            LabeledContent("Overlap", value: "\(Int(player.crossfadeDuration)) s")
                            Slider(value: $player.crossfadeDuration, in: 1...12, step: 1) {
                                Text("Overlap")
                            } minimumValueLabel: {
                                Text("1 s")
                            } maximumValueLabel: {
                                Text("12 s")
                            }
                            .font(.scaled(.caption))
                            .foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink {
                        EqualizerSettingsView()
                    } label: {
                        LabeledContent {
                            Text(player.equalizer.title)
                        } label: {
                            SettingLabel("Equalizer", systemImage: "slider.vertical.3", tint: .blue)
                        }
                    }
                    NavigationLink {
                        AudioQualitySettingsView()
                    } label: {
                        SettingLabel("Audio Quality", systemImage: "waveform", tint: .green)
                    }
                    Toggle(isOn: $settings.showsSkipButtons) {
                        SettingLabel("Skip Buttons", systemImage: settings.skipInterval.forwardSymbol, tint: .orange)
                    }
                    if settings.showsSkipButtons {
                        Picker(selection: $settings.skipInterval) {
                            ForEach(AppSettings.SkipInterval.allCases) { Text($0.title).tag($0) }
                        } label: {
                            SettingLabel("Skip By", systemImage: "timer", tint: .gray)
                        }
                    }
                } header: {
                    Text("Playback")
                }

                Section {
                    Toggle(isOn: $settings.videoModeEnabled) {
                        SettingLabel("Video Mode", systemImage: "play.rectangle.fill", tint: .red)
                    }
                    if settings.videoModeEnabled {
                        Picker(selection: $settings.videoQuality) {
                            ForEach(AppSettings.videoQualities, id: \.self) { Text(VideoQualityName.long($0)).tag($0) }
                        } label: {
                            SettingLabel("Default Quality", systemImage: "sparkles.tv.fill", tint: .purple)
                        }
                        Picker(selection: Binding(get: { app.videoDownloads.defaultLines }, set: { app.videoDownloads.defaultLines = $0 })) {
                            ForEach(VideoDownloads.qualityChoices, id: \.self) { Text(VideoQualityName.download($0)).tag($0) }
                        } label: {
                            SettingLabel("Download Quality", systemImage: "arrow.down.circle.fill", tint: .blue)
                        }
                        // On only once Koda may add to Photos; asked as it is turned on.
                        Toggle(isOn: Binding(get: { app.settings.savesVideosToPhotos }, set: { on in
                            let settings = app.settings
                            if on {
                                Task { settings.savesVideosToPhotos = await PhotosSaver.requestAccess() }
                            } else {
                                settings.savesVideosToPhotos = false
                            }
                        })) {
                            SettingLabel("Save Downloads to Photos", systemImage: "photo.on.rectangle.angled", tint: .orange)
                        }
                        Toggle(isOn: $settings.autoplaysVideos) {
                            SettingLabel("Autoplay Next Video", systemImage: "play.square.stack.fill", tint: .red)
                        }
                        Toggle(isOn: $settings.holdsToSpeedUp) {
                            SettingLabel("Hold to Speed Up", systemImage: "forward.fill", tint: .blue)
                        }
                        Toggle(isOn: $settings.swipesForBrightness) {
                            SettingLabel("Swipe for Brightness", systemImage: "sun.max.fill", tint: .yellow)
                        }
                        Toggle(isOn: $settings.skipsSponsors) {
                            SettingLabel("Skip Sponsors", systemImage: "forward.end.fill", tint: .green)
                        }
                        Toggle(isOn: $settings.showsDislikes) {
                            SettingLabel("Show Dislikes", systemImage: "hand.thumbsdown.fill", tint: .gray)
                        }
                    }
                } header: {
                    Text("Videos")
                } footer: {
                    if settings.videoModeEnabled {
                        Text("Skip Sponsors shares a video fingerprint with SponsorBlock; Show Dislikes shares the video ID with Return YouTube Dislike.")
                    }
                }

                Section {
                    NavigationLink {
                        LyricsSettingsView()
                    } label: {
                        SettingLabel("Lyrics", systemImage: "quote.bubble.fill", tint: .purple)
                    }
                    Picker(selection: $settings.theme) {
                        ForEach(AppSettings.Theme.allCases) { Text($0.title).tag($0) }
                    } label: {
                        SettingLabel("Appearance", systemImage: "circle.lefthalf.filled", tint: .blue)
                    }
                    Toggle(isOn: $settings.animatesPlayerBackground) {
                        SettingLabel("Moving Player Colours", systemImage: "wand.and.stars", tint: .orange)
                    }
                    Picker(selection: $settings.animatedArt) {
                        ForEach(AppSettings.AnimatedArt.allCases) { Text($0.title).tag($0) }
                    } label: {
                        SettingLabel("Animated Art", systemImage: "sparkles.rectangle.stack.fill", tint: .pink)
                    }
                    #if os(iOS)
                    // Out of season only while the Christmas icon is still on, to take it off.
                    if !isFestive, AppIconPicker.isAlternate {
                        AppIconPicker()
                    }
                    #endif
                } header: {
                    Text("Look and Feel")
                } footer: {
                    Text(lookAndFeelFooter)
                }

                if isFestive {
                    Section {
                        Toggle(isOn: $settings.festiveSnow) {
                            SettingLabel("Snow", systemImage: "snowflake", tint: .cyan)
                        }
                        Toggle(isOn: $settings.festiveLights) {
                            SettingLabel("Fairy Lights", systemImage: "light.max", tint: .orange)
                        }
                        Toggle(isOn: $settings.festiveMusic) {
                            SettingLabel("Christmas on Home", systemImage: "gift.fill", tint: .red)
                        }
                        #if os(iOS)
                        AppIconPicker()
                        #endif
                    } header: {
                        Text("Christmas")
                    } footer: {
                        Text("Until 6 January. Snow falls and settles on Home's covers and the player, drifting the way you tilt your phone; it rests with Reduce Motion or Low Power Mode on. Fairy Lights hang across Home and along the player in the playing song's colours, and flash on its beat once Koda has the whole song. Christmas on Home adds YouTube Music's holiday playlists, your artists' Christmas songs, a Christmas station on Radio and a present that opens on Christmas Eve. None of it shows over a video. With snow on, Koda puts on its Christmas icon once by itself if you use the usual one, and takes it off after 6 January; what you pick here stays.")
                    }
                }

                Section {
                    if Platform.isMac {
                        Button {
                            app.isProfilePresented = false
                            app.requestedMacSection = .lastFM
                        } label: {
                            HStack {
                                SettingLabel("Last.fm", systemImage: "dot.radiowaves.left.and.right", tint: .red)
                                Spacer()
                                Text(app.lastFM.isConnected ? (app.lastFM.isEnabled ? "On" : "Off") : "Not Connected")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    } else {
                        NavigationLink {
                            LastFMSettingsView()
                        } label: {
                            LabeledContent {
                                Text(app.lastFM.isConnected ? (app.lastFM.isEnabled ? "On" : "Off") : "Not Connected")
                            } label: {
                                SettingLabel("Last.fm", systemImage: "dot.radiowaves.left.and.right", tint: .red)
                            }
                        }
                    }
                } header: {
                    Text("Scrobbling")
                }

                Section {
                    Button {
                        tuningTaste = true
                    } label: {
                        SettingLabel("Your Taste", systemImage: "sparkles", tint: .pink)
                    }
                    .foregroundStyle(.primary)
                    Toggle(isOn: $settings.showsMixOnHome) {
                        SettingLabel("Your Mix", systemImage: "square.stack.3d.up.fill", tint: .purple)
                    }
                    Toggle(isOn: $settings.showsChartsOnHome) {
                        SettingLabel("Charts on Home", systemImage: "chart.line.uptrend.xyaxis", tint: .red)
                    }
                } header: {
                    Text("Home")
                }

                Section {
                    Toggle(isOn: $settings.showsRecapOnHome) {
                        SettingLabel("Recap on Home", systemImage: "sparkles.rectangle.stack.fill", tint: .teal)
                    }
                    Toggle(isOn: $settings.recapSound) {
                        SettingLabel("Music in Stories", systemImage: "speaker.wave.2.fill", tint: .pink)
                    }
                    // On only once notifications are allowed; asked as it is turned on.
                    Toggle(isOn: Binding(get: { app.settings.notifiesRecap }, set: { on in
                        let app = app
                        if on {
                            Task {
                                app.settings.notifiesRecap = await RecapNotifications.requestPermission()
                                RecapNotifications.update(app: app)
                            }
                        } else {
                            app.settings.notifiesRecap = false
                            RecapNotifications.update(app: app)
                        }
                    })) {
                        SettingLabel("Monthly Recap", systemImage: "bell.badge.fill", tint: .red)
                    }
                } header: {
                    Text("Recap")
                } footer: {
                    Text("Recap on Home shows last month's Recap in the first week of each month, and the year so far in December. Monthly Recap sends a notification on the first of the month when last month's is ready.")
                }

                Section {
                    NavigationLink {
                        PrivacySettingsView()
                    } label: {
                        SettingLabel("History and Privacy", systemImage: "hand.raised.fill", tint: .teal)
                    }
                    NavigationLink {
                        StorageSettingsView()
                    } label: {
                        SettingLabel("Storage", systemImage: "internaldrive.fill", tint: .gray)
                    }
                    NavigationLink {
                        BackupSettingsView()
                    } label: {
                        SettingLabel("Back Up and Restore", systemImage: "arrow.up.doc.fill", tint: .green)
                    }
                } header: {
                    Text("Your Data")
                }

                Section {
                    LabeledContent("Version", value: AppBuildInfo.versionDescription)
                    UpdateCheckRow()
                    #if os(iOS)
                    NavigationLink("Widget Taps") { WidgetTapsView() }
                    #endif
                    Link(destination: URL(string: "https://github.com/Ivorisnoob/iKoda")!) {
                        Label("Koda on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    Link(destination: URL(string: "https://github.com/Ivorisnoob/Koda")!) {
                        Label("Koda for Android", systemImage: "iphone.gen3")
                    }
                } header: {
                    Text("About")
                } footer: {
                    Text("Unofficial client; not affiliated with YouTube or Google. Lyrics: YouLyPlus, BetterLyrics, LRCLIB. Icon: sameerasw (github.com/sameerasw).")
                }
            }
            .navigationTitle("Settings")
            // Its own sheets: Settings is itself a sheet, which one from the root can't cover.
            .sheet(item: Binding(get: { app.updates.offered }, set: { if $0 == nil { app.updates.dismiss() } })) { release in
                UpdateNoticeView(release: release).appEnvironment(app)
            }
            .sheet(isPresented: $tuningTaste) {
                OnboardingView(start: .taste, music: app.music, library: library).appEnvironment(app)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }
}

/// A setting's name beside a coloured symbol tile, as the Settings app draws them.
struct SettingLabel: View {
    let title: String
    let systemImage: String
    let tint: Color

    init(_ title: String, systemImage: String, tint: Color) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .font(.scaled(.footnote).weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(tint.gradient, in: .rect(cornerRadius: 7, style: .continuous))
        }
    }
}

// MARK: - Lyrics

struct LyricsSettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section {
                ForEach(settings.lyricsSourceOrder) { source in
                    Toggle(isOn: Binding(get: { settings.isEnabled(source) }, set: { settings.setEnabled(source, $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.title)
                            Text(source.detail).font(.scaled(.footnote)).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(settings.isEnabled(source) && settings.lyricsSources.count == 1)
                }
                .onMove { settings.lyricsSourceOrder.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("Sources")
            }

            Section {
                Picker("Text Size", selection: $settings.lyricsSize) {
                    ForEach(AppSettings.LyricsSize.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Word Motion", isOn: $settings.lyricsMotion)
                Toggle("Backing Vocals", isOn: $settings.showsBackingVocals)
                Toggle("Duet Sides", isOn: $settings.duetSides)
            } header: {
                Text("Display")
            }

            Section {
                Button("Look Up Lyrics Again") {
                    Task { await app.lyrics.clearCache() }
                }
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        #endif
        .navigationTitle("Lyrics")
    }
}

// MARK: - History and privacy

struct PrivacySettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var confirm: Confirmation?

    private enum Confirmation: Identifiable {
        case history, searches, stats
        var id: Self { self }
    }

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section {
                Toggle("Save Listening History", isOn: $settings.savesListeningHistory)
                Toggle("Save Search History", isOn: $settings.savesSearchHistory)
            } footer: {
                Text("Listening history also powers recommendations, stats and scrobbling.")
            }
            Section {
                NavigationLink {
                    SuggestLessView()
                } label: {
                    LabeledContent("Suggest Less", value: library.notInterested.isEmpty ? "" : "\(library.notInterested.songs.count + library.notInterested.artists.count)")
                }
            }
            Section {
                Button("Clear Listening History", role: .destructive) { confirm = .history }
                    .disabled(library.recent.isEmpty)
                Button("Clear Search History", role: .destructive) { confirm = .searches }
                    .disabled(library.searches.isEmpty)
                Button("Reset Listening Stats", role: .destructive) { confirm = .stats }
                    .disabled(library.songStats.isEmpty)
            }
        }
        .navigationTitle("History and Privacy")
        .confirmationDialog(title, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible,
                            presenting: confirm) { item in
            Button(buttonTitle(item), role: .destructive) {
                switch item {
                case .history: library.clearHistory()
                case .searches: library.clearSearches()
                case .stats: library.clearStats()
                }
            }
        } message: { item in
            Text(message(item))
        }
    }

    private var title: String {
        switch confirm {
        case .history: "Clear your listening history?"
        case .searches: "Clear your search history?"
        case .stats: "Reset your listening stats?"
        case nil: ""
        }
    }

    private func buttonTitle(_ item: Confirmation) -> String {
        switch item {
        case .history: "Clear History"
        case .searches: "Clear Searches"
        case .stats: "Reset Stats"
        }
    }

    private func message(_ item: Confirmation) -> String {
        switch item {
        case .history: "Recently Played and Quick picks start over. Liked songs and stats stay."
        case .searches: "Recent searches are removed."
        case .stats: "Play counts, listening time and streaks start over. Liked songs and history stay."
        }
    }
}

// MARK: - Storage

struct StorageSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Downloads.self) private var downloads
    @State private var artworkBytes: Int?
    @State private var cacheBytes: Int64?
    @State private var cleared = 0
    @State private var confirmsRemoveAll = false

    var body: some View {
        @Bindable var player = player
        @Bindable var downloads = downloads
        @Bindable var settings = app.settings
        Form {
            Section {
                LabeledContent("Downloads", value: downloads.bytes.formatted(.byteCount(style: .file)))
                Toggle("Download over Mobile Data", isOn: $downloads.allowsCellular)
                Button("Remove All Downloads", role: .destructive) { confirmsRemoveAll = true }
                    .disabled(downloads.songs.isEmpty)
            } header: {
                Text("Downloads")
            }
            Section {
                Toggle("Keep Songs You Play", isOn: $player.cachesWhileStreaming)
                Picker("Up To", selection: $settings.cacheLimit) {
                    ForEach(AppSettings.CacheLimit.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: settings.cacheLimit) { _, limit in
                    downloads.store.cacheLimit = limit.rawValue
                    Task { await measure() }
                }
                LabeledContent("Used") {
                    if let cacheBytes {
                        Text(cacheBytes.formatted(.byteCount(style: .file))).contentTransition(.numericText())
                    } else {
                        ProgressView()
                    }
                }
                Button("Clear Listening Cache", role: .destructive) {
                    downloads.store.clearCache()
                    cleared += 1
                    Task { await measure() }
                }
                .disabled((cacheBytes ?? 0) == 0)
            } header: {
                Text("Listening Cache")
            }
            Section {
                LabeledContent("Artwork and Pages") {
                    if let artworkBytes {
                        Text(artworkBytes.formatted(.byteCount(style: .file)))
                            .contentTransition(.numericText())
                    } else {
                        ProgressView()
                    }
                }
                Button("Clear Artwork and Pages", role: .destructive) {
                    Task {
                        await ImagePipeline.shared.clear()
                        await app.music.clearSavedPages()
                        cleared += 1
                        await measure()
                    }
                }
                .disabled((artworkBytes ?? 0) == 0)
            }
        }
        .navigationTitle("Storage")
        .sensoryFeedback(.success, trigger: cleared)
        .confirmationDialog("Remove all downloads?", isPresented: $confirmsRemoveAll, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) { downloads.removeAll() }
        } message: {
            Text("They'll play from YouTube again, which needs a connection.")
        }
        .task { await measure() }
    }

    private func measure() async {
        let bytes = await ImagePipeline.shared.diskUsage() + app.music.savedPagesSize()
        let store = downloads.store
        let audio = await Task.detached { store.cacheBytes }.value
        withAnimation {
            artworkBytes = bytes
            cacheBytes = audio
        }
    }
}

// MARK: - Backup

/// A library backup as a file for the share sheet and Files.
extension AndroidImportSummary {
    /// What importing takes, said beside the button.
    static let explanation = "Adds to your library without replacing it."

    /// What was added, as one sentence.
    var sentence: String {
        guard !isEmpty else { return "Everything in that backup is already in your library." }
        func count(_ n: Int, _ one: String, _ many: String) -> String? { n > 0 ? "\(n.formatted()) \(n == 1 ? one : many)" : nil }
        let parts = [
            count(likedSongs, "liked song", "liked songs"),
            count(playlists, "playlist", "playlists"),
            count(saved, "saved album or playlist", "saved albums and playlists"),
            count(plays, "play", "plays"),
            count(searches, "search", "searches"),
        ].compactMap { $0 }
        return "Added \(parts.formatted(.list(type: .and)))."
    }
}

extension View {
    /// Picks a Koda for Android backup and adds what Koda can use from it to the library.
    func androidBackupImporter(isPresented: Binding<Bool>, outcome: Binding<String?>) -> some View {
        modifier(AndroidBackupImporter(isPresented: isPresented, outcome: outcome))
    }
}

private struct AndroidBackupImporter: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var outcome: String?
    @Environment(Library.self) private var library

    func body(content: Content) -> some View {
        // Android's backup is a zip, whatever name or extension it arrived with.
        content.fileImporter(isPresented: $isPresented, allowedContentTypes: [.zip, .data]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let backup = try AndroidBackup.read(Data(contentsOf: url))
                outcome = library.importAndroid(backup).sentence
            } catch let error as AndroidBackup.ReadError {
                outcome = error.localizedDescription
            } catch {
                outcome = "Koda couldn't read that file."
            }
        }
    }
}

struct LibraryBackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct BackupSettingsView: View {
    @Environment(Library.self) private var library
    @State private var exportDocument: LibraryBackupDocument?
    @State private var importing = false
    @State private var importingAndroid = false
    @State private var pendingRestore: Data?
    @State private var outcome: String?

    var body: some View {
        Form {
            Section {
                Button {
                    if let data = library.backupData() { exportDocument = LibraryBackupDocument(data: data) }
                } label: {
                    Label("Back Up Library", systemImage: "square.and.arrow.up")
                }
            }
            Section {
                Button {
                    importing = true
                } label: {
                    Label("Restore from Backup", systemImage: "square.and.arrow.down")
                }
            } footer: {
                Text("Replaces your current library.")
            }
            Section {
                // On the button rather than the form: two file importers on one view, and
                // only one of them opens.
                Button {
                    importingAndroid = true
                } label: {
                    Label("Import from Koda for Android", systemImage: "square.and.arrow.down.on.square")
                }
                .androidBackupImporter(isPresented: $importingAndroid, outcome: $outcome)
            } footer: {
                Text(AndroidImportSummary.explanation)
            }
        }
        .navigationTitle("Back Up and Restore")
        .fileExporter(isPresented: Binding(get: { exportDocument != nil }, set: { if !$0 { exportDocument = nil } }),
                      document: exportDocument, contentType: .json,
                      defaultFilename: "Koda Library \(Date().formatted(.iso8601.year().month().day()))") { result in
            if case .success = result { outcome = "Your library is backed up." }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) {
                pendingRestore = data
            } else {
                outcome = "Koda couldn't read that file."
            }
        }
        .confirmationDialog("Replace your library with this backup?", isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
                            titleVisibility: .visible) {
            Button("Replace Library", role: .destructive) {
                guard let data = pendingRestore else { return }
                do {
                    try library.restore(from: data)
                    outcome = "Your library is restored."
                } catch {
                    outcome = error.localizedDescription
                }
            }
        } message: {
            Text("What is in your library now is replaced.")
        }
        .alert(outcome ?? "", isPresented: Binding(get: { outcome != nil }, set: { if !$0 { outcome = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }
}

/// Check for Updates in the About section, with the answer beside it; a release found opens the
/// update notice.
private struct UpdateCheckRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            Task { await app.updates.check(asked: true) }
        } label: {
            LabeledContent("Check for Updates") {
                switch app.updates.phase {
                case .checking: ProgressView()
                case .upToDate: Text("Up to Date")
                case .failed: Text("Couldn't Check")
                default: EmptyView()
                }
            }
        }
        .disabled(app.updates.phase == .checking)
    }
}
