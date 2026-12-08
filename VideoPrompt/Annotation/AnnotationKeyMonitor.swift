import AppKit
import SwiftUI

/// Which annotation tool a key selects while it's held.
nonisolated enum AnnotationKeyBinding {
    /// Returns the tool for an unmodified A or S key press, or `nil` when the key should be left
    /// alone (other keys, shortcuts with modifiers, or text editing).
    static func tool(characters: String?, modifiers: NSEvent.ModifierFlags, isEditingText: Bool) -> AnnotationTool? {
        guard !isEditingText else { return nil }
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }
        switch characters?.lowercased() {
        case "s": return .rectangle
        case "a": return .arrow
        default: return nil
        }
    }
}

/// Watches for A and S being held in this view's window. Only active while recording, and only
/// when the window is key and no text field is being edited.
struct AnnotationKeyMonitor: NSViewRepresentable {
    var isEnabled: Bool
    var onHeldToolChange: (AnnotationTool?) -> Void

    func makeNSView(context: Context) -> KeyMonitorView {
        KeyMonitorView()
    }

    func updateNSView(_ view: KeyMonitorView, context: Context) {
        view.onHeldToolChange = onHeldToolChange
        view.isEnabled = isEnabled
    }

    static func dismantleNSView(_ view: KeyMonitorView, coordinator: ()) {
        view.stopMonitoring()
    }
}

final class KeyMonitorView: NSView {
    var isEnabled = false {
        didSet {
            if !isEnabled { releaseHeldTool() }
        }
    }
    var onHeldToolChange: ((AnnotationTool?) -> Void)?

    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var heldTool: AnnotationTool?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard let window else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            self?.handle(event) ?? event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.releaseHeldTool()
            }
        }
    }

    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        releaseHeldTool()
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard isEnabled, let window, event.window === window, window.isKeyWindow else { return event }
        guard let tool = AnnotationKeyBinding.tool(
            characters: event.charactersIgnoringModifiers,
            modifiers: event.modifierFlags,
            isEditingText: window.firstResponder is NSText
        ) else { return event }

        switch event.type {
        case .keyDown:
            if heldTool != tool {
                heldTool = tool
                onHeldToolChange?(tool)
            }
            return nil
        case .keyUp:
            if heldTool == tool {
                releaseHeldTool()
            }
            return nil
        default:
            return event
        }
    }

    private func releaseHeldTool() {
        guard heldTool != nil else { return }
        heldTool = nil
        onHeldToolChange?(nil)
    }
}
