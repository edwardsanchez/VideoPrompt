import Foundation
import os

/// Earlier builds ran in the App Sandbox, which kept settings inside the app's container. This
/// copies them to the regular preferences once, so the vocabulary and engine choice carry over.
enum SandboxSettingsImport {
    static let doneKey = "importedSandboxSettings"
    static let keys = [GestureGuide.hasSeenKey, TranscriptionProvider.defaultsKey, VocabularyStorage.defaultsKey]

    private static let logger = Logger(subsystem: "app.amorfati.VideoPrompt", category: "Settings")

    static var containerPreferencesURL: URL? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        return URL.homeDirectory.appending(path: "Library/Containers/\(bundleID)/Data/Library/Preferences/\(bundleID).plist")
    }

    static func runIfNeeded(defaults: UserDefaults = .standard, from url: URL? = containerPreferencesURL) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        guard let url, let data = try? Data(contentsOf: url),
              let old = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return }
        var imported = 0
        for key in keys where defaults.object(forKey: key) == nil {
            if let value = old[key] {
                defaults.set(value, forKey: key)
                imported += 1
            }
        }
        logger.info("Imported \(imported, privacy: .public) settings from the sandbox container")
    }
}
