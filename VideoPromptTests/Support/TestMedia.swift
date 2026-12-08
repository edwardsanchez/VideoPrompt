import AVFoundation
import CoreVideo
import Foundation
import Testing

/// Deterministic media generated at test time inside a unique temporary directory.
///
/// Every frame gets a distinct fill color so encoders can't merge neighboring frames.
nonisolated final class TestMedia {
    static let size = CGSize(width: 160, height: 90)
    static let timescale: CMTimeScale = 600

    /// 30 fps for 2 s.
    static let constantFrameRate = 30
    static let constantFrameCount = 60
    static let constantDuration = 2.0

    /// Irregular timestamps. A uniform rate of 5 fps (10 frames / 2 s) would put
    /// 0.5 s at frame 2, but the third written frame there is frame 3.
    static let variableTimes: [Double] = [0, 0.1, 0.15, 0.5, 0.52, 0.9, 1.0, 1.4, 1.45, 1.9]
    static let variableDuration = 2.0

    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "VideoPromptTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    static func cmTime(_ seconds: Double) -> CMTime {
        CMTime(value: CMTimeValue((seconds * Double(timescale)).rounded()), timescale: timescale)
    }

    static var constantTimes: [Double] {
        (0..<constantFrameCount).map { Double($0) / Double(constantFrameRate) }
    }

    // MARK: Clips

    func constantFrameRateClip(fileType: AVFileType = .mov) async throws -> URL {
        let ext = fileType == .mp4 ? "mp4" : "mov"
        let url = directory.appending(path: "cfr-\(UUID().uuidString).\(ext)")
        try await Self.writeVideo(
            to: url,
            fileType: fileType,
            times: Self.constantTimes.map(Self.cmTime),
            end: Self.cmTime(Self.constantDuration)
        )
        return url
    }

    func variableFrameRateClip() async throws -> URL {
        let url = directory.appending(path: "vfr-\(UUID().uuidString).mov")
        try await Self.writeVideo(
            to: url,
            fileType: .mov,
            times: Self.variableTimes.map(Self.cmTime),
            end: Self.cmTime(Self.variableDuration)
        )
        return url
    }

    func garbageFile() throws -> URL {
        let url = directory.appending(path: "garbage.mov")
        var generator = SplitMix64(seed: 42)
        let bytes = (0..<4096).map { _ in UInt8(truncatingIfNeeded: generator.next()) }
        try Data(bytes).write(to: url)
        return url
    }

    func audioOnlyFile() throws -> URL {
        let url = directory.appending(path: "audio-only.m4a")
        let sampleRate = 44_100.0
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
        ]
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let frames = AVAudioFrameCount(sampleRate)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
                  let channel = buffer.floatChannelData?[0] else {
                throw TestMediaError.bufferUnavailable
            }
            buffer.frameLength = frames
            for frame in 0..<Int(frames) {
                channel[frame] = Float(sin(2 * Double.pi * 440 * Double(frame) / sampleRate)) * 0.25
            }
            try file.write(from: buffer)
        }
        return url
    }

    // MARK: Writing

    private static func writeVideo(to url: URL, fileType: AVFileType, times: [CMTime], end: CMTime) async throws {
        let width = Int(size.width)
        let height = Int(size.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw TestMediaError.writerFailed("Can't add input") }
        writer.add(input)
        guard writer.startWriting() else { throw TestMediaError.writerFailed(writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: .zero)

        for (frame, time) in times.enumerated() {
            let deadline = ContinuousClock.now + .seconds(10)
            while !input.isReadyForMoreMediaData {
                guard ContinuousClock.now < deadline else { throw TestMediaError.writerFailed("Input never became ready") }
                try await Task.sleep(for: .milliseconds(2))
            }
            let buffer = try makePixelBuffer(frame: frame, width: width, height: height, pool: adaptor.pixelBufferPool)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw TestMediaError.writerFailed(writer.error?.localizedDescription ?? "Append failed")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw TestMediaError.writerFailed(writer.error?.localizedDescription ?? "Status \(writer.status.rawValue)")
        }
    }

    private static func makePixelBuffer(frame: Int, width: Int, height: Int, pool: CVPixelBufferPool?) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        if let pool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
        } else {
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        }
        guard let pixelBuffer else { throw TestMediaError.bufferUnavailable }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { throw TestMediaError.bufferUnavailable }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let pixels = base.assumingMemoryBound(to: UInt8.self)

        let blue = UInt8(truncatingIfNeeded: frame &* 37)
        let green = UInt8(truncatingIfNeeded: frame &* 91 &+ 64)
        let red = UInt8(truncatingIfNeeded: frame &* 13 &+ 128)
        // A white block that moves with the frame number adds a second, spatial difference.
        let blockX = (frame * 7) % (width - 16)
        for y in 0..<height {
            let row = pixels + y * bytesPerRow
            for x in 0..<width {
                let inBlock = x >= blockX && x < blockX + 16 && y >= 20 && y < 36
                let pixel = row + x * 4
                pixel[0] = inBlock ? 255 : blue
                pixel[1] = inBlock ? 255 : green
                pixel[2] = inBlock ? 255 : red
                pixel[3] = 255
            }
        }
        return pixelBuffer
    }
}

nonisolated enum TestMediaError: Error {
    case writerFailed(String)
    case bufferUnavailable
}

nonisolated private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Polls `condition` on the main actor until it holds or the timeout passes.
@MainActor
func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}
