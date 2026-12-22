import CoreAudio
import Foundation
import Observation
import os

nonisolated struct Microphone: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let channels: UInt32
}

nonisolated struct MicrophoneList: Equatable, Sendable {
    var devices: [Microphone] = []
    var defaultID: String?

    static func current() -> Self {
        let system = AudioHardwareSystem.shared
        let devices = (try? system.devices) ?? []
        let inputs = devices.compactMap { device -> Microphone? in
            guard (try? device.isAlive) == true, (try? device.isHidden) != true,
                  let buffers = try? device.inputStreamConfiguration,
                  let uid = try? device.uid, let name = try? device.name else { return nil }
            let channels = buffers.reduce(0) { $0 + $1.mNumberChannels }
            guard channels > 0 else { return nil }
            return Microphone(id: uid, name: name, channels: channels)
        }
        return Self(devices: inputs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                    defaultID: try? system.defaultInputDevice?.uid)
    }
}

/// Shared by Settings and all recording windows. A nil preference follows the macOS input.
@MainActor @Observable
final class MicrophoneSettings {
    private static let key = "microphoneUID"
    private let defaults: UserDefaults
    private let readInputs: () -> MicrophoneList
    private(set) var inputs: MicrophoneList
    var selection: String? {
        didSet { defaults.set(selection, forKey: Self.key) }
    }

    var resolved: Microphone? {
        let id = selection ?? inputs.defaultID
        return inputs.devices.first { $0.id == id }
    }

    @ObservationIgnored private var listener: AudioObjectPropertyListenerBlock?
    private static let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]

    init(defaults: UserDefaults, readInputs: (() -> MicrophoneList)? = nil) {
        self.defaults = defaults
        selection = defaults.string(forKey: Self.key)
        self.readInputs = readInputs ?? MicrophoneList.current
        inputs = self.readInputs()
        guard readInputs == nil else { return }

        let listener: AudioObjectPropertyListenerBlock = { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        self.listener = listener
        for selector in Self.selectors {
            var address = PropertyAddress(selector)
            let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, nil, listener)
            if status != noErr {
                Logger(subsystem: "app.amorfati.VideoPrompt", category: "Recording")
                    .error("Could not monitor microphone changes: \(status)")
            }
        }
    }

    func refresh() {
        inputs = readInputs()
    }

    isolated deinit {
        guard let listener else { return }
        for selector in Self.selectors {
            var address = PropertyAddress(selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, nil, listener)
        }
    }
}
