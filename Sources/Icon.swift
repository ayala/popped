import AppKit

let portrait = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 240, pixelsHigh: 360,
                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: portrait)
NSGradient(starting: NSColor(calibratedRed: 0.20, green: 0.17, blue: 0.31, alpha: 1),
           ending: NSColor(calibratedRed: 0.10, green: 0.09, blue: 0.18, alpha: 1))!
    .draw(in: NSRect(x: 0, y: 0, width: 240, height: 360), angle: -65)
if let symbol = NSImage(systemSymbolName: "film", accessibilityDescription: nil) {
    let box = NSRect(x: 97, y: 159, width: 46, height: 42)
    let monochrome = symbol.withSymbolConfiguration(.init(paletteColors: [
        NSColor(calibratedRed: 0.72, green: 0.66, blue: 0.86, alpha: 1),
    ])) ?? symbol
    monochrome.draw(in: box, from: .zero, operation: .sourceOver, fraction: 0.7)
}
NSGraphicsContext.restoreGraphicsState()
try portrait.representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
