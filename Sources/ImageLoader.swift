import CoreGraphics
import Foundation
import ImageIO

/// Decodes downscaled, correctly oriented images off the main thread, with a memory cache.
final class ImageLoader: @unchecked Sendable {
    static let shared = ImageLoader()
    private let cache = NSCache<NSString, CGImage>()

    private init() {
        cache.totalCostLimit = 512 * 1024 * 1024
    }

    func cached(_ url: URL, maxPixel: Int, rotation: Int) -> CGImage? {
        cache.object(forKey: key(url, maxPixel, rotation))
    }

    func image(_ url: URL, maxPixel: Int, rotation: Int) async -> CGImage? {
        let k = key(url, maxPixel, rotation)
        if let hit = cache.object(forKey: k) { return hit }
        let task = Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard !Task.isCancelled, let img = Self.decode(url, maxPixel: maxPixel) else { return nil }
            return Self.rotate(img, quarterTurns: rotation)
        }
        let img = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if let img { cache.setObject(img, forKey: k, cost: img.bytesPerRow * img.height) }
        return img
    }

    /// Grid thumbnail. Sizes up to ThumbnailCache.pixelSize come from (and go to) the disk cache.
    func thumbnail(_ p: Photo, maxPixel: Int) async -> CGImage? {
        guard maxPixel <= ThumbnailCache.pixelSize, ThumbnailCache.isEnabled else {
            return await image(p.url, maxPixel: maxPixel, rotation: p.rotation)
        }
        let k = key(p.url, ThumbnailCache.pixelSize, p.rotation)
        if let hit = cache.object(forKey: k) { return hit }
        let file = ThumbnailCache.file(for: p)
        let task = Task.detached(priority: .userInitiated) { () -> CGImage? in
            if let img = ThumbnailCache.read(file) { return img }
            guard !Task.isCancelled, let img = Self.decode(p.url, maxPixel: ThumbnailCache.pixelSize) else { return nil }
            let rotated = Self.rotate(img, quarterTurns: p.rotation)
            ThumbnailCache.write(rotated, to: file)
            return rotated
        }
        let img = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if let img { cache.setObject(img, forKey: k, cost: img.bytesPerRow * img.height) }
        return img
    }

    func cachedThumbnail(_ p: Photo, maxPixel: Int) -> CGImage? {
        cached(p.url, maxPixel: maxPixel <= ThumbnailCache.pixelSize ? ThumbnailCache.pixelSize : maxPixel, rotation: p.rotation)
    }

    func clearMemory() { cache.removeAllObjects() }

    private func key(_ url: URL, _ maxPixel: Int, _ rotation: Int) -> NSString {
        "\(maxPixel)|\(rotation)|\(url.path)" as NSString
    }

    static func decode(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let isRaw = ImageTypes.raw.contains(url.pathExtension.lowercased())
        let opts: [CFString: Any] = [
            // RAW files carry large embedded previews; decoding the sensor data is far slower.
            isRaw ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Rotates clockwise by 90-degree turns (Picasa's non-destructive rotation).
    static func rotate(_ img: CGImage, quarterTurns: Int) -> CGImage {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else { return img }
        let w = img.width, h = img.height
        let (ow, oh) = turns % 2 == 1 ? (h, w) : (w, h)
        guard let ctx = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: img.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ?? CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return img }
        // CoreGraphics has a bottom-left origin, so a clockwise turn on screen is a negative angle.
        ctx.translateBy(x: CGFloat(ow) / 2, y: CGFloat(oh) / 2)
        ctx.rotate(by: -CGFloat(turns) * .pi / 2)
        ctx.draw(img, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage() ?? img
    }

    /// Maps a face rect on the unrotated image to the image rotated clockwise by `quarterTurns`.
    static func rotate(_ r: CGRect, quarterTurns: Int) -> CGRect {
        var r = r
        for _ in 0..<(((quarterTurns % 4) + 4) % 4) {
            r = CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
        }
        return r
    }
}
