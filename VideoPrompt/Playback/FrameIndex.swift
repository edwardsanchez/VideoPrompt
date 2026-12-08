import AVFoundation
import Foundation

/// The presentation time of every video frame, in display order.
///
/// Frame numbers come from the media's actual sample timestamps, so variable-frame-rate
/// recordings map correctly. Indices are zero-based; the UI and export add one.
nonisolated struct FrameIndex: Sendable, Equatable {
    /// Sorted, de-duplicated presentation times.
    let presentationTimes: [CMTime]
    private let seconds: [Double]

    init(presentationTimes: [CMTime]) {
        let sorted = presentationTimes
            .filter { $0.isNumeric }
            .sorted { CMTimeCompare($0, $1) < 0 }
        var unique: [CMTime] = []
        unique.reserveCapacity(sorted.count)
        for time in sorted where unique.last.map({ CMTimeCompare($0, time) != 0 }) ?? true {
            unique.append(time)
        }
        self.presentationTimes = unique
        self.seconds = unique.map(\.seconds)
    }

    var frameCount: Int { presentationTimes.count }

    /// The zero-based index of the frame on screen at `time`: the last frame whose
    /// presentation time is at or before `time`. Times before the first frame map to frame 0.
    func frameIndex(at time: Double) -> Int {
        guard !seconds.isEmpty else { return 0 }
        // Tolerate floating-point drift between player clock and stored timestamps.
        let target = time + 1e-6
        var low = 0
        var high = seconds.count - 1
        if target < seconds[0] { return 0 }
        while low < high {
            let mid = (low + high + 1) / 2
            if seconds[mid] <= target {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    func presentationTime(ofFrame index: Int) -> CMTime {
        presentationTimes[min(max(index, 0), presentationTimes.count - 1)]
    }
}

nonisolated enum FrameIndexError: LocalizedError {
    case noVideoTrack
    case readFailed(String)
    case noFrames

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: "The video track couldn’t be found."
        case .readFailed(let reason): "The video frames couldn’t be read. \(reason)"
        case .noFrames: "The video doesn’t contain any frames."
        }
    }
}

nonisolated enum FrameIndexer {
    /// Reads every video sample's timing without decoding the frames.
    @concurrent
    static func buildIndex(for url: URL) async throws -> FrameIndex {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw FrameIndexError.noVideoTrack
        }
        let duration = try await asset.load(.duration)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { throw FrameIndexError.readFailed("The track can’t be read.") }
        let provider = reader.outputProvider(for: output)
        do {
            try reader.start()
        } catch {
            throw FrameIndexError.readFailed(error.localizedDescription)
        }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var times: [CMTime] = []
        while let buffer = try await provider.next() {
            try Task.checkCancellation()
            let count = buffer.sampleCount
            guard count > 0 else { continue }
            if count == 1 {
                times.append(buffer.outputPresentationTimeStamp)
            } else {
                let timing = buffer.withUnsafeSampleBuffer { try? $0.outputSampleTimingInfos() } ?? []
                times.append(contentsOf: timing.map(\.presentationTimeStamp))
            }
        }
        if reader.status == .failed {
            throw FrameIndexError.readFailed(reader.error?.localizedDescription ?? "")
        }

        // Drop samples that fall outside the presented timeline (edit-list pre-roll).
        let visible = times.filter { time in
            time.isNumeric && time.seconds > -1e-6 && (!duration.isNumeric || CMTimeCompare(time, duration) < 0)
        }
        let index = FrameIndex(presentationTimes: visible.isEmpty ? times : visible)
        guard index.frameCount > 0 else { throw FrameIndexError.noFrames }
        return index
    }
}
