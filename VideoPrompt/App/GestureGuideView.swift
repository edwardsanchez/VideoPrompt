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
                GestureRow(tool: .point, detail: "Marks a spot on the frame you’re looking at.")
                GestureRow(tool: .rectangle, detail: "Outlines an area.")
                GestureRow(tool: .arrow, detail: "Points from where you start to where you let go.")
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
    let tool: AnnotationTool
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: tool.systemImage)
                .font(.title2)
                .foregroundStyle(MarkRenderer.color)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(tool.gestureDescription)
                    .font(.headline)
                Text("\(tool.title). \(detail)")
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
