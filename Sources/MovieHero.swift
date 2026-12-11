import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreML
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

struct MovieHero: Codable {
    let poster: String?
    let logo: String?
    let logoAspect: Double?
    let tmdbRating: Double?
    let color: String
    let series: SeriesIdentity?

    var sourceHighlight: String? {
        guard poster != nil, let rgb = Int(color.dropFirst().prefix(6), radix: 16) else { return nil }
        let channels = [rgb >> 16, (rgb >> 8) & 255, rgb & 255]
        let mean = Double(channels.reduce(0, +)) / 3
        let lit = channels.map { Int(min(120, max(22, 83 + (Double($0) - mean) * 1.12))) }
        return "#" + lit.map { String(format: "%02X", $0) }.joined()
    }

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func compose(_ image: CGImage) -> (data: Data, color: String)? {
        guard image.width < image.height,
              let canvas = context(width: 800, height: 1200) else { return nil }
        let width = CGFloat(canvas.width)
        let height = CGFloat(canvas.height)
        let scale = max(width / CGFloat(image.width), height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: (width - size.width) / 2, y: (height - size.height) / 2,
                                      width: size.width, height: size.height))

        guard let portrait = canvas.makeImage(), let palette = surfaceColor(from: portrait) else { return nil }
        blurLowerPoster(portrait, onto: canvas)

        let top = CGPoint(x: 0, y: height)
        if let shadow = blackGradient([0, 0, 0.09, 0.17, 0.22], at: [0, 0.4, 0.62, 0.84, 1]) {
            canvas.setBlendMode(.sourceAtop)
            canvas.drawLinearGradient(shadow, start: top, end: .zero, options: [])
        }

        // Fade pixels into the native translucent surface, keeping Alfred glass visible below the art.
        guard let fade = blackGradient([0.02, 0.02, 0.28, 0.86, 1], at: [0, 0.46, 0.68, 0.92, 1])
        else { return nil }
        canvas.setBlendMode(.destinationOut)
        canvas.drawLinearGradient(fade, start: top, end: .zero, options: [])
        guard let finished = canvas.makeImage(), let data = encode(finished, type: .png) else { return nil }
        let hex = "#" + palette.map { String(format: "%02X", $0) }.joined() + "99"
        return (data, hex)
    }

    private static func blackGradient(_ opacities: [CGFloat], at locations: [CGFloat]) -> CGGradient? {
        let channels: [CGFloat] = opacities.flatMap { [CGFloat(0), 0, 0, $0] }
        return CGGradient(colorSpace: space, colorComponents: channels, locations: locations, count: opacities.count)
    }

    private static func blurLowerPoster(_ portrait: CGImage, onto canvas: CGContext) {
        let image = CIImage(cgImage: portrait)
        let height = image.extent.height
        let sharpBoundary = min(0.43, faceClearance(in: portrait))
        let lowerPoster = CGRect(x: 0, y: 0, width: image.extent.width, height: floor(height * sharpBoundary))
        guard lowerPoster.height > height * 0.025 else { return }

        let ramp = CIFilter.smoothLinearGradient()
        ramp.point0 = CGPoint(x: 0, y: lowerPoster.height * 0.22)
        ramp.point1 = CGPoint(x: 0, y: lowerPoster.height)
        ramp.color0 = .white
        ramp.color1 = .black

        let blur = CIFilter.maskedVariableBlur()
        blur.inputImage = image.clampedToExtent()
        blur.mask = ramp.outputImage?.cropped(to: image.extent)
        blur.radius = 54
        let renderer = CIContext(options: [.useSoftwareRenderer: true])
        guard let output = blur.outputImage, let bottom = renderer.createCGImage(output, from: lowerPoster)
        else { return }
        canvas.draw(bottom, in: lowerPoster)
    }

    private static func faceClearance(in poster: CGImage) -> CGFloat {
        let request = VNDetectFaceRectanglesRequest()
        if #available(macOS 14, *) {
            for (stage, devices) in (try? request.supportedComputeStageDevices) ?? [:] {
                if let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
                    request.setComputeDevice(cpu, for: stage)
                }
            }
        } else {
            request.usesCPUOnly = true
        }
        guard let reduced = context(width: 320, height: 480) else { return 0.43 }
        reduced.draw(poster, in: CGRect(x: 0, y: 0, width: reduced.width, height: reduced.height))
        guard let preview = reduced.makeImage(),
              (try? VNImageRequestHandler(cgImage: preview).perform([request])) != nil else { return 0.43 }
        // Vision uses a bottom-left origin. Leave room below the lowest visible face.
        let faces = (request.results ?? []).filter { $0.confidence >= 0.5 && $0.boundingBox.height >= 0.055 }
        return faces.map { $0.boundingBox.minY - 0.03 }.min() ?? 0.43
    }

    static func episodeFrost(at poster: URL, color: String, rows: [CGRect], viewportWidth: Int? = nil) -> [Data?] {
        guard let source = CGImageSourceCreateWithURL(poster as CFURL, nil),
              let portrait = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let rgb = UInt32(color.dropFirst().prefix(6), radix: 16) else { return [] }
        let tint = [16, 8, 0].map { CGFloat((rgb >> $0) & 255) / 255 }
        let image = CIImage(cgImage: portrait)
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = image.clampedToExtent()
        let radius = viewportWidth.map { 16 * Float(portrait.width) / Float($0) } ?? 33
        blur.radius = radius
        guard let output = blur.outputImage else { return [] }
        let renderer = CIContext()
        return rows.map { row in
            let band = CGRect(x: row.minX * image.extent.width,
                              y: (1 - row.maxY) * image.extent.height,
                              width: row.width * image.extent.width,
                              height: row.height * image.extent.height).integral
            guard let canvas = context(width: Int(band.width), height: Int(band.height)) else { return nil }
            let rect = CGRect(origin: .zero, size: band.size)
            canvas.setFillColor(red: tint[0], green: tint[1], blue: tint[2], alpha: 1)
            canvas.fill(rect)
            if let patch = renderer.createCGImage(output, from: band) {
                canvas.draw(patch, in: rect)
            }
            if viewportWidth == nil {
                canvas.setFillColor(gray: 1, alpha: 0.12)
                canvas.fill(rect)
            }
            return canvas.makeImage().flatMap { encode($0, type: .png) }
        }
    }

    static func normalizeLogo(_ image: CGImage, monochrome: Bool = false) -> (data: Data, aspect: Double)? {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            break
        default:
            return nil
        }
        guard let canvas = context(width: image.width, height: image.height), let raw = canvas.data else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        canvas.draw(image, in: bounds)
        let pixels = raw.assumingMemoryBound(to: UInt8.self)
        if monochrome {
            whitenLogo(pixels, width: image.width, height: image.height, stride: canvas.bytesPerRow)
        }
        var left = image.width, right = -1, top = image.height, bottom = -1
        for row in 0..<image.height {
            for column in 0..<image.width where pixels[row * canvas.bytesPerRow + column * 4 + 3] > 12 {
                left = min(left, column)
                right = max(right, column)
                top = min(top, row)
                bottom = max(bottom, row)
            }
        }
        let width = right - left + 1
        let height = bottom - top + 1
        guard width > 0, height > 0,
              let cropped = canvas.makeImage()?.cropping(to: CGRect(x: left, y: top, width: width, height: height)),
              let data = encode(cropped, type: .png)
        else { return nil }
        return (data, Double(width) / Double(height))
    }

    private static func whitenLogo(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, stride: Int) {
        func luminance(at index: Int, alpha: Int) -> Int {
            let weighted = 54 * Int(pixels[index]) + 183 * Int(pixels[index + 1]) + 19 * Int(pixels[index + 2])
            return min(255, weighted * 255 / (256 * alpha))
        }
        var histogram = [Int](repeating: 0, count: 256)
        for row in 0..<height {
            for column in 0..<width {
                let index = row * stride + column * 4
                let alpha = Int(pixels[index + 3])
                if alpha >= 192 { histogram[luminance(at: index, alpha: alpha)] += 1 }
            }
        }
        let count = histogram.reduce(0, +)
        func percentile(_ target: Int) -> Int {
            var total = 0
            for (level, frequency) in histogram.enumerated() {
                total += frequency
                if total > target { return level }
            }
            return 255
        }
        let low = percentile(count / 100)
        let high = percentile(count * 99 / 100)
        let preserveTones = high - low >= 36
        // Use opacity for interior contrast, with white RGB and the original transparent edges.
        for row in 0..<height {
            for column in 0..<width {
                let index = row * stride + column * 4
                let alpha = Int(pixels[index + 3])
                guard alpha > 0 else { continue }
                let level = preserveTones ? min(1, max(0, Double(luminance(at: index, alpha: alpha) - low)
                    / Double(high - low))) : 1
                let white = UInt8((Double(alpha) * (0.20 + 0.80 * level)).rounded())
                pixels[index] = white
                pixels[index + 1] = white
                pixels[index + 2] = white
                pixels[index + 3] = white
            }
        }
    }

    private static func surfaceColor(from image: CGImage) -> [Int]? {
        guard let strip = image.cropping(to: CGRect(x: 0, y: image.height / 2, width: image.width,
                                                     height: image.height - image.height / 2)),
              let sampler = context(width: 12, height: 8), let bytes = sampler.data else { return nil }
        sampler.interpolationQuality = .medium
        sampler.draw(strip, in: CGRect(x: 0, y: 0, width: sampler.width, height: sampler.height))
        let pixels = bytes.assumingMemoryBound(to: UInt8.self)
        var channels = [0.0, 0.0, 0.0]
        for row in 0..<sampler.height {
            for column in 0..<sampler.width {
                let index = row * sampler.bytesPerRow + column * 4
                for channel in channels.indices {
                    channels[channel] += Double(pixels[index + channel])
                }
            }
        }
        let count = Double(sampler.width * sampler.height)
        let average = channels.map { $0 / count }
        let neutral = average.reduce(0, +) / 3
        // Normalize brightness for white text while keeping the poster's channel differences.
        let spread = (average.max() ?? 0) - (average.min() ?? 0)
        let gain = spread > 0 ? min(1.33, 82 / spread) : 1
        return average.map { Int(min(116, max(13, 57 + ($0 - neutral) * gain))) }
    }

    private static func context(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    private static func encode(_ image: CGImage, type: UTType) -> Data? {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output) ? data as Data : nil
    }
}

struct SeriesIdentity: Codable {
    let genres: [String]
    let cast: [String]
    let rating: String?
    let network: String?
    let studioLogo: String?
}
