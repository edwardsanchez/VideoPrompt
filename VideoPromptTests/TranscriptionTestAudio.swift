import Foundation
@testable import VideoPrompt

/// Writes deterministic 16 kHz mono WAV recordings with tone bursts over faint noise into a temporary directory.
struct TranscriptionTestAudio: ~Copyable {
    static let sampleRate = 16_000

    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "TranscriptionTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A recording of `duration` seconds with a 440 Hz tone during each burst and faint noise elsewhere.
    func recording(duration: Double, bursts: [ClosedRange<Double>], name: String = "recording.wav") throws -> RecordedAudio {
        let count = Int(duration * Double(Self.sampleRate))
        var generator = SplitMix64(seed: 42)
        var samples = [Int16](repeating: 0, count: count)
        for index in 0..<count {
            let time = Double(index) / Double(Self.sampleRate)
            var value = (Double(generator.next() % 2001) / 1000 - 1) * 0.001
            if bursts.contains(where: { $0.contains(time) }) {
                value += 0.3 * sin(2 * .pi * 440 * time)
            }
            samples[index] = Int16((max(-1, min(1, value)) * Double(Int16.max)).rounded())
        }
        let url = directory.appending(path: name)
        try WAVEncoder.encode(samples: samples, sampleRate: Self.sampleRate).write(to: url)
        return RecordedAudio(url: url, duration: duration)
    }
}

/// A small deterministic random number generator for fixture noise.
private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
