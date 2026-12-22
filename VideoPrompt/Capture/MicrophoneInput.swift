import AudioToolbox
import AVFAudio
import Foundation
import Synchronization

/// One WAV per take, even when Core Audio changes the input device mid-recording.
nonisolated final class MicrophoneFile: Sendable {
    static let sampleRate = 16_000.0
    static let framesPerBuffer: UInt32 = 320
    let url: URL

    private struct Writer {
        var file: AVAudioFile?
        let buffer: AVAudioPCMBuffer
        var frames: Int64 = 0
        var level = 0.0
        var failed = false
    }
    private let writer: Mutex<Writer>

    init(url: URL) throws {
        self.url = url
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.sampleRate,
                                         channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.framesPerBuffer)
        else { throw AudioRecordingError.couldNotStart }
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: .pcmFormatInt16, interleaved: true)
        writer = Mutex(Writer(file: file, buffer: buffer))
    }

    var duration: Double { writer.withLock { Double($0.frames) / Self.sampleRate } }
    var level: Double { writer.withLock { $0.level } }
    var failed: Bool { writer.withLock { $0.failed } }

    func close() {
        writer.withLock { $0.file = nil }
    }

    /// A wireless receiver can put a different transmitter on each side of a stereo pair.
    func append(_ samples: UnsafeBufferPointer<Int16>, channels: Int) {
        guard channels == 1 || channels == 2 else { return }
        let count = samples.count / channels
        guard count > 0, count <= Self.framesPerBuffer else { return }
        writer.withLock { state in
            guard let file = state.file, !state.failed,
                  let mono = state.buffer.int16ChannelData?[0] else { return }
            var energy = 0.0
            for frame in 0..<count {
                let sample = channels == 1 ? samples[frame]
                    : Int16((Int(samples[2 * frame]) + Int(samples[2 * frame + 1])) / 2)
                mono[frame] = sample
                energy += Double(sample) * Double(sample)
            }
            state.buffer.frameLength = AVAudioFrameCount(count)
            do {
                try file.write(from: state.buffer)
                state.frames += Int64(count)
                let rms = sqrt(energy / Double(count)) / 32768
                state.level = MicrophoneRecorder.level(decibels: 20 * log10(rms))
            } catch {
                state.failed = true
            }
        }
    }
}

/// An input-only queue. Binding the UID here never changes the Mac's input or output.
@MainActor
final class MicrophoneInput {
    let device: Microphone
    private let queue: AudioQueueRef

    init(device: Microphone, file: MicrophoneFile) throws {
        let channels = min(device.channels, 2)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: MicrophoneFile.sampleRate,
                                         channels: channels, interleaved: true) else { throw AudioRecordingError.couldNotStart }
        var input: AudioQueueRef?
        let callbacks = DispatchQueue(label: "app.amorfati.VideoPrompt.microphone")
        try Self.check(AudioQueueNewInputWithDispatchQueue(&input, format.streamDescription, 0, callbacks) {
            @Sendable queue, buffer, _, _, _ in
            let data = buffer.pointee.mAudioData.assumingMemoryBound(to: Int16.self)
            let count = Int(buffer.pointee.mAudioDataByteSize) / MemoryLayout<Int16>.size
            file.append(UnsafeBufferPointer(start: data, count: count), channels: Int(channels))
            AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        })
        guard let input else { throw AudioRecordingError.couldNotStart }
        self.queue = input
        self.device = device

        var uid = device.id as CFString
        try withUnsafePointer(to: &uid) {
            try Self.check(AudioQueueSetProperty(input, kAudioQueueProperty_CurrentDevice, $0, UInt32(MemoryLayout<CFString>.size)))
        }
        let bytes = MicrophoneFile.framesPerBuffer * format.streamDescription.pointee.mBytesPerFrame
        for _ in 0..<3 {
            var buffer: AudioQueueBufferRef?
            try Self.check(AudioQueueAllocateBuffer(input, bytes, &buffer))
            guard let buffer else { throw AudioRecordingError.couldNotStart }
            try Self.check(AudioQueueEnqueueBuffer(input, buffer, 0, nil))
        }
    }

    var deviceUID: String? {
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: uid))
        guard AudioQueueGetProperty(queue, kAudioQueueProperty_CurrentDevice, &uid, &size) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    func start() throws {
        try Self.check(AudioQueueStart(queue, nil))
        guard deviceUID == device.id else { throw AudioRecordingError.inputUnavailable }
    }

    isolated deinit {
        AudioQueueStop(queue, true)
        AudioQueueDispose(queue, true)
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
