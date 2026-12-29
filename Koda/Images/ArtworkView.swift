import KodaCore
import SwiftUI

/// Cover art at a fixed size: square, rounded, or a circle for artists.
///
/// A video thumbnail (16:9) is cropped to the square, so every row and card
/// keeps the same shape whatever YouTube served.
struct ArtworkView: View {
    var artwork: Artwork?
    var size: CGFloat
    var cornerRadius: CGFloat = 8
    var circle = false
    /// Fill whatever frame it is given instead of `size`, which then only sets the pixels loaded.
    var fillsFrame = false
    /// Off over another picture: nothing is drawn until this one has loaded.
    var showsPlaceholder = true
    var playbackPreview = false
    var previewOnly = false
    /// It is also drawn far smaller than the picture loaded for it, as the player's cover is over the queue.
    var shrinks = false

    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var colorScheme
    @State private var image: PlatformImage?
    @State private var loadedURL: URL?

    private struct Request: Equatable {
        let url: URL?
        let previewOnly: Bool
    }

    private var pixels: Int { Int((size * scale).rounded(.up)) }
    private var url: URL? { artwork?.url(pixels: max(pixels, 120)) }
    /// Until the right size has loaded, the same picture at another: a page's cover starts as the
    /// card it opened from, where a grey square used to flash halfway through the zoom (#67).
    private var shown: PlatformImage? {
        guard let url else { return nil }
        if loadedURL == url, let image { return image }
        return ImagePipeline.shared.cachedAtAnySize(url)
    }

    var body: some View {
        let shown = self.shown
        // The frame is laid out by a plain shape; the image is an overlay cropped to it. A
        // scaled-to-fill image laid out directly reports its own, wider size, which pushed a
        // video's 16:9 thumbnail out past the frame's leading edge.
        Rectangle()
            .fill(showsPlaceholder ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
            .overlay {
                if shown == nil, showsPlaceholder {
                    Image(systemName: circle ? "music.mic" : "music.note")
                        .font(.scaledSystem(size: size * 0.3, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            .overlay {
                if let shown {
                    picture(shown)
                        // A video's thumbnail is 4:3 with the 16:9 picture letterboxed inside: enlarged
                        // to the picture's height, the bars fall outside the square instead of edging it.
                        .scaleEffect(Self.isLetterboxed(shown, url: url) ? 4.0 / 3.0 : 1)
                        .transition(.opacity)
                }
            }
            .frame(width: fillsFrame ? nil : size, height: fillsFrame ? nil : size)
            .frame(maxWidth: fillsFrame ? .infinity : nil, maxHeight: fillsFrame ? .infinity : nil)
            .clipShape(shape)
        // A hairline so a white cover keeps its edge on a white page. Black, and only in light
        // mode: drawn in the primary colour it was a bright ring around dark covers in dark mode.
        .overlay {
            if colorScheme == .light { shape.strokeBorder(.black.opacity(0.08), lineWidth: 0.5) }
        }
        // A warmed preview is already visible via `shown`. If missing, request a
        // small cover straight away and wait to sharpen it until the scale settles.
        .task(id: Request(url: url, previewOnly: previewOnly)) {
            guard let url else {
                image = nil
                return
            }
            if previewOnly, ImagePipeline.shared.cachedAtAnySize(url) != nil { return }
            if let hit = ImagePipeline.shared.cached(url, pixels: pixels) {
                loadedURL = url
                image = hit
                return
            }
            // Use the same small request as Up Next and the Lock Screen, then
            // sharpen the cover in place. A late full-size image can't replace
            // the selection that superseded it.
            if playbackPreview, pixels > 320, let previewURL = artwork?.url(pixels: 320),
               let preview = await ImagePipeline.shared.image(previewURL, pixels: 320, playback: true) {
                guard !Task.isCancelled else { return }
                loadedURL = url
                image = preview
            }
            guard !previewOnly, !Task.isCancelled else { return }
            // Nothing in memory, as after a relaunch: the picture small, if that much is on disk,
            // while the right size downloads.
            if ImagePipeline.shared.cachedAtAnySize(url) == nil, let small = await ImagePipeline.shared.standIn(url, pixels: pixels) {
                guard !Task.isCancelled else { return }
                loadedURL = url
                image = small
            }
            // Between two sizes of the same picture a fade only lets the grey behind them through:
            // with each new song the cover went a quarter darker and back as its sharp one arrived.
            let changes = !(loadedURL == url && image != nil) && ImagePipeline.shared.cachedAtAnySize(url) == nil
            let (loaded, downloaded) = await ImagePipeline.shared.load(url, pixels: pixels)
            guard !Task.isCancelled else { return }
            // One that was on disk is just there. Fading in made covers already on the phone look
            // as though they were being fetched.
            let fades = changes && (image != nil || downloaded)
            withAnimation(fades ? .easeOut(duration: 0.2) : nil) {
                loadedURL = url
                image = loaded
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func picture(_ image: PlatformImage) -> some View {
        if shrinks {
            #if os(iOS)
            ShrinkingImage(image: image)
            #else
            Image(platformImage: image).resizable().interpolation(.high).scaledToFill()
            #endif
        } else {
            Image(platformImage: image).resizable().scaledToFill()
        }
    }

    /// YouTube's video thumbnails (i.ytimg.com) come 4:3, with black bars above and below the picture.
    static func isLetterboxed(_ image: PlatformImage, url: URL?) -> Bool {
        guard let host = url?.host(), host.contains("ytimg.com"), image.size.height > 0 else { return false }
        return abs(image.size.width / image.size.height - 4.0 / 3.0) < 0.02
    }

    private var shape: AnyInsettableShape {
        circle ? AnyInsettableShape(Circle()) : AnyInsettableShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

#if os(iOS)
/// A picture that stays clean at a fraction of its size.
///
/// Core Animation looks at four of a picture's pixels for each one on screen. At a sixth of its size
/// that passes over most of them, and which ones changes with every frame: fine detail turned into
/// stripes that shimmered as the cover shrank. `trilinear` has it make smaller copies and draw from
/// the nearest. SwiftUI's own `interpolation(.high)` left about half of the stripes.
private struct ShrinkingImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.layer.minificationFilter = .trilinear
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        if view.image !== image { view.image = image }
    }

    /// The frame it is given, never the picture's own size.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }
}
#endif

/// A type-erased insettable shape, so one view can be clipped by a circle or a rounded square.
nonisolated struct AnyInsettableShape: InsettableShape {
    private let pathBuilder: @Sendable (CGRect) -> Path
    private let insetBuilder: @Sendable (CGFloat) -> AnyInsettableShape

    init<S: InsettableShape>(_ shape: S) {
        pathBuilder = { shape.path(in: $0) }
        insetBuilder = { AnyInsettableShape(shape.inset(by: $0)) }
    }

    func path(in rect: CGRect) -> Path { pathBuilder(rect) }
    func inset(by amount: CGFloat) -> AnyInsettableShape { insetBuilder(amount) }
}
