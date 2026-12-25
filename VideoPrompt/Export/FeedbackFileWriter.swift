import Foundation

/// Writes a feedback file into a folder, usually the one holding the video.
nonisolated enum FeedbackFileWriter {
    enum Mode: Sendable {
        /// Fails with `CocoaError.fileWriteFileExists` if the name is taken.
        case createNew
        /// Overwrites a file with the same name.
        case replace
        /// Adds a number to the name, like `Demo Feedback 2.json`, if the name is taken.
        case keepBoth
    }

    /// Writes `data` and returns where it went.
    @concurrent
    static func write(_ data: Data, named fileName: String, in directory: URL, mode: Mode) async throws -> URL {
        switch mode {
        case .createNew:
            let url = directory.appending(path: fileName)
            try data.write(to: url, options: .withoutOverwriting)
            return url
        case .replace:
            let url = directory.appending(path: fileName)
            try data.write(to: url, options: .atomic)
            return url
        case .keepBoth:
            // `withoutOverwriting` keeps a file another app creates in the meantime safe.
            for number in 2... {
                let url = directory.appending(path: numberedName(fileName, number))
                do {
                    try data.write(to: url, options: .withoutOverwriting)
                    return url
                } catch CocoaError.fileWriteFileExists {
                    continue
                }
            }
            fatalError("Unreachable")
        }
    }

    /// The name Keep Both would use now: the first free one from `Name 2.json` upward.
    static func keepBothName(for fileName: String, in directory: URL) -> String {
        for number in 2... {
            let name = numberedName(fileName, number)
            if !FileManager.default.fileExists(atPath: directory.appending(path: name).path(percentEncoded: false)) {
                return name
            }
        }
        fatalError("Unreachable")
    }

    static func numberedName(_ fileName: String, _ number: Int) -> String {
        let base = (fileName as NSString).deletingPathExtension
        let pathExtension = (fileName as NSString).pathExtension
        return pathExtension.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(pathExtension)"
    }
}

/// A feedback file with the same name is already next to the source.
struct SaveConflict: Identifiable, Equatable {
    let id = UUID()
    var fileName: String
    /// The name Keep Both would use, like `Demo Feedback 2.json`.
    var keepBothName: String
}
