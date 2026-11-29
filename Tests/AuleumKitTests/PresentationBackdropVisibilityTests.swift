import Testing
@testable import AuleumKit

@Suite("Presentation backdrop visibility")
struct PresentationBackdropVisibilityTests {
    @Test("Image backs the video until the first frame is ready")
    func imageFallback() {
        let waiting = PresentationBackdropVisibility.resolve(
            hasImage: true,
            hasVideo: true,
            videoReady: false,
            ambientEnabled: false,
            usesDefaultBackdrop: true
        )
        #expect(waiting.showsImage)
        #expect(waiting.showsVideo)
        #expect(!waiting.showsAmbient)
        #expect(!waiting.showsDefault)
        #expect(waiting.showsShade)

        let ready = PresentationBackdropVisibility.resolve(
            hasImage: true,
            hasVideo: true,
            videoReady: true,
            ambientEnabled: false,
            usesDefaultBackdrop: true
        )
        #expect(!ready.showsImage)
        #expect(ready.showsVideo)
        #expect(!ready.showsDefault)
        #expect(ready.showsShade)
    }

    @Test("Default backdrop fills in until the video is ready")
    func defaultFallback() {
        let waiting = PresentationBackdropVisibility.resolve(
            hasImage: false,
            hasVideo: true,
            videoReady: false,
            ambientEnabled: false,
            usesDefaultBackdrop: true
        )
        #expect(!waiting.showsImage)
        #expect(waiting.showsVideo)
        #expect(waiting.showsDefault)
        #expect(waiting.showsShade)

        let ready = PresentationBackdropVisibility.resolve(
            hasImage: false,
            hasVideo: true,
            videoReady: true,
            ambientEnabled: false,
            usesDefaultBackdrop: true
        )
        #expect(!ready.showsDefault)
        #expect(ready.showsVideo)
    }

    @Test("Ambient backdrop is used until the video is ready")
    func ambientFallback() {
        let waiting = PresentationBackdropVisibility.resolve(
            hasImage: false,
            hasVideo: true,
            videoReady: false,
            ambientEnabled: true,
            usesDefaultBackdrop: true
        )
        #expect(waiting.showsAmbient)
        #expect(!waiting.showsDefault)

        let ready = PresentationBackdropVisibility.resolve(
            hasImage: false,
            hasVideo: true,
            videoReady: true,
            ambientEnabled: true,
            usesDefaultBackdrop: true
        )
        #expect(!ready.showsAmbient)
        #expect(!ready.showsDefault)
        #expect(ready.showsVideo)
    }

    @Test("Image outranks ambient and default without video")
    func imagePrecedence() {
        let layers = PresentationBackdropVisibility.resolve(
            hasImage: true,
            hasVideo: false,
            videoReady: false,
            ambientEnabled: true,
            usesDefaultBackdrop: true
        )
        #expect(layers.showsImage)
        #expect(layers.showsVideo == false)
        #expect(!layers.showsAmbient)
        #expect(!layers.showsDefault)
        #expect(layers.showsShade)
    }

    @Test("Pure veil color has no backdrop layers")
    func noBackdrop() {
        let layers = PresentationBackdropVisibility.resolve(
            hasImage: false,
            hasVideo: false,
            videoReady: false,
            ambientEnabled: false,
            usesDefaultBackdrop: false
        )
        #expect(!layers.showsImage)
        #expect(!layers.showsVideo)
        #expect(!layers.showsAmbient)
        #expect(!layers.showsDefault)
        #expect(!layers.showsShade)
    }

    @Test("A ready flag without a video does not hide fallbacks")
    func staleReadiness() {
        let layers = PresentationBackdropVisibility.resolve(
            hasImage: true,
            hasVideo: false,
            videoReady: true,
            ambientEnabled: false,
            usesDefaultBackdrop: true
        )
        #expect(layers.showsImage)
        #expect(!layers.showsVideo)
    }
}
