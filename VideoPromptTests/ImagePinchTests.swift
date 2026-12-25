import AppKit
import SwiftUI
import Testing
@testable import VideoPrompt

/// macOS XCUIAutomation has no pinch action. Send a trackpad magnification
/// sequence to the window so SwiftUI performs gesture recognition and hit testing.
private final class PinchEvent: NSEvent {
    var gesturePhase: NSEvent.Phase = .began
    var delta: CGFloat = 0
    var target = 0
    override var windowNumber: Int { target }
    override var type: NSEvent.EventType { .magnify }
    override var locationInWindow: CGPoint { CGPoint(x: 100, y: 150) }
    override var magnification: CGFloat { delta }
    override var phase: NSEvent.Phase { gesturePhase }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

private final class ScrollEvent: NSEvent {
    var delta: CGSize = .zero
    var number = 0
    weak var target: NSWindow?
    override var window: NSWindow? { target }
    override var windowNumber: Int { number }
    override var type: NSEvent.EventType { .scrollWheel }
    /// NSApplication traces events through this. The default throws for an event it didn't create.
    override var cgEvent: CGEvent? {
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)
    }
    override var locationInWindow: CGPoint { CGPoint(x: 100, y: 150) }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var scrollingDeltaX: CGFloat { delta.width }
    override var scrollingDeltaY: CGFloat { delta.height }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// The test host may be inactive, where a window would otherwise swallow the first click.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
struct ImagePinchTests {
    @Test func pinchAndPanWhileRecordingAndAfterward() async throws {
        let context = try #require(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 200, y: 0, width: 200, height: 300))
        let bitmap = try #require(context.makeImage())
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let media = try TestMedia()
        let url = media.directory.appending(path: "Test.png")
        try #require(NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:])).write(to: url)
        let recorder = ManualClockRecorder()
        let model = ImageBatchModel(
            snapshot: try await BatchStore.openImage(url, in: media.directory.appending(path: "Reviews")),
            makeRecorder: { destination in
                recorder.destination = destination
                return recorder
            }, factory: StubTranscription(.failure(StubTranscriptionError())))
        defer { model.close() }
        await model.beginRecording()
        let target = ImageAnnotationTarget(model: model, index: 0, imageSize: frame.size, showsNotes: false)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = FirstMouseHostingView(rootView: ZoomableImage(bitmap: bitmap, model: target))
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(150))

        func pinch(_ delta: CGFloat) async throws {
            for phase in [NSEvent.Phase.began, .changed, .ended] {
                let event = PinchEvent()
                event.gesturePhase = phase
                event.delta = phase == .changed ? delta : 0
                event.target = window.windowNumber
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        func brightness(at x: CGFloat) throws -> CGFloat {
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            let pixel = Int(x / view.bounds.width * CGFloat(image.pixelsWide))
            return try #require(image.colorAt(x: pixel, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB)).redComponent
        }

        // The black/white boundary at 200 moves to 300 when doubled around x=100.
        #expect(try brightness(at: 250) > 0.9)
        try await pinch(1)
        #expect(try brightness(at: 290) < 0.1)
        #expect(try brightness(at: 310) > 0.9)

        func scroll(_ x: CGFloat) async throws {
            let event = ScrollEvent()
            event.delta = CGSize(width: x, height: 0)
            event.target = window
            event.number = window.windowNumber
            NSApp.sendEvent(event)
            try await Task.sleep(for: .milliseconds(50))
        }

        func drag(from start: CGPoint, to end: CGPoint, halfway: () -> Void = {}) async throws {
            let steps: [(NSEvent.EventType, CGPoint)] = [
                (.leftMouseDown, start),
                (.leftMouseDragged, CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)),
                (.leftMouseDragged, end), (.leftMouseUp, end),
            ]
            for (type, location) in steps {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(50))
                if type == .leftMouseDragged, location != end {
                    halfway()
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
        }

        // Scrolling moves the boundary with the fingers and stops at the image's edge.
        try await scroll(-100)
        #expect(try brightness(at: 190) < 0.1)
        #expect(try brightness(at: 210) > 0.9)
        try await scroll(5000)
        #expect(try brightness(at: 380) < 0.1)

        // The image is at its left edge. Half the thumb's travel shows its center.
        try await drag(from: CGPoint(x: 50, y: 7), to: CGPoint(x: 144, y: 7))
        #expect(try brightness(at: 190) < 0.1)
        #expect(try brightness(at: 210) > 0.9)
        #expect(model.marks(for: 0).isEmpty)

        // Dragging the image draws, whether or not it's recording.
        try await drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 160, y: 140))
        #expect(model.marks(for: 0).count == 1)
        #expect(try brightness(at: 210) > 0.9)
        model.pause()
        try await Task.sleep(for: .milliseconds(50))
        try await drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 160, y: 60))
        #expect(try brightness(at: 210) > 0.9)
        #expect(model.reviewMarks(for: 0).map(\.isSpoken) == [true, false])
        #expect(model.marks(for: 0).last?.shape.kind == "rectangle")

        // Pausing in the middle of a drag drops it, and the next one works.
        await model.beginRecording()
        try await Task.sleep(for: .milliseconds(50))
        try await drag(from: CGPoint(x: 100, y: 200), to: CGPoint(x: 160, y: 240), halfway: { model.pause() })
        #expect(model.marks(for: 0).count == 2)
        try await drag(from: CGPoint(x: 100, y: 200), to: CGPoint(x: 160, y: 240))
        #expect(model.reviewMarks(for: 0).count == 2 && model.markToEdit == model.marks(for: 0).last?.id)

        try await pinch(-0.5)
        #expect(try brightness(at: 210) > 0.9)
    }
}
