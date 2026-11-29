import AppKit
import CoreGraphics

/// 把静态渐变绘制到一张受像素上限约束的位图，再由图层拉伸到全屏。
///
/// 直接在 Retina 全屏图层里用 Core Graphics 画径向渐变，首次提交时会在主线程
/// 逐像素着色数秒（RGBAf16 的 radial shading），幕帘要等几秒才出现。渐变本身
/// 是平滑且静态的，渲染到一张较小编码的图再插值放大，视觉上等价，首次提交
/// 成本则从数秒降到几十毫秒。
enum PresentationGradientRasterizer {
    static let defaultMaxPixelDimension: CGFloat = 2048

    static func image(size: CGSize,
                      scale: CGFloat,
                      maxPixelDimension: CGFloat = defaultMaxPixelDimension,
                      draw: (CGRect) -> Void) -> CGImage? {
        guard size.width.isFinite,
              size.height.isFinite,
              size.width > 0,
              size.height > 0,
              maxPixelDimension > 0 else {
            return nil
        }
        let longest = max(size.width, size.height)
        let backingScale = scale.isFinite && scale > 0 ? scale : 1
        let pixelScale = min(backingScale, maxPixelDimension / longest)
        let pixelWidth = max(1, Int((size.width * pixelScale).rounded()))
        let pixelHeight = max(1, Int((size.height * pixelScale).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        // 8 位目标会让 Core Graphics 在着色时自动抖动；放大后抖动被插值抹平，
        // 比未抖动的 16 位图更不容易在暗部看到色带。
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        )
        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.scaleBy(
            x: CGFloat(pixelWidth) / size.width,
            y: CGFloat(pixelHeight) / size.height
        )

        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        draw(CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}
