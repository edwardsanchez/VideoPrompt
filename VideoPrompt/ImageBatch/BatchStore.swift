import AVFAudio
import Foundation

/// Indices refer to the immutable, ordered image list in the batch document.
nonisolated struct BatchProgress: Codable, Equatable, Sendable {
    var selection = 0
    var approved: Set<Int> = []
    var takes: [Take] = []

    var excluded: Set<Int> = []

    init() {}

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        selection = try fields.decode(Int.self, forKey: .selection)
        approved = try fields.decode(Set<Int>.self, forKey: .approved)
        excluded = try fields.decodeIfPresent(Set<Int>.self, forKey: .excluded) ?? []
        takes = try fields.decode([Take].self, forKey: .takes)
    }

    struct Take: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        let startedAt: Date
        var visits: [Visit]
        var marks: [ImageMark] = []
        /// Nil only while the microphone is live. Each take has its own audio clock.
        var duration: Double?
    }

    struct Visit: Codable, Equatable, Sendable {
        let image: Int
        let time: Double
    }

    struct ImageMark: Codable, Equatable, Sendable {
        let image: Int
        let mark: Mark
    }
}

nonisolated struct BatchSnapshot: Sendable {
    let store: BatchStore
    let images: [BatchImage]
    var progress: BatchProgress
    var transcripts: [UUID: TranscriptionOutput]
}

/// The small .vpbatch document stays at a stable URL for File > Open Recent.
/// Progress and each take live beside it in an app-owned directory. Navigation never
/// rewrites old transcripts or touches the source images.
nonisolated struct BatchStore: Sendable {
    let directory: URL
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
        let store = BatchStore(directory: directory)
        let decoder = JSONDecoder()
        let images = try decoder.decode([BatchImage].self, from: Data(contentsOf: url))
        var progress = BatchProgress()
        if FileManager.default.fileExists(atPath: store.progressURL.path(percentEncoded: false)) {
            progress = try decoder.decode(BatchProgress.self, from: Data(contentsOf: store.progressURL))
        }
        guard images.indices.contains(progress.selection), progress.approved.isSubset(of: images.indices),
              progress.excluded.isSubset(of: images.indices), progress.excluded.isDisjoint(with: progress.approved),
              images.allSatisfy({ $0.url.isFileURL && $0.width > 0 && $0.height > 0 }),
              Set(progress.takes.map(\.id)).count == progress.takes.count,
              progress.takes.allSatisfy({ take in
                  take.visits.first?.time == 0 && take.visits.allSatisfy { images.indices.contains($0.image) }
                      && take.marks.allSatisfy { images.indices.contains($0.image) }
              }) else { throw CocoaError(.fileReadCorruptFile) }

        var transcripts: [UUID: TranscriptionOutput] = [:]
        for index in progress.takes.indices {
            let take = progress.takes[index]
            let transcript = store.transcriptURL(take.id)
            if FileManager.default.fileExists(atPath: transcript.path(percentEncoded: false)) {
                transcripts[take.id] = try decoder.decode(TranscriptionOutput.self, from: Data(contentsOf: transcript))
            }
            if take.duration == nil {
                // Recover a recording interrupted between a checkpoint and a normal pause.
                let audio = try? AVAudioFile(forReading: store.audioURL(take.id))
                let length = audio.map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0
                progress.takes[index].duration = max(length, take.visits.last?.time ?? 0, take.marks.last?.mark.anchor.recordingTime ?? 0)
            }
        }
        return BatchSnapshot(store: store, images: images, progress: progress, transcripts: transcripts)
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
