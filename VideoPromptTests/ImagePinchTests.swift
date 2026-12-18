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

@MainActor
struct ImagePinchTests {
    @Test func pinchKeepsThePointerFixedWhileRecording() async throws {
        let context = try #require(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 200, y: 0, width: 200, height: 300))
        let bitmap = try #require(context.makeImage())
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let metadata = VideoMetadata(duration: 0, presentationSize: frame.size, nominalFrameRate: 0, stillImage: bitmap)
        let model = VideoWindowModel(source: VideoSource(url: URL(filePath: "/test.png"), metadata: metadata),
                                     recorder: ManualClockRecorder(),
                                     transcriptionFactory: StubTranscription(.failure(StubTranscriptionError())))
        defer { model.close() }
        await model.capture.beginRecording()
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: ZoomableImage(bitmap: bitmap, model: model))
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
        try await pinch(-0.5)
        #expect(try brightness(at: 210) > 0.9)
        #expect(model.visibleMarks.isEmpty)
    }
}
