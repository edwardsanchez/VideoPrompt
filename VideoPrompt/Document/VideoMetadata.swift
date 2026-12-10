import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Facts about a source video that the UI and export need before the frame index is ready.
nonisolated struct VideoMetadata: Sendable, Equatable {
    var duration: Double
    /// Display size after applying the track's preferred transform.
    var presentationSize: CGSize
    var nominalFrameRate: Double
    /// Decoded, orientation-corrected still image. Nil for playable videos.
    var stillImage: CGImage? = nil

    /// Opens the file with AVFoundation and confirms it contains a playable video track.
    static func load(from url: URL) async throws(VideoOpenError) -> VideoMetadata {
        if Self.isImageURL(url) {
            return try loadImage(from: url)
        }
        let asset = AVURLAsset(url: url)
        let isPlayable: Bool
        let duration: CMTime
        do {
            (isPlayable, duration) = try await asset.load(.isPlayable, .duration)
        } catch {
            throw .unreadable(fileName: url.lastPathComponent)
        }

        let track: AVAssetTrack
        do {
            guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
                throw VideoOpenError.noVideoTrack(fileName: url.lastPathComponent)
            }
            track = videoTrack
        } catch let error as VideoOpenError {
            throw error
        } catch {
            throw .unreadable(fileName: url.lastPathComponent)
        }

        guard isPlayable else { throw .unsupported(fileName: url.lastPathComponent) }

        let naturalSize: CGSize
        let transform: CGAffineTransform
        let frameRate: Float
        do {
            (naturalSize, transform, frameRate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        } catch {
            throw .unreadable(fileName: url.lastPathComponent)
        }

        let transformed = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let size = CGSize(width: abs(transformed.width), height: abs(transformed.height))
        guard size.width > 0, size.height > 0, duration.isNumeric, duration.seconds > 0 else {
            throw .unsupported(fileName: url.lastPathComponent)
        }

        return VideoMetadata(duration: duration.seconds, presentationSize: size, nominalFrameRate: Double(frameRate))
    }

    private static func isImageURL(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg"].contains(url.pathExtension.lowercased())
    }

    /// ImageIO applies EXIF orientation before the dimensions are used to map marks.
    private static func loadImage(from url: URL) throws(VideoOpenError) -> VideoMetadata {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String),
              type.conforms(to: .png) || type.conforms(to: .jpeg),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary)
        else { throw .unreadable(fileName: url.lastPathComponent) }

        return VideoMetadata(duration: 0, presentationSize: CGSize(width: image.width, height: image.height),
                             nominalFrameRate: 0, stillImage: image)
    }

}

/// A validated video file and the metadata loaded from it.
nonisolated struct VideoSource: Sendable, Equatable, Hashable {
    var url: URL
    var metadata: VideoMetadata

    var fileName: String { url.lastPathComponent }
    var isStillImage: Bool { metadata.stillImage != nil }
    var displayKind: String { isStillImage ? "image" : "video" }

    static func == (lhs: VideoSource, rhs: VideoSource) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

nonisolated enum VideoOpenError: LocalizedError, Equatable {
    case unreadable(fileName: String)
    case unsupported(fileName: String)
    case noVideoTrack(fileName: String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): "“\(name)” couldn’t be read."
        case .unsupported(let name): "“\(name)” isn’t a supported media format."
        case .noVideoTrack(let name): "“\(name)” doesn’t contain a video track."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .unreadable: "Check that the file still exists and isn’t damaged, then try again."
        case .unsupported, .noVideoTrack: "Open a PNG or JPEG image, or a video that QuickTime Player can play, such as MOV or MP4."
        }
    }
}
