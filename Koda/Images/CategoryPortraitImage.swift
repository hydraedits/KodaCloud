import KodaCore
import SwiftUI
import Vision

/// Face detection chooses a safe crop; a soft extension fills any space needed to preserve a group.
struct CategoryPortraitImage: View {
    let artwork: Artwork
    /// The tile's place on its page, when its portraits should appear in reading order.
    var order: Int? = nil
    /// Nothing answered at its address: looks for the artist's portrait now.
    var missing: (() async -> Void)? = nil
    @Environment(\.displayScale) private var scale
    /// The picture and where its faces are arrive together, so it's placed once and fades in
    /// already cropped, rather than appearing and then jumping to its final crop.
    @State private var loaded: Loaded?

    typealias Loaded = (image: PlatformImage, area: CGRect?)
    /// Portraits already placed once. A tile made again (the Search categories come back after a
    /// search, or scroll back into view) shows its portrait at once: fading in again, the colour
    /// under it washed every tile, and the tiles filled in one by one.
    @MainActor private static var shown: [URL: Loaded] = [:]

    private var url: URL { CategoryPortraitLayout.imageURL(for: artwork, pixels: Int(240 * scale)) }

    var body: some View {
        GeometryReader { geometry in
            if let loaded = Self.shown[url] ?? loaded {
                let frame = CategoryPortraitLayout.frame(image: loaded.image.size, container: geometry.size, protected: loaded.area)
                Image(platformImage: loaded.image).resizable()
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    .clipped()
                    // Only a fresh download fades in. A known portrait is there with its tile, even
                    // when the tile is made inside an animation (the Search categories coming back).
                    .transition(self.loaded == nil ? .identity : .opacity)
            }
        }
        .task(id: artwork) {
            defer { if let order { PortraitSequence.shared.done(order) } }
            let url = url
            if let known = Self.shown[url] { loaded = known; return }
            let (found, downloaded) = await Self.place(url, scale: scale)
            guard !Task.isCancelled else { return }
            guard let placed = found else { await missing?(); return }
            // Seen on an earlier launch, it is on disk with its faces already found, and simply
            // there: taking turns and fading in are for portraits that had to be fetched.
            if let order, downloaded { await PortraitSequence.shared.turn(order) }
            guard !Task.isCancelled else { return }
            Self.shown[url] = placed
            withAnimation(downloaded ? .easeOut(duration: 0.25) : nil) { loaded = placed }
        }
        .accessibilityHidden(true)
    }

    private static func place(_ url: URL, scale: CGFloat, ahead: Bool = false) async -> (Loaded?, downloaded: Bool) {
        let (image, downloaded) = await ImagePipeline.shared.load(url, pixels: Int(240 * scale), keeps: false, ahead: ahead)
        guard let image else { return (nil, downloaded) }
        return ((image, await PortraitFaces.shared.area(for: url, image: image)), downloaded)
    }

    /// Gets a portrait ready before its tile exists, decoded and placed, to be there in the tile's
    /// first frame. `downloads` off takes only one that is on disk.
    static func prepare(_ artwork: Artwork, scale: CGFloat, downloads: Bool) async {
        let url = CategoryPortraitLayout.imageURL(for: artwork, pixels: Int(240 * scale))
        guard shown[url] == nil else { return }
        if !downloads, await !ImagePipeline.shared.isOnDisk(url) { return }
        guard let placed = await place(url, scale: scale, ahead: true).0 else { return }
        shown[url] = placed
    }

}

/// Tiles asked for together show their portraits in reading order. A list makes its rows bottom
/// first, so shown as they finished, a freshly opened Search page filled in from the bottom up.
@MainActor final class PortraitSequence {
    static let shared = PortraitSequence()
    private var pending = Set<Int>()

    func ask(_ order: Int) { pending.insert(order) }
    func done(_ order: Int) { pending.remove(order) }

    /// Waits for the tiles before this one, but not long: one slow portrait mustn't hold the rest.
    func turn(_ order: Int) async {
        let start = ContinuousClock.now
        while let first = pending.min(), first < order, !Task.isCancelled,
              ContinuousClock.now - start < .milliseconds(300) {
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
}

private actor PortraitFaces {
    static let shared = PortraitFaces()
    private static let snapshot = "category-portrait-faces-v1"
    /// Where each portrait's faces are, empty when it has none. Kept between launches: a run's
    /// first search loads Vision's model, which held every portrait up for most of a second.
    private lazy var areas = Snapshot.load([String: [CGRect]].self, Self.snapshot) ?? [:]

    func area(for url: URL, image: PlatformImage) -> CGRect? {
        if let portrait = CategoryPortraitTable.portrait(at: url) { return portrait.face }
        if let known = areas[url.absoluteString] { return known.first }
        guard let image = image.cgImage else { return nil }
        // A search that couldn't run says nothing about the picture: the next look tries again.
        guard let found = search(image) else { return nil }
        areas[url.absoluteString] = found
        Snapshot.save(areas, Self.snapshot)
        return found.first
    }

    /// The area around every face, or nothing without any; nil when Vision failed.
    private func search(_ image: CGImage) -> [CGRect]? {
        let request = VNDetectFaceRectanglesRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil,
              let faces = request.results else { return nil }
        guard !faces.isEmpty else { return [] }
        var union = CGRect.null
        for face in faces {
            let box = face.boundingBox
            // Vision reports bottom-left coordinates; protect hair and chin as well as the face.
            let top = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
            union = union.union(top.insetBy(dx: -top.width * 0.25, dy: -top.height * 0.5))
        }
        return [union.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))]
    }
}
