import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct EpisodeStillArtwork {
    static let cachePrefix = "episode-frost-"
    let store: Store

    func path(for path: String, width: Int, height: Int, seasonWidth: Int, menuHeight: Int? = nil) -> String? {
        let top = menuHeight == nil ? 18 : 65
        let patchHeight = menuHeight ?? 42
        guard width > seasonWidth + 18, height >= top + patchHeight else { return nil }
        let source = URL(fileURLWithPath: path)
        guard source.deletingLastPathComponent().standardizedFileURL == store.settings.cacheDirectory.standardizedFileURL,
              source.lastPathComponent.hasPrefix("episode-still-") else { return nil }
        let geometry = "\(width)-\(height)-\(seasonWidth)-\(top)-\(patchHeight)"
        let key = Self.cachePrefix + "v3-" + digest(source.lastPathComponent + "-" + geometry) + ".png"
        let file = store.settings.cacheDirectory.appendingPathComponent(key)
        if FileManager.default.isReadableFile(atPath: file.path) { return file.path }

        let scale: CGFloat = 2
        let viewport = CGRect(x: 0, y: 0, width: CGFloat(width) * scale, height: CGFloat(height) * scale)
        guard let source = CGImageSourceCreateWithURL(source as CFURL, nil),
              let photo = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(viewport.width), height: Int(viewport.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

        let fit = max(viewport.width / CGFloat(photo.width), viewport.height / CGFloat(photo.height))
        let imageWidth = CGFloat(photo.width) * fit
        let imageHeight = CGFloat(photo.height) * fit
        let placement = CGRect(x: (viewport.width - imageWidth) / 2, y: (viewport.height - imageHeight) / 2,
                               width: imageWidth, height: imageHeight)
        context.interpolationQuality = .high
        context.draw(photo, in: placement)
        guard let still = context.makeImage() else { return nil }

        let renderer = CIContext()
        if menuHeight == nil {
            let gradient = CIFilter.radialGradient()
            gradient.center = CGPoint(x: 0, y: 0)
            gradient.radius0 = Float(viewport.width * 0.06)
            gradient.radius1 = Float(viewport.width * 0.58)
            gradient.color0 = .white
            gradient.color1 = .black
            let image = CIImage(cgImage: still)
            let softer = image.clampedToExtent().applyingGaussianBlur(sigma: 15 * scale).cropped(to: viewport)
            let composite = CIFilter.blendWithMask()
            composite.inputImage = softer
            composite.backgroundImage = image
            composite.maskImage = gradient.outputImage?.transformed(
                by: CGAffineTransform(scaleX: 1, y: viewport.height / viewport.width * 1.5))
            if let output = composite.outputImage, let shaded = renderer.createCGImage(output, from: viewport) {
                context.draw(shaded, in: viewport)
            }
        }
        let patch = CGRect(x: CGFloat(width - 18 - seasonWidth) * scale, y: CGFloat(height - top - patchHeight) * scale,
                           width: CGFloat(seasonWidth) * scale, height: CGFloat(patchHeight) * scale)
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = CIImage(cgImage: still).clampedToExtent()
        blur.radius = 12 * Float(scale)
        guard let output = blur.outputImage, let blurred = renderer.createCGImage(output, from: patch) else { return nil }
        context.addPath(CGPath(roundedRect: patch, cornerWidth: 9 * scale, cornerHeight: 9 * scale, transform: nil))
        context.clip()
        context.draw(blurred, in: patch)
        // Keep a white foreground readable even when the still has bright highlights.
        context.setFillColor(gray: 0, alpha: 0.48)
        context.fill(patch)
        guard let composite = context.makeImage() else { return nil }
        let frame = CGRect(x: patch.minX, y: CGFloat(top) * scale, width: patch.width, height: patch.height)
        let result = menuHeight == nil ? composite : composite.cropping(to: frame)
        let data = NSMutableData()
        guard let result, let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(writer, result, nil)
        guard CGImageDestinationFinalize(writer), (try? store.cache(data as Data, key)) != nil else { return nil }
        return file.path
    }

    func identityWash(color: String) -> String? {
        let rgb = Int(color.dropFirst().prefix(6), radix: 16) ?? 0x1B2224
        let key = Self.cachePrefix + "identity-wash-v1-\(rgb).png"
        let file = store.settings.cacheDirectory.appendingPathComponent(key)
        if FileManager.default.isReadableFile(atPath: file.path) { return file.path }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let channels = [rgb >> 16, (rgb >> 8) & 255, rgb & 255].map { CGFloat($0) / 255 * 0.32 }
        let rgba: [CGFloat] = channels + [0.78] + channels + [0.54] + channels + [0.12] + channels + [0]
        guard let gradient = CGGradient(colorSpace: space, colorComponents: rgba,
                                        locations: [0, 0.28, 0.70, 1], count: 4) else { return nil }
        canvas.scaleBy(x: 256, y: 256 * 1.5)
        canvas.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0,
                                  endCenter: .zero, endRadius: 0.64, options: [])
        let data = NSMutableData()
        guard let image = canvas.makeImage(),
              let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer), (try? store.cache(data as Data, key)) != nil else { return nil }
        return file.path
    }
}
