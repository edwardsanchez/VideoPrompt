import AVFoundation
import Foundation

nonisolated enum RecordedAudioReadError: LocalizedError, Equatable {
    case unreadable
    case emptyFormat

    var errorDescription: String? {
        switch self {
        case .unreadable: "The feedback recording couldn’t be read."
        case .emptyFormat: "The feedback recording has no audio channels."
        }
    }
}

/// Signal levels of a recording, one value per fixed-length analysis frame.
nonisolated struct RecordedAudioLevels: Sendable, Equatable {
    /// Length of one analysis frame in seconds.
    var frameDuration: Double
    /// RMS level of each frame in dBFS, mixed down to mono.
    var decibels: [Float]
    /// Length of the recording in seconds.
    var duration: Double
}

/// Reads PCM audio files with `AVAudioFile`, so any PCM layout and sample rate works.
nonisolated enum RecordedAudioReader {
    /// Level reported for digital silence.
    static let silenceDecibels: Float = -120

    /// Computes per-frame RMS levels without keeping the whole recording in memory.
    @concurrent
    static func levels(of url: URL, frameDuration: Double = 0.02) async throws -> RecordedAudioLevels {
        let file = try openFile(url)
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        let channelCount = Int(format.channelCount)
        guard channelCount > 0, sampleRate > 0 else { throw RecordedAudioReadError.emptyFormat }

        let samplesPerFrame = max(1, Int((sampleRate * frameDuration).rounded()))
        let blockCapacity = AVAudioFrameCount(samplesPerFrame * 512)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockCapacity) else {
            throw RecordedAudioReadError.unreadable
        }

        var decibels: [Float] = []
        decibels.reserveCapacity(Int(file.length) / samplesPerFrame + 1)
        var sumOfSquares: Double = 0
        var samplesInFrame = 0
        var totalSamples: Int64 = 0

        while file.framePosition < file.length {
            try Task.checkCancellation()
            do {
                try file.read(into: buffer)
            } catch {
                throw RecordedAudioReadError.unreadable
            }
            let length = Int(buffer.frameLength)
            guard length > 0, let channels = buffer.floatChannelData else { break }
            totalSamples += Int64(length)
            for index in 0..<length {
                var mixed: Float = 0
                for channel in 0..<channelCount {
                    mixed += channels[channel][index]
                }
                mixed /= Float(channelCount)
                sumOfSquares += Double(mixed * mixed)
                samplesInFrame += 1
                if samplesInFrame == samplesPerFrame {
                    decibels.append(decibelLevel(sumOfSquares: sumOfSquares, count: samplesInFrame))
                    sumOfSquares = 0
                    samplesInFrame = 0
                }
            }
        }
        if samplesInFrame > 0 {
            decibels.append(decibelLevel(sumOfSquares: sumOfSquares, count: samplesInFrame))
        }

        return RecordedAudioLevels(
            frameDuration: Double(samplesPerFrame) / sampleRate,
            decibels: decibels,
            duration: Double(totalSamples) / sampleRate
        )
    }

    /// Reads `start..<end` seconds of the recording as mono 16-bit samples at the file's sample rate.
    @concurrent
    static func monoPCM16(from url: URL, start: Double, end: Double) async throws -> (samples: [Int16], sampleRate: Int) {
        let file = try openFile(url)
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        let channelCount = Int(format.channelCount)
        guard channelCount > 0, sampleRate > 0 else { throw RecordedAudioReadError.emptyFormat }

        let firstFrame = min(file.length, max(0, AVAudioFramePosition((start * sampleRate).rounded())))
        let lastFrame = min(file.length, max(firstFrame, AVAudioFramePosition((end * sampleRate).rounded())))
        let frameCount = AVAudioFrameCount(lastFrame - firstFrame)
        guard frameCount > 0 else { return ([], Int(sampleRate)) }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw RecordedAudioReadError.unreadable
        }
        do {
            file.framePosition = firstFrame
            try file.read(into: buffer, frameCount: frameCount)
        } catch {
            throw RecordedAudioReadError.unreadable
        }
        guard let channels = buffer.floatChannelData else { throw RecordedAudioReadError.unreadable }

        let length = Int(buffer.frameLength)
        var samples = [Int16](repeating: 0, count: length)
        for index in 0..<length {
            var mixed: Float = 0
            for channel in 0..<channelCount {
                mixed += channels[channel][index]
            }
            mixed /= Float(channelCount)
            let clamped = min(1, max(-1, mixed))
            samples[index] = Int16((clamped * Float(Int16.max)).rounded())
        }
        return (samples, Int(sampleRate))
    }

    private static func openFile(_ url: URL) throws -> AVAudioFile {
        do {
            return try AVAudioFile(forReading: url)
        } catch {
            throw RecordedAudioReadError.unreadable
        }
    }

    private static func decibelLevel(sumOfSquares: Double, count: Int) -> Float {
        guard count > 0, sumOfSquares > 0 else { return silenceDecibels }
        let rms = (sumOfSquares / Double(count)).squareRoot()
        return max(silenceDecibels, Float(20 * log10(rms)))
    }
}
