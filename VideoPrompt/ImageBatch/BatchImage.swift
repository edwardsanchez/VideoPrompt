import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The batch keeps only headers in memory. Decoding 500 full-size images at open would
/// make both memory use and the time to first review depend on their total pixel count.
nonisolated struct BatchImage: Codable, Equatable, Sendable, Identifiable {
    let url: URL
    let width: Int
    let height: Int

    var id: URL { url }
    var name: String { url.lastPathComponent }
    var size: CGSize { CGSize(width: width, height: height) }

    init(url: URL) throws {
        try self.init(url: url, source: Self.source(at: url))
    }

    private init(url: URL, source: CGImageSource) throws {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else {
            throw VideoOpenError.unreadable(fileName: url.lastPathComponent)
        }
        let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        self.url = url
        width = rotated ? h : w
        height = rotated ? w : h
    }

    private static func source(at url: URL) throws -> CGImageSource {
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
              type.conforms(to: .png) || type.conforms(to: .jpeg) else {
            throw VideoOpenError.unreadable(fileName: url.lastPathComponent)
        }
        return source
    }

    struct Preview: Sendable {
        let bitmap: CGImage
        let sourceSize: CGSize
    }

    @concurrent
    func decode(maxPixels: Int) async throws -> Preview {
        try Task.checkCancellation()
        let source = try Self.source(at: url)
        // A file can be replaced at the same URL. Read the oriented size and pixels
        // from one source, even when the preview itself is downsampled.
        let current = try Self(url: url, source: source)
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixels, max(current.width, current.height)),
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) else {
            throw VideoOpenError.unreadable(fileName: name)
        }
        try Task.checkCancellation()
        return Preview(bitmap: image, sourceSize: current.size)
    }
}
