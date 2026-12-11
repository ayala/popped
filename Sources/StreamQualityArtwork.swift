import AppKit
import CoreText
import ImageIO

struct StreamQualityArtwork {
    static let cachePrefix = "source-quality-"
    private static let logoHeight: CGFloat = 20
    private static let sheetBadges = [
        "HDR10": "hdr10", "HDR10+": "hdr10-plus", "SDR": "sdr",
        "1440p": "1440p", "1080p": "1080p", "720p": "720p", "480p": "480p", "360p": "360p",
        "WEB-DL": "web-dl", "WEBRip": "web-rip", "CAM": "cam", "Telesync": "telesync", "Unknown": "unknown",
        "HDTV": "hdtv", "576p": "576p", "HLG": "hlg", "BDRip": "bd-rip", "Remux": "remux",
    ]

    private static let marks: [String: String] = [
        "4K": "4k", "Dolby Vision": "dolby-vision",
        "HDR": "hdr", "Blu-ray": "blu-ray", "DVD": "dvd",
        "Dolby Atmos": "atmos", "Dolby TrueHD": "truehd", "DTS": "dts", "DTS:X": "dts-x",
        "IMAX Enhanced": "imax-enhanced", "THX": "thx",
    ].merging(sheetBadges) { _, badge in badge }

    private enum Item {
        case logo(CGImage, height: CGFloat, offsetY: CGFloat)
        case text(CTLine)

        var isLogo: Bool {
            if case .logo = self { return true }
            return false
        }

        var width: CGFloat {
            switch self {
            case .logo(let image, let height, _):
                return height * CGFloat(image.width) / CGFloat(image.height)
            case .text(let line):
                return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
            }
        }
    }

    let store: Store

    func path(for quality: String) -> String? {
        let tokens = quality.components(separatedBy: " · ")
        guard tokens.contains(where: { Self.marks[$0] != nil }) else { return nil }
        let name = Self.cachePrefix + "v8-" + digest(quality) + ".png"
        let file = store.settings.cacheDirectory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { return file.path }

        let assets = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("Popped.alfredui/Formats")
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        var items: [Item] = []
        var plain: [String] = []
        func text(_ value: String) -> Item {
            let label = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: NSColor.white])
            return .text(CTLineCreateWithAttributedString(label))
        }
        func flushText() {
            guard !plain.isEmpty else { return }
            items.append(text(plain.joined(separator: " · ")))
            plain.removeAll()
        }
        for token in tokens {
            guard let name = Self.marks[token],
                  let image = CGImageSourceCreateWithURL(assets.appendingPathComponent(name + ".png") as CFURL, nil),
                  let pixels = CGImageSourceCreateImageAtIndex(image, 0, nil) else {
                plain.append(token)
                continue
            }
            flushText()
            // The 2× strip uses half-point increments for single-pixel optical adjustments.
            let height: CGFloat
            let offsetY: CGFloat
            switch token {
            case "4K": (height, offsetY) = (22, 0)
            case "HDR": (height, offsetY) = (Self.logoHeight, -0.5)
            case _ where Self.sheetBadges[token] != nil:
                // The sheet includes space below the baseline for the WEBRip descender.
                let capHeight: CGFloat = 11
                height = capHeight * CGFloat(pixels.height) / 187
                offsetY = -0.5 - (height - capHeight) / 2
            case "Dolby TrueHD": (height, offsetY) = (Self.logoHeight, -1.5)
            // Both disc logos occupy 272 of the 339 source pixels.
            case "Blu-ray", "DVD": (height, offsetY) = (18.75, -1.41)
            default: (height, offsetY) = (Self.logoHeight, 0)
            }
            items.append(.logo(pixels, height: height, offsetY: offsetY))
        }
        flushText()

        let width: CGFloat = 342
        let height = Self.logoHeight
        func gap(_ left: Item, _ right: Item) -> CGFloat {
            left.isLogo && right.isLogo ? 9 : 7
        }
        func stripWidth(_ strip: [Item]) -> CGFloat {
            strip.reduce(0) { $0 + $1.width } + zip(strip, strip.dropFirst()).reduce(0) { $0 + gap($1.0, $1.1) }
        }
        let count = items.count
        if stripWidth(items) > width {
            while !items.isEmpty {
                items.removeLast()
                let remaining = text("+\(count - items.count)")
                if stripWidth(items + [remaining]) <= width {
                    items.append(remaining)
                    break
                }
            }
        }
        guard let context = CGContext(data: nil, width: Int(width * 2), height: Int(height * 2), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: 2, y: 2)
        context.interpolationQuality = .high
        var x: CGFloat = 0
        for (index, item) in items.enumerated() {
            switch item {
            case .logo(let image, let logoHeight, let offsetY):
                let y = (height - logoHeight) / 2 + offsetY
                context.draw(image, in: CGRect(x: x, y: y, width: item.width, height: logoHeight))
            case .text(let line):
                let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                context.textPosition = CGPoint(x: x, y: height / 2 - ink.midY)
                CTLineDraw(line, context)
            }
            x += item.width
            if index + 1 < items.count { x += gap(item, items[index + 1]) }
        }

        guard let bitmap = context.makeImage() else { return nil }
        let bytes = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(encoder, bitmap, nil)
        guard CGImageDestinationFinalize(encoder) else { return nil }
        do {
            try store.cache(bytes as Data, name)
            return file.path
        } catch {
            return nil
        }
    }
}
