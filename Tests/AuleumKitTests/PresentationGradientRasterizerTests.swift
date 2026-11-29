import CoreGraphics
import Testing
@testable import AuleumKit

@Suite("Presentation gradient rasterizer")
struct PresentationGradientRasterizerTests {
    @Test("large views are capped while keeping the aspect ratio")
    func capsLargeImages() throws {
        let image = try #require(
            PresentationGradientRasterizer.image(
                size: CGSize(width: 4000, height: 3000),
                scale: 2
            ) { _ in }
        )
        #expect(image.width == 2048)
        #expect(image.height == 1536)
        #expect(image.bitsPerComponent == 8)
    }

    @Test("small views render at the backing scale")
    func usesBackingScale() throws {
        let image = try #require(
            PresentationGradientRasterizer.image(
                size: CGSize(width: 400, height: 300),
                scale: 2
            ) { _ in }
        )
        #expect(image.width == 800)
        #expect(image.height == 600)
    }

    @Test("empty sizes produce no image")
    func rejectsEmptySize() {
        #expect(
            PresentationGradientRasterizer.image(size: .zero, scale: 2) { _ in }
                == nil
        )
    }
}
