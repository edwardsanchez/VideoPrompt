import AppKit
import SwiftUI

struct ImageBatchView: View {
    @Bindable var model: ImageBatchModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var detailWidth: CGFloat = 0

    var body: some View {
        NavigationSplitView {
            BatchSidebar(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 250, max: 440)
                .navigationTitle("Image Batch")
        } detail: {
            VStack(spacing: 0) {
                BatchBanner(model: model)
                BatchStage(model: model, index: model.index)
                    .id(model.index)
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { detailWidth = $0 }
            .toolbar(removing: .title)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.selectedImage.name)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityIdentifier("batch.filename")
                        Text("\(model.index + 1) of \(model.images.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    // Leave room for the recording status and actions even with a long filename.
                    .frame(maxWidth: 180, alignment: .leading)
                    .help(model.selectedImage.url.path(percentEncoded: false))
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    // Keep Finish Review visible when elapsed time reaches double-digit minutes.
                    BatchStatus(model: model, compact: detailWidth < 550)
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.toggleRecording()
                    } label: {
                        Label(model.recordTitle, systemImage: model.isRecording ? "pause.circle.fill" : "record.circle")
                            .background {
                                if model.isRecording && colorScheme == .light {
                                    Circle().fill(.black.opacity(0.65)).padding(0.5)
                                }
                            }
                    }
                    .foregroundStyle(model.isRecording ? Color.white : Color.red)
                    .disabled(!model.canRecord)
                    .help("\(model.recordTitle) (⇧⌘R)")
                    .accessibilityIdentifier("batch.record")
                }
                .visibilityPriority(.high)
                ToolbarItem(placement: .primaryAction) {
                    Button(action: model.finishReview) {
                        Text("Finish Review")
                            .padding(.horizontal, 8)
                    }
                    .disabled(!model.canFinish)
                    .help("Export all approvals and feedback (⇧⌘E)")
                    .accessibilityIdentifier("batch.finish")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.toggleApproval()
                    } label: {
                        if model.isApproved {
                            Label("Revoke Approval", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Label("Approve Image", systemImage: "checkmark.circle")
                        }
                    }
                    .help(model.isApproved ? "Revoke approval (A)" : "Approve and advance (A)")
                    .accessibilityIdentifier("batch.approve")
                    .disabled(model.isFinishing)
                }
                .visibilityPriority(.high)
            }
        }
        .frame(minWidth: 780, minHeight: 400)
        .focusedSceneValue(\.imageBatch, model)
        .onAppear { model.processPendingTakes() }
        .onDisappear { model.close() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            model.close()
        }
        .alert("Recording Error", item: $model.recordingError) { _ in } message: { message in
            Text(message)
        }
    }
}

private struct BatchSidebar: View {
    @Bindable var model: ImageBatchModel

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: $model.selection) {
                ForEach(model.images.enumerated(), id: \.offset) { index, image in
                    HStack(spacing: 10) {
                        BatchThumbnail(image: image)
                        Text(image.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        if model.progress.approved.contains(index) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .accessibilityLabel("Approved")
                                .accessibilityIdentifier("batch.approved.\(index)")
                        }
                    }
                    .padding(.vertical, 4)
                    .help(image.url.path(percentEncoded: false))
                    .tag(index)
                    // A belongs to Approve Image even when the sidebar has keyboard focus.
                    .typeSelectEquivalent("")
                    .accessibilityIdentifier("batch.row.\(index)")
                }
            }
            .listStyle(.sidebar)
            .disabled(model.isFinishing)
            .onChange(of: model.index, initial: true) {
                proxy.scrollTo(model.index)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Text("\(model.progress.approved.count) of \(model.images.count) approved")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(.bar)
                .accessibilityIdentifier("batch.count")
        }
    }
}

private struct BatchThumbnail: View {
    let image: BatchImage
    @State private var thumbnail: CGImage?

    var body: some View {
        ZStack {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .background(.white)
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 52, height: 44)
        .clipShape(.rect(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: image.id) {
            thumbnail = try? await image.decode(maxPixels: 128)
        }
    }
}

private struct BatchStatus: View {
    let model: ImageBatchModel
    let compact: Bool

    var body: some View {
        HStack(spacing: 6) {
            if model.isRecording {
                Image(systemName: "mic.fill").foregroundStyle(.red)
                if !compact { MicrophoneWaveform { model.microphoneLevel } }
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    Text(Timecode.elapsedString(for: model.elapsed)).monospacedDigit()
                }
            } else if model.isRequestingPermission {
                Text("Waiting for microphone…")
            } else if model.isFinishing || model.isTranscribing {
                ProgressView().controlSize(.small)
                Text(model.isTranscribing ? "Transcribing…" : "Exporting…")
            } else if !model.progress.takes.isEmpty {
                Text("Paused \(Timecode.elapsedString(for: model.elapsed))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("batch.status")
    }
}

private struct BatchBanner: View {
    let model: ImageBatchModel

    var body: some View {
        if let message = model.saveError ?? model.transcriptionError ?? model.exportError {
            HStack {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                if model.saveError != nil {
                    Text("Couldn’t autosave. \(message)")
                    Spacer()
                    Button("Retry", action: model.autosave)
                } else if model.transcriptionError != nil {
                    Text("Couldn’t transcribe. \(message)")
                    Spacer()
                    Button("Retry", action: model.retryTranscription)
                } else {
                    Text("Couldn’t export. \(message)")
                    Spacer()
                    Button("Choose Folder…") { Task { await chooseFolder() } }
                }
            }
            .padding(10)
            .background(.bar)
        } else if let folder = model.exportedFolder {
            HStack {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Exported to “\(folder.lastPathComponent)”.")
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([folder.appending(path: "Review.json")])
                }
            }
            .padding(10)
            .background(.bar)
            .accessibilityIdentifier("batch.exported")
        }
    }

    private func chooseFolder() async {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        guard await panel.begin() == .OK, let directory = panel.url else { return }
        model.retryExport(in: directory)
    }
}
