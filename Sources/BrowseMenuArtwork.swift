import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct BrowseMenuArtwork {
    static let cachePrefix = "browse-menu-frost-"
    let store: Store

    func path(for paths: [String?], layout: BrowserZoom, category: Bool) -> String? {
        let menu = CGRect(x: category ? layout.windowWidth - 210 : 5,
                          y: category ? 47 : 86, width: 210, height: category ? 142 : 232)
        let sample = menu.insetBy(dx: -32, dy: -32)
        let spacing = CGFloat(BrowserZoom.gridSpacing)
        let columnWidth = (CGFloat(layout.windowWidth) - spacing * CGFloat(layout.columns - 1)) / CGFloat(layout.columns)
        let rowStep = layout.cardHeight + BrowserZoom.gridRowSlack + BrowserZoom.gridSpacing
        let cache = store.settings.cacheDirectory.standardizedFileURL
        let posters = paths.prefix(layout.pageSize).enumerated().compactMap { index, path -> (URL, CGRect)? in
            guard let path else { return nil }
            let file = URL(fileURLWithPath: path).standardizedFileURL
            guard file.deletingLastPathComponent() == cache, file.lastPathComponent.hasPrefix("poster-") else { return nil }
            // Use the same grid dimensions and card insets as the browser.
            let rect = CGRect(x: CGFloat(index % layout.columns) * (columnWidth + spacing)
                                + (columnWidth - CGFloat(layout.posterWidth)) / 2,
                              y: CGFloat(84 + 8 + BrowserZoom.gridTopInset + BrowserZoom.cardPadding
                                         + (index / layout.columns) * rowStep),
                              width: CGFloat(layout.posterWidth), height: CGFloat(layout.posterHeight))
            return sample.intersects(rect) ? (file, rect) : nil
        }
        guard !posters.isEmpty else { return nil }
        let signature = posters.map { "\($0.0.lastPathComponent)|\($0.1)" }.joined(separator: ";")
        let key = Self.cachePrefix + digest("\(menu)|\(signature)") + ".png"
        let destination = cache.appendingPathComponent(key)
        if FileManager.default.isReadableFile(atPath: destination.path) { return destination.path }

        let scale: CGFloat = 2
        let viewport = CGRect(origin: .zero, size: CGSize(width: sample.width * scale, height: sample.height * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: Int(viewport.width), height: Int(viewport.height),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        canvas.scaleBy(x: scale, y: scale)
        canvas.setFillColor(red: 0.19, green: 0.19, blue: 0.22, alpha: 1)
        canvas.fill(CGRect(origin: .zero, size: sample.size))
        canvas.interpolationQuality = .high
        for (file, rect) in posters {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let art = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            let frame = CGRect(x: rect.minX - sample.minX, y: sample.maxY - rect.maxY,
                               width: rect.width, height: rect.height)
            let fit = min(frame.width / CGFloat(art.width), frame.height / CGFloat(art.height))
            let size = CGSize(width: CGFloat(art.width) * fit, height: CGFloat(art.height) * fit)
            canvas.saveGState()
            let radius = CGFloat(BrowserZoom.posterRadius)
            canvas.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
            canvas.clip()
            canvas.draw(art, in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                        width: size.width, height: size.height))
            canvas.restoreGState()
        }
        guard let composite = canvas.makeImage() else { return nil }
        let crop = CGRect(x: (menu.minX - sample.minX) * scale, y: (sample.maxY - menu.maxY) * scale,
                          width: menu.width * scale, height: menu.height * scale)
        let softened = CIImage(cgImage: composite).clampedToExtent().applyingGaussianBlur(sigma: 13 * scale)
        guard let blur = CIContext().createCGImage(softened, from: crop),
              let tint = CGContext(data: nil, width: blur.width, height: blur.height, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: blur.width, height: blur.height)
        tint.draw(blur, in: frame)
        tint.setFillColor(red: 0.12, green: 0.12, blue: 0.15, alpha: 0.44)
        tint.fill(frame)
        let bytes = NSMutableData()
        guard let image = tint.makeImage(),
              let writer = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer), (try? store.cache(bytes as Data, key)) != nil else { return nil }
        return destination.path
    }
}
