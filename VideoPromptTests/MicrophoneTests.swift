import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import VideoPrompt

@MainActor
@Suite(.serialized)
struct MicrophoneTests {
    private let suite = "VideoPrompt.mic.\(UUID().uuidString)"
    private let builtIn = Microphone(id: "internal", name: "MacBook Pro Microphone", channels: 1)
    private let wireless = Microphone(id: "usb", name: "Wireless microphone", channels: 2)

    @Test func defaultFollowsSystemAndOverrideSurvivesReconnectAndRelaunch() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var list = MicrophoneList(devices: [builtIn, wireless], defaultID: wireless.id)
        let settings = MicrophoneSettings(defaults: defaults) { list }
        #expect(settings.selection == nil)
        #expect(settings.resolved == wireless)
        list.defaultID = builtIn.id
        settings.refresh()
        #expect(settings.resolved == builtIn)
        settings.selection = wireless.id
        let reopened = MicrophoneSettings(defaults: defaults) { list }
        #expect(reopened.resolved == wireless)
        list.devices = [builtIn]
        reopened.refresh()
        #expect(reopened.resolved == nil)
        let recorder = MicrophoneRecorder(microphones: reopened)
        #expect(throws: AudioRecordingError.inputUnavailable) { try recorder.start() }
        list.devices.append(wireless)
        reopened.refresh()
        #expect(reopened.resolved == wireless)
        reopened.selection = nil
        #expect(MicrophoneSettings(defaults: defaults, readInputs: { list }).resolved == builtIn)
        list.defaultID = nil
        reopened.refresh()
        #expect(reopened.resolved == nil)
    }

    @Test func monoAndBothStereoChannelsShareOneClockAndWAV() throws {
        let url = CaptureStorage.newAudioURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try MicrophoneFile(url: url)
        [Int16](repeating: 0, count: 320).withUnsafeBufferPointer { file.append($0, channels: 1) }
        #expect(file.duration == 0.02)
        #expect(file.level == 0)
        let stereo: [Int16] = [12000, 0, 0, 16000, .max, .max, .min, .min]
        stereo.withUnsafeBufferPointer { file.append($0, channels: 2) }
        #expect(file.level > 0)
        file.close()
        let audio = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        #expect(audio.fileFormat.sampleRate == 16000)
        #expect(audio.fileFormat.channelCount == 1)
        #expect(audio.fileFormat.streamDescription.pointee.mBitsPerChannel == 16)
        #expect(audio.length == 324)
        #expect(file.duration == Double(audio.length) / 16000)
        audio.framePosition = 320
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4))
        try audio.read(into: buffer)
        let data = try #require(buffer.int16ChannelData?[0])
        #expect(Array(UnsafeBufferPointer(start: data, count: 4)) == [6000, 8000, .max, .min])
    }

    @Test func interruptionPausesAndKeepsVideoTake() async throws {
        let harness = CaptureHarness(segments: [])
        await harness.capture.beginRecording()
        harness.recorder.currentTime = 2
        harness.recorder.onInterruption?(.inputUnavailable)
        #expect(harness.capture.phase == .paused)
        #expect(harness.capture.elapsed == 2)
        #expect(harness.capture.alert?.message == AudioRecordingError.inputUnavailable.recoverySuggestion)
        harness.capture.invalidate()
    }

    @Test func systemListContainsOnlyInputsAndBindsTheActualDefault() throws {
        let system = AudioHardwareSystem.shared
        let output = try system.defaultOutputDevice?.uid
        let list = MicrophoneList.current()
        for device in try system.devices where try device.inputStreamConfiguration.isEmpty {
            let uid = try device.uid
            #expect(!list.devices.contains { $0.id == uid })
        }
        guard let uid = try system.defaultInputDevice?.uid else { return }
        let device = try #require(list.devices.first { $0.id == uid })
        let url = CaptureStorage.newAudioURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let input = try MicrophoneInput(device: device, file: MicrophoneFile(url: url))
        #expect(input.deviceUID == uid)
        #expect(try system.defaultOutputDevice?.uid == output)
    }

    /// Opt in only with permission already granted and an external mic set as the Mac’s input.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VIDEOPROMPT_LIVE_MIC"] == "1"))
    func liveSwitchWithSystemPlayback() async throws {
        try #require(AVAudioApplication.shared.recordPermission == .granted)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let system = AudioHardwareSystem.shared
        let output = try system.defaultOutputDevice?.uid
        let original = try #require(try system.defaultInputDevice?.uid)
        var list = MicrophoneList.current()
        let hardware = try system.devices
        let other = try #require(list.devices.first { mic in
            mic.id != original && hardware.contains { device in
                (try? device.uid) == mic.id && (try? device.transportType) == kAudioDeviceTransportTypeBuiltIn
            }
        })
        let settings = MicrophoneSettings(defaults: defaults) { list }
        let url = CaptureStorage.newAudioURL()
        let recorder = MicrophoneRecorder(destination: url, microphones: settings)
        defer {
            recorder.cancel()
            try? FileManager.default.removeItem(at: url)
        }
        let media = try TestMedia()
        let clip = try await media.constantFrameRateClip()
        let player = PlaybackController(source: VideoSource(url: clip, metadata: try await VideoMetadata.load(from: clip)))
        defer { player.invalidate() }
        player.player.play()
        try recorder.start()
        #expect(recorder.activeDeviceUID == original)
        try #require(await waitUntil { recorder.currentTime >= 0.2 })
        let before = recorder.currentTime
        list.defaultID = other.id
        settings.refresh()
        try #require(await waitUntil { recorder.activeDeviceUID == other.id && recorder.currentTime >= before + 0.2 })
        #expect(try system.defaultInputDevice?.uid == original)
        #expect(try system.defaultOutputDevice?.uid == output)
        #expect(player.player.audioOutputDeviceUniqueID == nil)
        settings.selection = original
        let middle = recorder.currentTime
        try #require(await waitUntil { recorder.activeDeviceUID == original && recorder.currentTime >= middle + 0.2 })
        var interruption: AudioRecordingError?
        recorder.onInterruption = { interruption = $0 }
        list.devices.removeAll { $0.id == original }
        settings.refresh()
        try #require(await waitUntil { interruption == .inputUnavailable })
        let audio = try recorder.stop()
        #expect(recorder.activeDeviceUID == nil)
        #expect(audio.duration >= 0.6)
        #expect(try AVAudioFile(forReading: url).length == Int64((audio.duration * 16000).rounded()))
        #expect(try system.defaultOutputDevice?.uid == output)
    }
}
