import Foundation
import Testing
@testable import VideoPrompt

struct SpeechChunkerTests {
    private func expect(_ chunks: [SpeechChunk], toMatch expected: [(Double, Double)], tolerance: Double = 0.05, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(chunks.count == expected.count, "chunks: \(chunks)", sourceLocation: sourceLocation)
        for (chunk, (start, end)) in zip(chunks, expected) {
            #expect(abs(chunk.start - start) <= tolerance, "start \(chunk.start) ≠ \(start)", sourceLocation: sourceLocation)
            #expect(abs(chunk.end - end) <= tolerance, "end \(chunk.end) ≠ \(end)", sourceLocation: sourceLocation)
        }
    }

    @Test func mergesShortPausesPadsAndDropsBlips() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 12, bursts: [1.0...3.0, 3.3...4.0, 6.0...8.0, 10.0...10.1])

        let chunks = try await SpeechChunker().chunks(in: recording.url)

        // 1–3 s and 3.3–4 s merge across the 0.3 s pause; the 0.1 s blip is dropped; 0.2 s padding on each side.
        expect(chunks, toMatch: [(0.8, 4.2), (5.8, 8.2)])
    }

    @Test func paddingIsClampedToTheRecording() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 3, bursts: [0.0...1.0, 2.5...3.0])

        let chunks = try await SpeechChunker().chunks(in: recording.url)

        expect(chunks, toMatch: [(0.0, 1.2), (2.3, 3.0)])
    }

    @Test func splitsLongSpeechAtTheQuietestPoint() async throws {
        let audio = try TranscriptionTestAudio()
        // Continuous speech with two pauses that are too short to end a chunk.
        let recording = try audio.recording(duration: 70, bursts: [0.0...25.0, 25.3...50.0, 50.3...70.0])

        let chunks = try await SpeechChunker().chunks(in: recording.url)

        // The split lands somewhere inside each 0.3 s pause.
        expect(chunks, toMatch: [(0.0, 25.15), (25.15, 50.15), (50.15, 70.0)], tolerance: 0.2)
        #expect(chunks.allSatisfy { $0.duration <= 30 + 2 * 0.2 })
    }

    @Test func silentRecordingHasNoChunks() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 5, bursts: [])

        let chunks = try await SpeechChunker().chunks(in: recording.url)

        #expect(chunks.isEmpty)
    }

    @Test func thresholdFollowsTheNoiseFloorWithinBounds() {
        let chunker = SpeechChunker()
        #expect(chunker.threshold(for: Array(repeating: -70, count: 100)) == -55)
        #expect(chunker.threshold(for: Array(repeating: -50, count: 100)) == -40)
        #expect(chunker.threshold(for: Array(repeating: -15, count: 100)) == -30)
    }

    @Test func levelsCoverTheWholeRecording() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 2, bursts: [0.5...1.5])

        let levels = try await RecordedAudioReader.levels(of: recording.url)

        #expect(abs(levels.duration - 2) < 0.001)
        #expect(levels.decibels.count == 100)
        #expect(levels.decibels[50] > -20)
        #expect(levels.decibels[5] < -50)
    }

    @Test func unreadableFileThrows() async throws {
        let audio = try TranscriptionTestAudio()
        let url = audio.directory.appending(path: "not-audio.wav")
        try Data("not audio".utf8).write(to: url)

        await #expect(throws: RecordedAudioReadError.unreadable) {
            try await SpeechChunker().chunks(in: url)
        }
    }
}

struct TranscriptionWAVEncoderTests {
    @Test func headerDescribesMono16BitPCM() throws {
        let samples: [Int16] = [0, 1, -1, .max, .min]
        let data = WAVEncoder.encode(samples: samples, sampleRate: 16_000)

        #expect(data.count == 44 + samples.count * 2)
        #expect(String(decoding: data[0..<4], as: UTF8.self) == "RIFF")
        #expect(data.littleEndian(UInt32.self, at: 4) == UInt32(36 + samples.count * 2))
        #expect(String(decoding: data[8..<12], as: UTF8.self) == "WAVE")
        #expect(String(decoding: data[12..<16], as: UTF8.self) == "fmt ")
        #expect(data.littleEndian(UInt32.self, at: 16) == 16)
        #expect(data.littleEndian(UInt16.self, at: 20) == 1)
        #expect(data.littleEndian(UInt16.self, at: 22) == 1)
        #expect(data.littleEndian(UInt32.self, at: 24) == 16_000)
        #expect(data.littleEndian(UInt32.self, at: 28) == 32_000)
        #expect(data.littleEndian(UInt16.self, at: 32) == 2)
        #expect(data.littleEndian(UInt16.self, at: 34) == 16)
        #expect(String(decoding: data[36..<40], as: UTF8.self) == "data")
        #expect(data.littleEndian(UInt32.self, at: 40) == UInt32(samples.count * 2))
        #expect(Int16(bitPattern: data.littleEndian(UInt16.self, at: 50)) == .max)
        #expect(Int16(bitPattern: data.littleEndian(UInt16.self, at: 52)) == .min)
    }

    @Test func encodedChunkRoundTripsThroughAVAudioFile() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 4, bursts: [1.0...2.0])

        let clip = try await RecordedAudioReader.monoPCM16(from: recording.url, start: 1.0, end: 2.5)
        #expect(clip.sampleRate == 16_000)
        #expect(clip.samples.count == 24_000)

        let url = audio.directory.appending(path: "clip.wav")
        try WAVEncoder.encode(samples: clip.samples, sampleRate: clip.sampleRate).write(to: url)
        let levels = try await RecordedAudioReader.levels(of: url)
        #expect(abs(levels.duration - 1.5) < 0.001)
    }
}

extension Data {
    /// Reads a little-endian integer at a byte offset from the start of the data.
    func littleEndian<Value: FixedWidthInteger>(_: Value.Type, at offset: Int) -> Value {
        var value: Value = 0
        for byteIndex in 0..<MemoryLayout<Value>.size {
            let byte = Value(self[startIndex + offset + byteIndex])
            value |= byte << (8 * byteIndex)
        }
        return value
    }
}
