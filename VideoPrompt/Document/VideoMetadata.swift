import AVFoundation
import CoreGraphics
import Foundation

/// Facts about a source video that the UI and export need before the frame index is ready.
nonisolated struct VideoMetadata: Sendable, Equatable {
    var duration: Double
    /// Display size after applying the track's preferred transform.
    var presentationSize: CGSize
    var nominalFrameRate: Double

    /// Opens the file with AVFoundation and confirms it contains a playable video track.
    static func load(from url: URL) async throws(VideoOpenError) -> VideoMetadata {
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
}

/// A validated video file and the metadata loaded from it.
nonisolated struct VideoSource: Sendable, Equatable, Hashable {
    var url: URL
    var metadata: VideoMetadata

    var fileName: String { url.lastPathComponent }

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
        case .unsupported(let name): "“\(name)” isn’t a video format this Mac can play."
        case .noVideoTrack(let name): "“\(name)” doesn’t contain a video track."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .unreadable: "Check that the file still exists and isn’t damaged, then try again."
        case .unsupported, .noVideoTrack: "Open a video that QuickTime Player can play, such as a MOV or MP4 screen recording."
        }
    }
}
