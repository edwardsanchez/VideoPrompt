import AppKit
import SwiftUI

/// What was typed and said about the selected image.
struct NotesSidebar: View {
    static let visibilityKey = "showsImageNotes"

    let model: ImageBatchModel

    private enum Field: Hashable {
        case image(Int)
        case mark(UUID)
    }

    @FocusState private var focus: Field?

    var body: some View {
        let index = model.index
        let marks = model.reviewMarks(for: index)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    section(model.isSingleImage ? "Image" : "Whole Image") {
                        NoteField(text: Binding(get: { model.imageNote(for: index) }, set: { model.setImageNote($0, for: index) }),
                                  prompt: "Add a note…", minimumLines: 3)
                            .focused($focus, equals: .image(index))
                            .accessibilityLabel("Image note")
                            .accessibilityIdentifier("notes.image")
                            .id(index)
                    }

                    section("Marks") {
                        if marks.isEmpty {
                            Text(model.isRecording ? "Click or drag on the image to point while you talk."
                                 : "Click a spot or drag around an area on the image to add a note there.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(marks) { mark in
                            row(mark).id(mark.id)
                        }
                    }

                    let spoken = model.spokenText(for: index)
                    if !spoken.isEmpty {
                        section("What You Said") {
                            Text(spoken.joined(separator: "\n"))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("notes.spoken")
                        }
                    }
                }
                .padding(14)
            }
            .disabled(!model.canEdit)
            .onKeyPress(.escape) {
                guard focus != nil else { return .ignored }
                focus = nil
                return .handled
            }
            .onChange(of: focus) { old, new in
                if case .mark(let id) = old { model.finishEditing(mark: id) }
                if case .mark(let id) = new { model.beginEditing(mark: id) }
            }
            .onChange(of: model.markToEdit, initial: true) {
                guard let id = model.markToEdit else { return }
                // The field may only just be appearing.
                Task {
                    guard model.markToEdit == id else { return }
                    focus = .mark(id)
                    model.markToEdit = nil
                    withAnimation(.smooth) { proxy.scrollTo(id) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Notes")
    }

    private func row(_ mark: ImageBatchModel.ReviewMark) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 4) {
                Text(mark.number, format: .number)
                    .font(.caption.bold())
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(MarkRenderer.color, in: .capsule)
                if mark.isSpoken {
                    Image(systemName: "mic.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Made while recording")
                        .accessibilityLabel("Made while recording")
                }
            }
            .padding(.top, 4)
            // Read the live note. The editor checks it right after each key, before this row updates,
            // and would put back an older copy and move the cursor to the end.
            NoteField(text: Binding(get: { model.note(forMark: mark.id) }, set: { model.setNote($0, forMark: mark.id) }),
                      prompt: "Add a note…")
                .focused($focus, equals: .mark(mark.id))
                .accessibilityLabel("Note for mark \(mark.number)")
                .accessibilityIdentifier("notes.mark.\(mark.number)")
            if !mark.isSpoken {
                Button("Delete Mark \(mark.number)", systemImage: "xmark") { model.deleteMark(mark.id) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Delete this mark and its note")
                    .accessibilityIdentifier("notes.delete.\(mark.number)")
                    .padding(.top, 6)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { focus = .mark(mark.id) }
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// A text view that grows with its text. Unlike a vertical TextField, Return adds a line.
private struct NoteField: View {
    @Binding var text: String
    let prompt: LocalizedStringKey
    var minimumLines = 1

    var body: some View {
        // This copy sets the height. The editor alone would fill all the space offered.
        Text(text.isEmpty || text.hasSuffix("\n") ? text + " " : text)
            .frame(maxWidth: .infinity, minHeight: CGFloat(minimumLines) * 16, alignment: .topLeading)
            .padding(.horizontal, 5)
            .hidden()
            .overlay {
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .scrollDisabled(true)
            }
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(prompt)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .font(.body)
            .padding(.vertical, 6)
            .padding(.horizontal, 3)
            .background(.background.secondary, in: .rect(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(.separator)
            }
    }
}

/// Shows the notes beside an image, and opens them when a new mark needs its note.
struct NotesInspector: ViewModifier {
    let model: ImageBatchModel
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content
            .inspector(isPresented: $isPresented) {
                NotesSidebar(model: model)
                    .background { NoteWindowReader(model: model) }
                    .inspectorColumnWidth(min: 220, ideal: 270, max: 420)
                    .toolbar {
                        ToolbarSpacer(.flexible)
                        ToolbarItem {
                            Button("Notes", systemImage: "sidebar.trailing") { isPresented.toggle() }
                                .help(isPresented ? "Hide notes (⌃⌘I)" : "Show notes (⌃⌘I)")
                                .accessibilityIdentifier("notes.toggle")
                        }
                        .visibilityPriority(.high)
                    }
            }
            .focusedSceneValue(\.showsNotes, $isPresented)
            .onChange(of: model.markToEdit) {
                if model.markToEdit != nil { isPresented = true }
            }
    }
}

/// Adapts the document window to text that isn't part of its document.
private struct NoteWindowReader: NSViewRepresentable {
    let model: ImageBatchModel

    func makeNSView(context: Context) -> NoteWindowView { NoteWindowView(model: model) }

    func updateNSView(_ view: NoteWindowView, context: Context) {
        view.model = model
        view.adoptWindow()
    }

    static func dismantleNSView(_ view: NoteWindowView, coordinator: ()) {
        view.stopMonitoring()
    }
}

private final class NoteWindowView: NSView {
    weak var model: ImageBatchModel?
    private var monitor: Any?

    init(model: ImageBatchModel) {
        self.model = model
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        adoptWindow()
        // Menu shortcuts without modifiers, like A for Approve, would otherwise take keys from the note.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let escape: UInt16 = 53
            guard let window = self?.window, event.window === window,
                  let text = window.firstResponder as? NSTextView, text.isEditable, event.keyCode != escape,
                  event.modifierFlags.isDisjoint(with: [.command, .control]) else { return event }
            text.keyDown(with: event)
            return nil
        }
    }

    /// Notes save themselves. If the document tracked their undo actions, macOS would mark the
    /// source image as edited and ask to save it.
    func adoptWindow() {
        guard let window else { return }
        if let document = window.windowController?.document as? NSDocument, document.hasUndoManager {
            document.hasUndoManager = false
        }
        model?.undoManager = window.undoManager
    }

    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

private extension FocusedValues {
    @Entry var showsNotes: Binding<Bool>?
}

struct NotesCommands: Commands {
    @FocusedValue(\.showsNotes) private var showsNotes

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button(showsNotes?.wrappedValue == true ? "Hide Notes" : "Show Notes") {
                showsNotes?.wrappedValue.toggle()
            }
            .keyboardShortcut("i", modifiers: [.control, .command])
            .disabled(showsNotes == nil)
        }
    }
}
