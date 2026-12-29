import KodaCore
import SwiftUI

/// The small E after the title of an explicit song or album, as Music shows it. It takes its size
/// from the title's own font, so it grows with Dynamic Type and Interface Size.
struct ExplicitBadge: View {
    var body: some View {
        Image(systemName: "e.square.fill")
            .imageScale(.small)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Explicit")
    }
}

/// A song's or album's title with its badge. Style it as the `Text` it stands in for: a title too
/// long for its space is cut short, and the badge stays. With a `wrappedBadge` it is shown whole
/// instead, on as many lines as it needs, with the badge after its last word.
///
/// Given the song itself, one that came without a badge is looked up while it is on screen, and
/// its badge appears when it is known (`ExplicitMarks`). The row never waits for that.
struct ExplicitTitle: View {
    let title: String
    let isExplicit: Bool?
    var song: Song?
    var wrappedBadge: Font?
    @Environment(ExplicitMarks.self) private var marks: ExplicitMarks?

    init(_ title: String, isExplicit: Bool?, song: Song? = nil) {
        self.title = title
        self.isExplicit = isExplicit
        self.song = song
    }

    init(_ song: Song) {
        self.init(song.title, isExplicit: song.isExplicit, song: song)
    }

    /// A song shows the badge; albums only ever have their own.
    init(_ item: MusicItem) {
        if case .song(let song) = item { self.init(song) } else { self.init(item.title, isExplicit: item.isExplicit) }
    }

    private var showsBadge: Bool {
        if isExplicit == true { return true }
        guard let song, let marks else { return false }
        return marks.isExplicit(song)
    }

    var body: some View {
        Group {
            if let wrappedBadge {
                Text.pageTitle(title, isExplicit: showsBadge, badge: wrappedBadge)
            } else {
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(title)
                    if showsBadge { ExplicitBadge() }
                }
            }
        }
        .onChange(of: song?.id, initial: true) {
            if let song { marks?.want(song) }
        }
    }
}

extension ExplicitTitle {
    /// Whole, however long.
    func wrapped(badge: Font) -> ExplicitTitle {
        var title = self
        title.wrappedBadge = badge
        return title
    }
}

extension Text {
    /// A page's large title, which wraps: the badge follows its last word, where one beside the
    /// text would sit out at the edge of the longest line.
    static func pageTitle(_ title: String, isExplicit: Bool?, badge: Font) -> Text {
        guard isExplicit == true else { return Text(title) }
        let mark: Text = Text(Image(systemName: "e.square.fill"))
            .font(badge)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Explicit")
        // A space that doesn't break, so the badge is never alone on a line.
        return Text("\(Text(verbatim: title))\u{00A0}\(mark)")
    }
}
