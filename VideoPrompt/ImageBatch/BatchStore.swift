import AVFAudio
import CryptoKit
import Foundation

/// The small .vpbatch document stays at a stable URL for File > Open Recent.
/// Progress and each take live beside it in an app-owned directory. Navigation never
/// rewrites old transcripts or touches the source images.
///
/// A single image has no document. Its directory is named after the image's path, and only
/// exists while there is unfinished feedback.
nonisolated struct BatchStore: Sendable {
    let directory: URL
    var isSingleImage = false
    private let writes = DispatchQueue(label: "app.amorfati.VideoPrompt.batch-progress", qos: .utility)
    private var progressURL: URL { directory.appending(path: "Progress.json") }

    func audioURL(_ id: UUID) -> URL { directory.appending(path: "\(id).wav") }
    private func transcriptURL(_ id: UUID) -> URL { directory.appending(path: "\(id).json") }

    @concurrent
    static func create(urls: [URL], in root: URL) async throws -> URL {
        var seen = Set<URL>()
        let images = try urls.map(\.standardizedFileURL).filter { seen.insert($0).inserted }.map { url in
            try autoreleasepool { try BatchImage(url: url) }
        }
        guard let first = images.first else { throw CocoaError(.fileReadUnknown) }
        let directory = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let name = first.url.deletingPathExtension().lastPathComponent.prefix(36)
        let date = Date.now.formatted(.dateTime.month().day().hour().minute())
            .replacing(":", with: ".").replacing("/", with: "-")
        let count = images.count == 1 ? "1 Image" : "\(images.count) Images"
        var url = directory.appending(component: "\(name) – \(count) – \(date).vpbatch")
        try JSONEncoder().encode(images).write(to: url, options: .atomic)
        var attributes = URLResourceValues()
        attributes.hasHiddenExtension = true
        try? url.setResourceValues(attributes)
        return url
    }

    @concurrent
    static func open(_ url: URL, in root: URL) async throws -> BatchSnapshot {
        let directory = url.deletingLastPathComponent().resolvingSymlinksInPath()
        guard directory.deletingLastPathComponent().path() == root.resolvingSymlinksInPath().path(),
              UUID(uuidString: directory.lastPathComponent) != nil else {
            throw CocoaError(.fileReadNoPermission)
        }
        let images = try JSONDecoder().decode([BatchImage].self, from: Data(contentsOf: url))
        guard images.allSatisfy({ $0.url.isFileURL && $0.width > 0 && $0.height > 0 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try BatchStore(directory: directory).restore(images)
    }

    /// Opens the unfinished review of one image, or an empty one. Nothing is written until
    /// there is feedback to keep.
    @concurrent
    static func openImage(_ url: URL, in root: URL) async throws -> BatchSnapshot {
        let image = try BatchImage(url: url)
        return try BatchStore(directory: imageDirectory(url, in: root), isSingleImage: true).restore([image])
    }

    /// Renames an image's unreadable review, so a new one can start without deleting it.
    static func setAside(_ url: URL, in root: URL) throws {
        let directory = imageDirectory(url, in: root)
        try FileManager.default.moveItem(at: directory, to: directory.appendingPathExtension("damaged-\(UUID().uuidString)"))
    }

    private static func imageDirectory(_ url: URL, in root: URL) -> URL {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let name = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: name, directoryHint: .isDirectory)
    }

    private func restore(_ images: [BatchImage]) throws -> BatchSnapshot {
        let decoder = JSONDecoder()
        var progress = BatchProgress()
        if FileManager.default.fileExists(atPath: progressURL.path(percentEncoded: false)) {
            progress = try decoder.decode(BatchProgress.self, from: Data(contentsOf: progressURL))
        }
        guard progress.isValid(imageCount: images.count) else { throw CocoaError(.fileReadCorruptFile) }

        var transcripts: [UUID: TranscriptionOutput] = [:]
        for index in progress.takes.indices {
            let take = progress.takes[index]
            let transcript = transcriptURL(take.id)
            if FileManager.default.fileExists(atPath: transcript.path(percentEncoded: false)) {
                transcripts[take.id] = try decoder.decode(TranscriptionOutput.self, from: Data(contentsOf: transcript))
            }
            if take.duration == nil {
                // Recover a recording interrupted between a checkpoint and a normal pause.
                let audio = try? AVAudioFile(forReading: audioURL(take.id))
                let length = audio.map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0
                progress.takes[index].duration = max(length, take.visits.last?.time ?? 0, take.marks.last?.mark.anchor.recordingTime ?? 0)
            }
        }
        return BatchSnapshot(store: self, images: images, progress: progress, transcripts: transcripts)
    }

    /// The recorder writes into the directory before the first autosave does.
    func prepareForRecording() throws {
        if isSingleImage { try writes.sync(execute: createDirectory) }
    }

    private func createDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func autosave(_ progress: BatchProgress, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        writes.async {
            let result = Result { try write(progress) }
            Task { @MainActor in
                switch result {
                case .success: completion(nil)
                case .failure(let error): completion(error.localizedDescription)
                }
            }
        }
    }

    /// Closing and quitting must not race a queued autosave or the next open.
    func flush(_ progress: BatchProgress) throws {
        try writes.sync { try write(progress) }
    }

    private func write(_ progress: BatchProgress) throws {
        if isSingleImage {
            guard !progress.isEmpty else {
                do {
                    try FileManager.default.removeItem(at: directory)
                } catch CocoaError.fileNoSuchFile {}
                return
            }
            try createDirectory()
        }
        try JSONEncoder().encode(progress).write(to: progressURL, options: .atomic)
    }

    /// Serialize with the pause checkpoint and the close barrier. A reopen must see
    /// either the queued audio or its durable transcript, even if it happens immediately.
    @MainActor
    func saveTranscript(_ output: TranscriptionOutput, for id: UUID) async throws {
        try await withCheckedThrowingContinuation { continuation in
            writes.async {
                continuation.resume(with: Result {
                    try JSONEncoder().encode(output).write(to: transcriptURL(id), options: .atomic)
                    try? FileManager.default.removeItem(at: audioURL(id))
                })
            }
        }
    }
}
