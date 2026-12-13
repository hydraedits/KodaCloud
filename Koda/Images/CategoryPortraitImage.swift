import KodaCore
import SwiftUI
import Vision

/// Face detection chooses a safe crop; a soft extension fills any space needed to preserve a group.
struct CategoryPortraitImage: View {
    let artwork: Artwork
    @Environment(\.displayScale) private var scale
    @State private var image: PlatformImage?
    @State private var protectedArea: CGRect?

    var body: some View {
        GeometryReader { geometry in
            if let image {
                let frame = CategoryPortraitLayout.frame(image: image.size, container: geometry.size, protected: protectedArea)
                let extended = frame.width < geometry.size.width - 1 || frame.height < geometry.size.height - 1
                ZStack(alignment: .topLeading) {
                    Image(platformImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .blur(radius: 18).scaleEffect(1.15)
                    Image(platformImage: image).resizable()
                        .frame(width: frame.width, height: frame.height)
                        .mask { Rectangle().padding(extended ? 5 : 0).blur(radius: extended ? 8 : 0) }
                        .offset(x: frame.minX, y: frame.minY)
                }
                .frame(width: geometry.size.width, height: geometry.size.height).clipped()
            }
        }
        .task(id: artwork) {
            let pixels = Int(240 * scale)
            let url = CategoryPortraitLayout.imageURL(for: artwork, pixels: pixels)
            guard let loaded = await ImagePipeline.shared.image(url, pixels: pixels), !Task.isCancelled else { return }
            image = loaded
            if let cgImage = loaded.cgImage {
                let area = await PortraitFaces.shared.area(for: url, image: cgImage)
                guard !Task.isCancelled else { return }
                protectedArea = area
            }
        }
        .accessibilityHidden(true)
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
