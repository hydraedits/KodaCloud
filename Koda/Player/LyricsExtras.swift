import KodaCore
import SwiftUI
import Translation
import os

/// Untimed lyrics stay readable from the top, without a current line, seeking or Follow.
struct PlainLyrics: View {
    let text: String
    var languageHint: String? = nil
    @Environment(AppModel.self) private var app
    @State private var readingLine: Int?

    private var lines: [LyricLine] {
        text.components(separatedBy: .newlines).enumerated().map {
            LyricLine(id: $0.offset, time: 0, text: $0.element)
        }
    }

    var body: some View {
        let lines = lines
        let style = LyricsStyle(app.settings)
        LyricsExtras(lines: lines, horizontalInset: 8, languageHint: languageHint) { extras in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    ForEach(lines) { line in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(line.text.isEmpty ? " " : line.text).font(style.font)
                            if let extra = extras[line.id] {
                                Text(extra).font(style.extraFont).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 12)
            }
            .defaultScrollAnchor(.top)
            .scrollPosition(id: $readingLine, anchor: .top)
            .scrollIndicators(.hidden)
        }
    }
}

/// Shared by plain and timed lyrics. Saved preferences may use installed languages silently;
/// only choosing Translation here can create a session allowed to ask for a download.
struct LyricsExtras<Content: View>: View {
    let lines: [LyricLine]
    let horizontalInset: CGFloat
    var languageHint: String? = nil
    @ViewBuilder var content: ([Int: String]) -> Content
    @Environment(AppModel.self) private var app
    @State private var language: String?
    @State private var availability: LanguageAvailability.Status?
    @State private var pronunciations: [Int: String] = [:]
    @State private var translations: [Int: String] = [:]
    @State private var translating: TranslationSession.Configuration?
    @State private var generation = UUID()

    private static var listenerLanguage: Locale.Language {
        Locale.preferredLanguages.first.map(Locale.Language.init(identifier:)) ?? Locale.current.language
    }

    private var canTranslate: Bool {
        guard let language, let code = Locale.Language(identifier: language).languageCode else { return false }
        return code != Self.listenerLanguage.languageCode && availability != nil && availability != .unsupported
    }

    private var choices: [AppSettings.LyricsExtra] {
        AppSettings.LyricsExtra.allCases.filter {
            switch $0 {
            case .off: true
            case .translation: canTranslate
            case .pronunciation: !pronunciations.isEmpty
            }
        }
    }

    private var extraLines: [Int: String] {
        switch app.settings.lyricsExtra {
        case .off: [:]
        case .translation: canTranslate ? translations : [:]
        case .pronunciation: pronunciations
        }
    }

    private nonisolated struct AutomaticRequest: Equatable {
        let lines: [LyricLine]
        let language: String?
        let choice: AppSettings.LyricsExtra
        let installed: Bool
        let explicitlyRequested: Bool
    }

    private nonisolated struct LanguageRequest: Equatable {
        let lines: [LyricLine]
        let hint: String?
    }

    var body: some View {
        content(extraLines)
            .overlay(alignment: .bottomLeading) {
                if choices.count > 1 { extraMenu }
            }
            .animation(.smooth, value: app.settings.lyricsExtra)
            .task(id: LanguageRequest(lines: lines, hint: languageHint)) { await readLanguage() }
            .task(id: AutomaticRequest(lines: lines, language: language, choice: app.settings.lyricsExtra,
                                       installed: availability == .installed, explicitlyRequested: translating != nil)) {
                guard app.settings.lyricsExtra == .translation, canTranslate, availability == .installed,
                      translating == nil, let language else { return }
                let token = UUID()
                generation = token
                let found = await LyricTranslation.installed(lines, source: Locale.Language(identifier: language), target: Self.listenerLanguage)
                guard !Task.isCancelled, generation == token else { return }
                translations = found
            }
            .onChange(of: app.settings.lyricsExtra) { _, choice in
                if choice != .translation {
                    generation = UUID()
                    translating = nil
                }
            }
            .translationTask(translating, action: LyricTranslation.requested(lines, into: $translations,
                                                                 generation: generation, current: $generation))
    }

    private var extraMenu: some View {
        Menu {
            // Buttons also allow an explicit retry of the already-selected mode after cancelling.
            ForEach(choices) { choice in
                Button { choose(choice) } label: {
                    Label(choice.title, systemImage: choice == app.settings.lyricsExtra ? "checkmark" : choice.systemImage)
                }
            }
        } label: {
            Image(systemName: "translate")
                .font(.scaled(.footnote).weight(.semibold))
                .frame(width: 34, height: 34)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .padding(.vertical, 8)
        .padding(.horizontal, horizontalInset)
        .accessibilityLabel("Translation and Pronunciation")
    }

    private func choose(_ choice: AppSettings.LyricsExtra) {
        app.settings.lyricsExtra = choice
        generation = UUID()
        guard choice == .translation, canTranslate, let language else {
            translating = nil
            return
        }
        // Keep this document's existing result while an explicit retry runs.
        if translating != nil {
            translating?.invalidate()
        } else {
            translating = TranslationSession.Configuration(source: Locale.Language(identifier: language), target: Self.listenerLanguage)
        }
    }

    private func readLanguage() async {
        generation = UUID()
        language = nil
        availability = nil
        translations = [:]
        pronunciations = [:]
        translating = nil
        let texts = lines.map(\.text)
        let hint = languageHint
        let ids = lines.map(\.id)
        let (found, said) = await Task.detached(priority: .userInitiated) { () -> (String?, [Int: String]) in
            let language = LyricsRomanizer.language(of: texts, hint: hint)
            guard LyricsRomanizer.needsRomanization(texts) else { return (language, [:]) }
            var said: [Int: String] = [:]
            for (id, text) in zip(ids, texts) {
                if let latin = LyricsRomanizer.romanize(text, language: language) { said[id] = latin }
            }
            return (language, said)
        }.value
        guard !Task.isCancelled else { return }
        var status: LanguageAvailability.Status?
        if let found, Locale.Language(identifier: found).languageCode != Self.listenerLanguage.languageCode {
            status = await LanguageAvailability().status(from: Locale.Language(identifier: found), to: Self.listenerLanguage)
        }
        guard !Task.isCancelled else { return }
        language = found
        availability = status
        pronunciations = said
    }

}

/// Translation sessions stay on the concurrent executor. The UI-managed session only prepares
/// explicitly requested languages; all lyric text uses an installed-only session.
private nonisolated enum LyricTranslation {
    @concurrent static func installed(_ lines: [LyricLine], source: Locale.Language, target: Locale.Language) async -> [Int: String] {
        let session = TranslationSession(installedSource: source, target: target)
        let requests = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.id)) }
        guard !requests.isEmpty else { return [:] }
        do {
            try Task.checkCancellation()
            let responses = try await session.translations(from: requests)
            try Task.checkCancellation()
            let found = responses.reduce(into: [Int: String]()) { found, response in
                if let id = response.clientIdentifier.flatMap(Int.init) { found[id] = response.targetText }
            }
            return Lyrics.translationExtras(found, for: lines)
        } catch {
            TranslationLog.logger.debug("Lyrics translation stopped: \(error.localizedDescription, privacy: .private)")
            return [:]
        }
    }

    static func requested(_ lines: [LyricLine], into store: Binding<[Int: String]>,
                          generation: UUID, current: Binding<UUID>) -> @concurrent (TranslationSession) async -> Void {
        { @concurrent session in
            do {
                try Task.checkCancellation()
                try await session.prepareTranslation()
                try Task.checkCancellation()
                guard let source = session.sourceLanguage, let target = session.targetLanguage else { return }
                let found = await installed(lines, source: source, target: target)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard current.wrappedValue == generation else { return }
                    withAnimation(.smooth) { store.wrappedValue = found }
                }
            } catch {
                // A declined download ends this attempt, instead of retrying the prompt per line.
                // Selecting Translation in the menu again explicitly starts one new attempt.
                TranslationLog.logger.debug("Lyrics translation preparation stopped: \(error.localizedDescription, privacy: .private)")
            }
        }
    }
}

private nonisolated enum TranslationLog {
    static let logger = Logger(subsystem: "Koda", category: "Translation")
}
