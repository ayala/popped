import AppKit
import CoreText
import ImageIO

struct StreamMetadataArtwork {
    static let cachePrefix = "source-metadata-"
    private static let width = 390
    private static let height = 17
    private static let iconSize: CGFloat = 12
    private static let pillHeight: CGFloat = 13.5
    private static let circleDiameter: CGFloat = 5
    private static let slotCount = 8

    private static let icons: [String: CGImage] = {
        let assets = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("Popped.alfredui")
        return ["save", "user"].reduce(into: [:]) { images, name in
            images[name] = NSImage(contentsOf: assets.appendingPathComponent(name + ".svg"))?
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }()

    let store: Store

    func path(size: String, seeds: String, languages: [String]) -> String? {
        guard !size.isEmpty || !seeds.isEmpty || !languages.isEmpty else { return nil }
        let name = Self.cachePrefix + "v4-" + digest(([size, seeds] + languages).joined(separator: "|")) + ".png"
        let file = store.settings.cacheDirectory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { return file.path }

        guard let canvas = CGContext(data: nil, width: Self.width * 2, height: Self.height * 2,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        canvas.scaleBy(x: 2, y: 2)
        let center = CGFloat(Self.height) / 2 + 1
        let numberFont = NSFont.systemFont(ofSize: 13)
        let pillFont = NSFont.monospacedSystemFont(ofSize: 9, weight: .medium)
        var x: CGFloat = 0

        func line(_ value: String, font: NSFont) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [
                .font: font, .foregroundColor: NSColor.white.withAlphaComponent(0.9),
            ]))
        }
        func draw(_ line: CTLine, in bounds: CGRect, left: CGFloat, centerY: CGFloat) {
            canvas.textPosition = CGPoint(x: left - bounds.minX, y: centerY - bounds.midY)
            CTLineDraw(line, canvas)
        }
        func separator() {
            guard x > 0 else { return }
            let radius = Self.circleDiameter / 2
            canvas.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.35)
            canvas.fillEllipse(in: CGRect(x: x + 7.5, y: center - radius,
                                         width: Self.circleDiameter, height: Self.circleDiameter))
            x += 20
        }
        func metric(_ value: String, icon: String, maximum: Double) {
            guard !value.isEmpty else { return }
            separator()
            if let image = Self.icons[icon] {
                // The visible stroke starts one point inside the Lucide image.
                canvas.draw(image, in: CGRect(x: x - 1, y: center - Self.iconSize / 2,
                                              width: Self.iconSize, height: Self.iconSize))
                x += 14
            }
            let text = line(value, font: numberFont)
            let fitted = CTLineCreateTruncatedLine(text, maximum, .end, line("…", font: numberFont)) ?? text
            let ink = CTLineGetBoundsWithOptions(fitted, .useGlyphPathBounds)
            draw(fitted, in: ink, left: x, centerY: center)
            x += ink.width
        }
        metric(size, icon: "save", maximum: 80)
        metric(seeds, icon: "user", maximum: 60)
        if !languages.isEmpty {
            separator()
            let visible = languages.count <= Self.slotCount ? languages :
                Array(languages.prefix(Self.slotCount - 1)) + ["+\(languages.count - Self.slotCount + 1)"]
            for code in visible {
                let text = line(code, font: pillFont)
                let ink = CTLineGetBoundsWithOptions(text, .useGlyphPathBounds)
                let overflow = code.hasPrefix("+")
                let height = overflow ? 13 : Self.pillHeight
                let width = overflow ? 21 : ink.width + height - ink.height
                let radius: CGFloat = overflow ? 3 : 2
                let rect = CGRect(x: x, y: center - height / 2, width: width, height: height)
                canvas.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.14)
                canvas.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                canvas.fillPath()
                draw(text, in: ink, left: rect.midX - ink.width / 2, centerY: rect.midY)
                x += rect.width + 3
            }
        }

        guard let image = canvas.makeImage() else { return nil }
        let bytes = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { return nil }
        do {
            try store.cache(bytes as Data, name)
            return file.path
        } catch {
            return nil
        }
    }
}
