import AppKit
import CoreImage

struct Artwork: @unchecked Sendable {
    let image: NSImage
    /// Average color of the cover, used to tint backgrounds.
    let tint: NSColor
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
