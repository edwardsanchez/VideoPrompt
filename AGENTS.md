# VideoPrompt agent guide

## Project

- Work in the existing `VideoPrompt.xcodeproj` and `VideoPrompt` scheme. The app is macOS-only, uses SwiftUI and SwiftData, and targets macOS 27.2. Preserve the Xcode JSON project configuration at `VideoPrompt.xcodeproj/project.xcproj`.
- Organize code by feature as it grows. Keep playback, feedback capture, transcription, and export independently testable. Keep small private helpers with their owners and prefer Apple frameworks when they meet the need.
- Use AVFoundation for media. Keep AppKit bridges narrow and use them where native window, file, or input behavior requires them.

## Swift and concurrency

- Write Swift 6.2-compatible code and follow strict concurrency even where the current target settings enforce fewer checks.
- Use `@Observable` for new shared UI state. Mark UI-owned models `@MainActor`, use `@State` for view-owned values or models, and inject externally owned state. Keep one source of truth for playback and recording in each video window.
- Prefer structured `async`/`await`, `AsyncSequence`, and actor isolation. Give longer-lived tasks and AVFoundation observers an explicit owner and cancel or remove them when the window, video, or recording changes. Discard late results from superseded sessions.
- Keep expensive work off the main actor and UI mutations on it. Pass immutable `Sendable` values or stable identifiers across isolation boundaries. Resolve actor isolation at its source and avoid unchecked sendability or dispatching to the main queue as a workaround.
- Use modern Foundation APIs, readable names, and typed errors. Surface recoverable failures in the UI. Use `Logger` for diagnostics and omit credentials, private file paths, audio, and transcript contents from logs.

## SwiftUI and macOS interaction

- Keep view bodies declarative. Put state transitions, file I/O, media orchestration, and provider requests outside rendering code. Extract substantial UI sections into named views and use previews with isolated fixtures where helpful.
- Do not use `GeometryReader`. Prefer native layout and container-aware APIs. Use a narrowly scoped `onGeometryChange` when SwiftUI needs measured bounds, or use the playback surface's actual video rect for video-coordinate mapping. Keep frame-rate updates local to the views that need them.
- Use native SwiftUI toolbar items, app commands, sheets, and Settings. Route menu items, keyboard shortcuts, and toolbar controls through the same actions for the focused window. Give interactive controls accessible labels and use `Button` for actions.
- Keep the video aspect ratio and annotation alignment as the window resizes. Use `.smooth` for ordinary animation and `.spring` or `.bouncy` when the interaction calls for it. Avoid `.easeInOut`, `.easeIn`, and `.easeOut` unless Edward asks for one.

## SwiftData and user files

- Keep SwiftData models focused on durable app-owned data. Keep transient player and recording state in memory. Source videos and exported feedback are user files with their own lifetimes. Store API credentials in Keychain.
- Keep model operations behind a clear owner. Access each `ModelContext` on its owning actor and pass persistent identifiers or immutable `Sendable` snapshots across actor boundaries.
- Use in-memory model containers for unit tests and previews by default. Use temporary disk stores when testing persistence or migration. Once a schema ships, freeze its historical model types and test changes by opening a store from the preceding schema.

## Verification

- Add and run focused tests for the requested acceptance criteria and concrete regression risks. Use Swift Testing for unit and integration tests and XCTest for UI automation. Check observable behavior with deterministic media, temporary exports, and injected transcription fixtures.
- **Test selectively.** Do not run the full test suite for every change. Use `-only-testing` to run the smallest set of tests that proves the changed behavior and its relevant regression risks. On retries, rerun only the failing or affected tests. Run the full suite only when explicitly requested or when a broad change requires it; explain why.
- On the Mac, build and run the `VideoPrompt` scheme. For example, when changing source opening:

  ```sh
  xcodebuild test -project VideoPrompt.xcodeproj -scheme VideoPrompt \
    -destination 'platform=macOS,arch=arm64' \
    -only-testing:VideoPromptTests/VideoOpeningTests
  ```

- Verify native interactions with the running app or UI tests. Check visual details in the running app. Use stable accessibility identifiers to locate controls and assert user-visible state or the exported data.
- Stub external providers in automated tests. Keep build output and test artifacts outside tracked source. Diagnose failing checks and use equivalent local verification if the primary harness is unavailable. Report what passed and any remaining verification gaps.
