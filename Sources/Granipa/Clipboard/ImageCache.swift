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
    private static let thumbnailCountLimit = 64
    private static let thumbnailCostLimit = 2 * 1024 * 1024
    private static let previewCountLimit = 4
    private static let previewCostLimit = 12 * 1024 * 1024

    private let thumbnails = NSCache<NSString, NSImage>()
    private let previews = NSCache<NSString, NSImage>()
    private var missingPaths = Set<String>()

    private init() {
        thumbnails.countLimit = Self.thumbnailCountLimit
        thumbnails.totalCostLimit = Self.thumbnailCostLimit
        previews.countLimit = Self.previewCountLimit
        previews.totalCostLimit = Self.previewCostLimit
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
        let key = path as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        if missingPaths.contains(path) { return nil }
        let loaded = await Task.detached(priority: .userInitiated) {
            let thumbPath = Self.thumbnailPath(for: path)
            let sourcePath = FileManager.default.fileExists(atPath: thumbPath) ? thumbPath : path
            return Self.loadDownsampled(path: sourcePath, maxPixel: 88)
                ?? (sourcePath == path ? nil : Self.loadDownsampled(path: path, maxPixel: 88))
        }.value
        guard let loaded else {
            missingPaths.insert(path)
            return nil
        }
        thumbnails.setObject(loaded.image, forKey: key, cost: loaded.byteCost)
        return loaded.image
    }

    func loadPreview(for path: String) async -> NSImage? {
        let key = path as NSString
        if let cached = previews.object(forKey: key) { return cached }
        if missingPaths.contains(path) { return nil }
        let loaded = await Task.detached(priority: .userInitiated) {
            Self.loadDownsampled(path: path, maxPixel: 1000)
        }.value
        guard let loaded else {
            missingPaths.insert(path)
            return nil
        }
        previews.setObject(loaded.image, forKey: key, cost: loaded.byteCost)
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

    func thumbnail(for item: ClipboardItem) -> NSImage? {
        guard let path = item.imagePath else { return nil }
        let key = path as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        if missingPaths.contains(path) { return nil }
        let thumbPath = Self.thumbnailPath(for: path)
        let sourcePath = FileManager.default.fileExists(atPath: thumbPath) ? thumbPath : path
        guard
            let loaded = Self.loadDownsampled(path: sourcePath, maxPixel: 88)
                ?? (sourcePath == path ? nil : Self.loadDownsampled(path: path, maxPixel: 88))
        else {
            missingPaths.insert(path)
            return nil
        }
        thumbnails.setObject(loaded.image, forKey: key, cost: loaded.byteCost)
        return loaded.image
    }

    func preview(for item: ClipboardItem) -> NSImage? {
        guard let path = item.imagePath else { return nil }
        let key = path as NSString
        if let cached = previews.object(forKey: key) { return cached }
        if missingPaths.contains(path) { return nil }
        guard let loaded = Self.loadDownsampled(path: path, maxPixel: 1000) else {
            missingPaths.insert(path)
            return nil
        }
        previews.setObject(loaded.image, forKey: key, cost: loaded.byteCost)
        return loaded.image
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
        guard
            let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 88,
                ] as CFDictionary),
            let destination = CGImageDestinationCreateWithURL(
                URL(fileURLWithPath: thumbnailPath(for: path)) as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil)
        else { return }
        CGImageDestinationAddImage(destination, image, nil)
        if !CGImageDestinationFinalize(destination) {
            try? FileManager.default.removeItem(atPath: thumbnailPath(for: path))
        }
    }

    nonisolated private static func loadDownsampled(
        path: String, maxPixel: CGFloat
    ) -> DownsampledImage? {
        guard
            let source = CGImageSourceCreateWithURL(
                URL(fileURLWithPath: path) as CFURL, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard
            let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return DownsampledImage(
            image: NSImage(
                cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)),
            byteCost: cgImage.bytesPerRow * cgImage.height)
    }
}
