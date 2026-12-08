import SwiftUI

enum GestureGuide {
    static let windowID = "gesture-guide"
    static let hasSeenKey = "hasSeenGestureGuide"
}

/// The first-launch onboarding window, also available from Help.
struct GestureGuideView: View {
    @AppStorage(GestureGuide.hasSeenKey) private var hasSeenGestureGuide = false
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Point at what you mean")
                    .font(.title2.bold())
                Text("Open a video, click Start Recording, and talk through what you see. While recording:")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 14) {
                GestureRow(
                    systemImage: "smallcircle.filled.circle",
                    gesture: "Click the video",
                    detail: "Point. Marks a spot on the frame you’re looking at, whichever tool is selected."
                )
                GestureRow(
                    systemImage: AnnotationTool.rectangle.systemImage,
                    gesture: AnnotationTool.rectangle.gestureDescription,
                    detail: "Rectangle. Outlines an area. Rectangle is the starting tool."
                )
                GestureRow(
                    systemImage: AnnotationTool.arrow.systemImage,
                    gesture: AnnotationTool.arrow.gestureDescription,
                    detail: "Arrow. Points from where you start to where you let go."
                )
            }

            Text("Each mark sticks to the frame on screen when you start the gesture. Play, pause, scrub, and step frames any time. When you stop, VideoPrompt transcribes what you said and saves one JSON file for your coding agent.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Get Started") {
                    hasSeenGestureGuide = true
                    dismissWindow(id: GestureGuide.windowID)
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("gestureGuide.dismiss")
            }
        }
        .padding(28)
        .frame(width: 460)
        .onDisappear {
            hasSeenGestureGuide = true
        }
    }
}

private struct GestureRow: View {
    let systemImage: String
    let gesture: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(MarkRenderer.color)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(gesture)
                    .font(.headline)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    GestureGuideView()
}
