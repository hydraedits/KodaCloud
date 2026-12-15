import KodaCore
import SwiftUI
import Vision

/// Face detection chooses a safe crop; a soft extension fills any space needed to preserve a group.
struct CategoryPortraitImage: View {
    let artwork: Artwork
    /// The tile's place on its page, when its portraits should appear in reading order.
    var order: Int? = nil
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
            let pixels = Int(240 * scale)
            let url = url
            if let known = Self.shown[url] { loaded = known; return }
            guard let image = await ImagePipeline.shared.image(url, pixels: pixels), !Task.isCancelled else { return }
            var area: CGRect?
            if let cgImage = image.cgImage { area = await PortraitFaces.shared.area(for: url, image: cgImage) }
            if let order { await PortraitSequence.shared.turn(order) }
            guard !Task.isCancelled else { return }
            Self.shown[url] = (image, area)
            withAnimation(.easeOut(duration: 0.35)) { loaded = (image, area) }
        }
        .accessibilityHidden(true)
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
              ContinuousClock.now - start < .milliseconds(1500) {
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
}

private actor PortraitFaces {
    static let shared = PortraitFaces()
    private var checked = Set<URL>()
    private var areas: [URL: CGRect] = [:]

    func area(for url: URL, image: CGImage) -> CGRect? {
        if checked.contains(url) { return areas[url] }
        checked.insert(url)
        let request = VNDetectFaceRectanglesRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil,
              let faces = request.results, !faces.isEmpty else { return nil }
        var union = CGRect.null
        for face in faces {
            let box = face.boundingBox
            // Vision reports bottom-left coordinates; protect hair and chin as well as the face.
            let top = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
            union = union.union(top.insetBy(dx: -top.width * 0.25, dy: -top.height * 0.5))
        }
        let area = union.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        areas[url] = area
        return area
    }
}
