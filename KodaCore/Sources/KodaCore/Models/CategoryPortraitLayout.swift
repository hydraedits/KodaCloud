import Foundation

/// Position a portrait without cropping the protected head/face area. Empty margins can use a soft backdrop.
public enum CategoryPortraitLayout {
    /// Artist thumbnails often ask Google's proxy for a square crop. Fetch the original aspect ratio first.
    public static func imageURL(for artwork: Artwork, pixels: Int) -> URL {
        let url = artwork.url
        guard let host = url.host(), host.hasSuffix(".googleusercontent.com") || host.hasSuffix(".ggpht.com"),
              let separator = url.absoluteString.lastIndex(of: "=") else { return artwork.url(pixels: pixels) }
        return URL(string: String(url.absoluteString[..<separator]) + "=w\(max(120, pixels))-l90-rj") ?? url
    }

    /// The picture always fills the card edge to edge, cropped, never letterboxed. Faces, when
    /// found, are centred in what's kept; when they can't all fit, the tops of their heads stay in.
    public static func frame(image: CGSize, container: CGSize, protected area: CGRect?) -> CGRect {
        guard image.width > 0, image.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let region = area?.intersection(unit)
        let focus = region.flatMap { $0.isNull || $0.isEmpty ? nil : $0 }
        let scale = max(container.width / image.width, container.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        func origin(_ length: CGFloat, _ viewport: CGFloat, _ low: CGFloat, _ high: CGFloat, keepsStart: Bool) -> CGFloat {
            let span = (high - low) * length
            let target = span <= viewport || !keepsStart ? viewport / 2 - (low + high) / 2 * length : -low * length
            return min(0, max(viewport - length, target))
        }
        return CGRect(x: origin(size.width, container.width, focus?.minX ?? 0, focus?.maxX ?? 1, keepsStart: false),
                      y: origin(size.height, container.height, focus?.minY ?? 0, focus?.maxY ?? 1, keepsStart: true),
                      width: size.width, height: size.height)
    }
}
