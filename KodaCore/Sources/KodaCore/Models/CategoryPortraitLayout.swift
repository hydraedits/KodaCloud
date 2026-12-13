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

    public static func frame(image: CGSize, container: CGSize, protected area: CGRect?) -> CGRect {
        guard image.width > 0, image.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let region = area?.intersection(unit)
        let focus = region.flatMap { $0.isNull || $0.isEmpty ? nil : $0 } ?? unit
        let fill = max(container.width / image.width, container.height / image.height)
        let scale = min(fill, container.width / (image.width * focus.width), container.height / (image.height * focus.height))
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        func origin(_ length: CGFloat, _ viewport: CGFloat, _ center: CGFloat) -> CGFloat {
            if length < viewport { return (viewport - length) / 2 }
            return min(0, max(viewport - length, viewport / 2 - center * length))
        }
        return CGRect(x: origin(size.width, container.width, focus.midX),
                      y: origin(size.height, container.height, focus.midY), width: size.width, height: size.height)
    }
}
