import AppKit
import CoreImage

struct Artwork: @unchecked Sendable {
    let image: NSImage
    /// Average color of the cover, used to tint backgrounds.
    let tint: NSColor
    /// Nine colors from a 3×3 grid over the cover, row by row from the top,
    /// toned down so white text reads on them. Drives the lyrics window
    /// background.
    let palette: [NSColor]

    init(image: NSImage, tint: NSColor, palette: [NSColor]? = nil) {
        self.image = image
        self.tint = tint
        self.palette = palette ?? ArtworkPalette.colors(of: image)
    }
}

enum ArtworkPalette {
    /// Averages the cover over a 3×3 grid. The cover is first drawn at
    /// 24×24, so each cell averages 64 pixels instead of sampling one.
    static func colors(of image: NSImage) -> [NSColor] {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return [] }
        let cell = side / 3
        var colors: [NSColor] = []
        // Bitmap rows start at the top.
        for row in 0..<3 {
            for column in 0..<3 {
                var red = 0, green = 0, blue = 0
                for y in (row * cell)..<((row + 1) * cell) {
                    for x in (column * cell)..<((column + 1) * cell) {
                        let offset = (y * side + x) * 4
                        red += Int(pixels[offset])
                        green += Int(pixels[offset + 1])
                        blue += Int(pixels[offset + 2])
                    }
                }
                let count = CGFloat(cell * cell * 255)
                colors.append(toned(NSColor(
                    srgbRed: CGFloat(red) / count,
                    green: CGFloat(green) / count,
                    blue: CGFloat(blue) / count,
                    alpha: 1
                )))
            }
        }
        return colors
    }

    /// Richer and darker, so the colors glow instead of turning grey and
    /// white lyrics stay readable.
    static func toned(_ color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        rgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        // Near-grey cells keep their grey instead of getting a random hue.
        let boosted = saturation < 0.08 ? saturation : min(0.85, saturation * 1.35 + 0.08)
        let dimmed = min(0.58, max(0.16, brightness * 0.8))
        return NSColor(hue: hue, saturation: boosted, brightness: dimmed, alpha: 1)
    }
}

/// Downloads cover art and keeps the last few in memory.
actor ArtworkLoader {
    private var cache: [URL: Artwork] = [:]
    private var order: [URL] = []
    private let capacity = 24
    private let context = CIContext(options: [.workingColorSpace: NSNull()])

    func artwork(for url: URL) async -> Artwork? {
        if let cached = cache[url] { return cached }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
              let image = NSImage(data: data) else { return nil }
        let artwork = Artwork(image: image, tint: averageColor(of: data) ?? .darkGray)
        cache[url] = artwork
        order.append(url)
        if order.count > capacity {
            cache.removeValue(forKey: order.removeFirst())
        }
        return artwork
    }

    private func averageColor(of data: Data) -> NSColor? {
        guard let input = CIImage(data: data),
              let filter = CIFilter(name: "CIAreaAverage") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: input.extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        return NSColor(
            srgbRed: CGFloat(pixel[0]) / 255,
            green: CGFloat(pixel[1]) / 255,
            blue: CGFloat(pixel[2]) / 255,
            alpha: 1
        )
    }
}
