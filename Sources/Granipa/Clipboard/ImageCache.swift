import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class ImageCache {
    private struct DownsampledImage: @unchecked Sendable {
        let image: NSImage
        let byteCost: Int
    }

    static let shared = ImageCache()
    private let thumbnails = NSCache<NSString, NSImage>()
    private let previews = NSCache<NSString, NSImage>()
    private var missingPaths = Set<String>()

    private init() {
        thumbnails.countLimit = 64
        thumbnails.totalCostLimit = 2 * 1024 * 1024
        previews.countLimit = 4
        previews.totalCostLimit = 12 * 1024 * 1024
    }

    func cachedThumbnail(for path: String) -> NSImage? {
        thumbnails.object(forKey: path as NSString)
    }

    func cachedPreview(for path: String) -> NSImage? {
        previews.object(forKey: path as NSString)
    }

    func isKnownMissing(_ path: String) -> Bool {
        missingPaths.contains(path)
    }

    func loadThumbnail(for path: String) async -> NSImage? {
        await load(path: path, cache: thumbnails) {
            let thumbPath = Self.thumbnailPath(for: path)
            let sourcePath = FileManager.default.fileExists(atPath: thumbPath) ? thumbPath : path
            return Self.loadDownsampled(path: sourcePath, maxPixel: 88)
                ?? (sourcePath == path ? nil : Self.loadDownsampled(path: path, maxPixel: 88))
        }
    }

    func loadPreview(for path: String) async -> NSImage? {
        await load(path: path, cache: previews) {
            Self.loadDownsampled(path: path, maxPixel: 1000)
        }
    }

    private func load(
        path: String,
        cache: NSCache<NSString, NSImage>,
        decode: @escaping @Sendable () -> DownsampledImage?
    ) async -> NSImage? {
        let key = path as NSString
        if let cached = cache.object(forKey: key) { return cached }
        if missingPaths.contains(path) { return nil }
        guard let loaded = await Task.detached(priority: .userInitiated, operation: decode).value else {
            missingPaths.insert(path)
            return nil
        }
        cache.setObject(loaded.image, forKey: key, cost: loaded.byteCost)
        return loaded.image
    }

    func evict(paths: [String]) {
        for path in paths {
            let key = path as NSString
            thumbnails.removeObject(forKey: key)
            previews.removeObject(forKey: key)
            missingPaths.remove(path)
        }
    }

    func evictAll() {
        thumbnails.removeAllObjects()
        previews.removeAllObjects()
        missingPaths.removeAll()
    }

    /// Reads PNG pixel dimensions from header metadata without decoding pixels.
    nonisolated static func imageDimensions(from data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Int,
            let h = props[kCGImagePropertyPixelHeight] as? Int,
            w > 0, h > 0
        else { return nil }
        return (w, h)
    }

    nonisolated static func thumbnailPath(for imagePath: String) -> String {
        let url = URL(fileURLWithPath: imagePath)
        return url.deletingLastPathComponent()
            .appendingPathComponent("thumb_" + url.lastPathComponent)
            .path
    }

    nonisolated static func writeThumbnail(forImageAt path: String) {
        let destPath = thumbnailPath(for: path)
        guard
            let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions(maxPixel: 88)),
            let destination = CGImageDestinationCreateWithURL(
                URL(fileURLWithPath: destPath) as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, nil)
        if !CGImageDestinationFinalize(destination) {
            try? FileManager.default.removeItem(atPath: destPath)
        }
    }

    nonisolated private static func thumbnailOptions(maxPixel: CGFloat) -> CFDictionary {
        [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary
    }

    nonisolated private static func loadDownsampled(path: String, maxPixel: CGFloat) -> DownsampledImage? {
        guard
            let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
            let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions(maxPixel: maxPixel))
        else { return nil }
        return DownsampledImage(
            image: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)),
            byteCost: cgImage.bytesPerRow * cgImage.height)
    }
}
