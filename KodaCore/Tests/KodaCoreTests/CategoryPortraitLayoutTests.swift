import Foundation
import Testing
@testable import KodaCore

@Suite struct CategoryPortraitLayoutTests {
    private let image = CGSize(width: 500, height: 500)
    private let card = CGSize(width: 190, height: 112)

    @Test func missingFaceDetectionStillFillsTheCard() {
        assertFills(CategoryPortraitLayout.frame(image: image, container: card, protected: nil))
    }
    @Test func widePicturesFillTheCard() {
        assertFills(CategoryPortraitLayout.frame(image: CGSize(width: 1600, height: 500), container: card, protected: nil))
    }
    @Test func highFacesKeepTheirHeadroomInsideTheCard() {
        let protected = CGRect(x: 0.25, y: 0, width: 0.5, height: 0.45)
        assertVisible(protected)
    }
    @Test func lowFacesKeepTheirHeadroomInsideTheCard() {
        assertVisible(CGRect(x: 0.2, y: 0.55, width: 0.5, height: 0.45))
    }
    @Test func groupsTooTallToFitStillFillAndKeepTheTopsOfTheirHeads() {
        let protected = CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
        let frame = CategoryPortraitLayout.frame(image: image, container: card, protected: protected)
        assertFills(frame)
        #expect(frame.minY + protected.minY * frame.height >= -0.001)
    }
    @Test func invalidDimensionsCannotProduceInfiniteOffsets() {
        #expect(CategoryPortraitLayout.frame(image: .zero, container: card, protected: nil) == .zero)
        #expect(CategoryPortraitLayout.frame(image: image, container: .zero, protected: nil) == .zero)
    }
    @Test func artistProxyRequestsDoNotCropTheSourceBeforeFaceDetection() {
        let url = URL(string: "https://lh3.googleusercontent.com/opaque-s999-token=w544-h544-c-k-c0x00ffffff-no-rj")!
        let art = Artwork(url: url)
        #expect(CategoryPortraitLayout.imageURL(for: art, pixels: 720).absoluteString == "https://lh3.googleusercontent.com/opaque-s999-token=w720-l90-rj")
    }
    @Test func otherArtworkHostsArePreserved() {
        let url = URL(string: "https://example.com/portrait.jpg?size=500")!
        #expect(CategoryPortraitLayout.imageURL(for: Artwork(url: url), pixels: 720) == url)
    }
    private func assertFills(_ frame: CGRect) {
        #expect(frame.minX <= 0.001 && frame.minY <= 0.001)
        #expect(frame.maxX >= card.width - 0.001 && frame.maxY >= card.height - 0.001)
    }
    private func assertVisible(_ area: CGRect) {
        let frame = CategoryPortraitLayout.frame(image: image, container: card, protected: area)
        let visible = CGRect(x: frame.minX + area.minX * frame.width, y: frame.minY + area.minY * frame.height,
                             width: area.width * frame.width, height: area.height * frame.height)
        #expect(visible.minX >= -0.001 && visible.maxX <= card.width + 0.001)
        #expect(visible.minY >= -0.001 && visible.maxY <= card.height + 0.001)
    }
}
