import AppKit

enum AuleumGlyph {
    /// The menu bar icon is a black-and-white reduction of the app icon:
    /// the curtain with its rod and lit center opening, drawn as the ink
    /// itself with a transparent background. The artwork was generated
    /// with the image model; the PNGs in Resources are the template
    /// renderings (18/36/54 px).
    enum BadgeState {
        case idle
        case active
        case recording
        case degraded
    }

    static func image(state: BadgeState = .idle) -> NSImage {
        switch state {
        case .idle:
            return menuBarImage ?? fallbackImage
        case .active:
            return activeBadgedImage
        case .recording:
            return recordingBadgedImage
        case .degraded:
            return degradedBadgedImage
        }
    }

    private static let activeBadgedImage: NSImage = badgedImage(
        base: menuBarImage ?? fallbackImage,
        color: NSColor(srgbRed: 0.90, green: 0.64, blue: 0.24, alpha: 1.0)
    )
    private static let recordingBadgedImage: NSImage = badgedImage(
        base: menuBarImage ?? fallbackImage,
        color: NSColor(srgbRed: 0.92, green: 0.26, blue: 0.23, alpha: 1.0)
    )
    private static let degradedBadgedImage: NSImage = badgedImage(
        base: menuBarImage ?? fallbackImage,
        color: NSColor(srgbRed: 0.95, green: 0.55, blue: 0.16, alpha: 1.0)
    )

    private static func badgedImage(base: NSImage, color: NSColor) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let rendered = NSImage(size: size, flipped: false) { rect in
            // 绘制时按当前菜单栏明暗模式将模板图标着色，避免暗色菜单栏下发黑。
            let tinted = NSImage(size: rect.size, flipped: false) { inner in
                base.draw(in: inner)
                NSColor.labelColor.set()
                inner.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: rect)

            let dotSize: CGFloat = 5.0
            let dotRect = NSRect(
                x: rect.maxX - dotSize - 0.5,
                y: 0.5,
                width: dotSize,
                height: dotSize
            )
            // 先挖空 1pt 外圈让徽点与幕帘图标边缘清晰分离。
            let haloRect = dotRect.insetBy(dx: -1.0, dy: -1.0)
            NSGraphicsContext.current?.cgContext.saveGState()
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: haloRect).fill()
            NSGraphicsContext.current?.cgContext.restoreGState()

            color.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        rendered.isTemplate = false
        return rendered
    }

    private static let menuBarImage: NSImage? = {
        let image = NSImage(size: NSSize(width: 18, height: 18))
        var added = false
        for scale in 1...3 {
            let name = scale == 1 ? "MenuBarIcon" : "MenuBarIcon@\(scale)x"
            guard let url = resourceURL(name),
                  let data = try? Data(contentsOf: url),
                  let representation = NSBitmapImageRep(data: data) else {
                continue
            }
            representation.size = NSSize(width: 18, height: 18)
            image.addRepresentation(representation)
            added = true
        }
        guard added else { return nil }
        image.isTemplate = true
        return image
    }()

    private static let fallbackImage: NSImage = {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        if let symbol = NSImage(
            systemSymbolName: "curtains.closed",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(configuration) {
            symbol.isTemplate = true
            return symbol
        }
        return NSImage(size: NSSize(width: 18, height: 18))
    }()

    private static func resourceURL(_ name: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png") {
            return url
        }
        // Running the bare executable from the repository (previews, tests).
        let local = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/\(name).png")
        return FileManager.default.fileExists(atPath: local.path) ? local : nil
    }

    static func brandImage(size: CGFloat = 48, filled: Bool = true) -> NSImage {
        let symbolName = filled ? "lock.fill" : "lock.open"
        guard let symbol = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: nil
        )?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: size * 0.72, weight: .medium)
        ) else {
            return NSImage(size: NSSize(width: size, height: size))
        }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let target = NSRect(
                x: rect.midX - symbol.size.width / 2,
                y: rect.midY - symbol.size.height / 2,
                width: symbol.size.width,
                height: symbol.size.height
            )
            symbol.draw(in: target)
            return true
        }
        image.isTemplate = true
        return image
    }
}
