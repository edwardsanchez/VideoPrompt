import Foundation

/// A span of a recording that likely contains speech, in seconds since the recording started.
nonisolated struct SpeechChunk: Sendable, Equatable {
    var start: Double
    var end: Double

    var duration: Double { end - start }
}

/// Splits a recording into speech chunks with an adaptive energy threshold,
/// for providers that return text without timestamps.
nonisolated struct SpeechChunker: Sendable {
    /// Length of one RMS analysis frame.
    var frameDuration: Double = 0.02
    /// How far above the estimated noise floor a frame must be to count as speech.
    var thresholdMarginDecibels: Float = 10
    /// Frames below this level never count as speech, however quiet the room.
    var absoluteFloorDecibels: Float = -55
    /// The threshold never rises above this level, so steady speech isn't mistaken for noise.
    var thresholdCeilingDecibels: Float = -30
    /// Quantile of frame levels used as the noise floor estimate.
    var noiseFloorQuantile: Double = 0.1
    /// Pauses shorter than this stay inside one chunk.
    var mergeGap: Double = 0.6
    /// Silence kept before and after each chunk.
    var padding: Double = 0.2
    /// Chunks longer than this are split at their quietest point.
    var maximumChunkDuration: Double = 30
    /// Speech shorter than this, before padding, is dropped as noise.
    var minimumSpeechDuration: Double = 0.25

    /// Reads the recording and returns its speech chunks in order.
    @concurrent
    func chunks(in url: URL) async throws -> [SpeechChunk] {
        let levels = try await RecordedAudioReader.levels(of: url, frameDuration: frameDuration)
        return chunks(for: levels)
    }

    /// The speech threshold for these frame levels, in dBFS.
    func threshold(for decibels: [Float]) -> Float {
        guard !decibels.isEmpty else { return absoluteFloorDecibels }
        let sorted = decibels.sorted()
        let index = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * noiseFloorQuantile)))
        let noiseFloor = sorted[index]
        return min(thresholdCeilingDecibels, max(absoluteFloorDecibels, noiseFloor + thresholdMarginDecibels))
    }

    func chunks(for levels: RecordedAudioLevels) -> [SpeechChunk] {
        let decibels = levels.decibels
        let frameDuration = levels.frameDuration
        guard !decibels.isEmpty, frameDuration > 0 else { return [] }
        let threshold = threshold(for: decibels)

        // Runs of speech frames as half-open frame ranges.
        var runs: [Range<Int>] = []
        var runStart: Int?
        for (index, level) in decibels.enumerated() {
            if level >= threshold {
                if runStart == nil { runStart = index }
            } else if let start = runStart {
                runs.append(start..<index)
                runStart = nil
            }
        }
        if let start = runStart { runs.append(start..<decibels.count) }

        // Join runs separated by short pauses.
        let mergeGapFrames = Int((mergeGap / frameDuration).rounded())
        var merged: [Range<Int>] = []
        for run in runs {
            if let last = merged.last, run.lowerBound - last.upperBound < mergeGapFrames {
                merged[merged.count - 1] = last.lowerBound..<run.upperBound
            } else {
                merged.append(run)
            }
        }

        // Split long spans at their quietest frame.
        let maximumFrames = max(2, Int((maximumChunkDuration / frameDuration).rounded()))
        var bounded: [Range<Int>] = []
        for span in merged {
            var remaining = span
            while remaining.count > maximumFrames {
                let searchStart = remaining.lowerBound + maximumFrames / 2
                let searchEnd = remaining.lowerBound + maximumFrames
                var quietest = searchStart
                for index in searchStart..<searchEnd where decibels[index] < decibels[quietest] {
                    quietest = index
                }
                bounded.append(remaining.lowerBound..<quietest)
                remaining = quietest..<remaining.upperBound
            }
            bounded.append(remaining)
        }

        // Drop blips, then pad and clamp to the recording.
        let minimumFrames = Int((minimumSpeechDuration / frameDuration).rounded(.up))
        let duration = levels.duration
        var result: [SpeechChunk] = []
        for span in bounded where span.count >= minimumFrames {
            let start = max(0, Double(span.lowerBound) * frameDuration - padding)
            let end = min(duration, Double(span.upperBound) * frameDuration + padding)
            guard end > start else { continue }
            if let last = result.last, start < last.end {
                // Padding made neighbors overlap; share the boundary instead of duplicating audio.
                let boundary = (last.end + start) / 2
                result[result.count - 1].end = boundary
                result.append(SpeechChunk(start: boundary, end: end))
            } else {
                result.append(SpeechChunk(start: start, end: end))
            }
        }
        return result
    }
}
