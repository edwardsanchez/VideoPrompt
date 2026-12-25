import AppKit
import AVFoundation
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class VideoPromptUITests: XCTestCase {
    private var workDirectory: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        workDirectory = FileManager.default.temporaryDirectory
            .appending(path: "VideoPromptUITests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDirectory)
    }

    @MainActor
    private func launchApp(hasSeenGuide: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-VideoPromptUITesting"]
        app.launchEnvironment["VIDEOPROMPT_UITEST_GESTURE_GUIDE"] = hasSeenGuide ? "hide" : "show"
        app.launch()
        return app
    }

    // MARK: Onboarding

    @MainActor
    func testGestureGuideShowsOnFirstLaunchAndFromHelp() throws {
        let app = launchApp(hasSeenGuide: false)

        let dismiss = app.buttons["gestureGuide.dismiss"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 10), "The gesture guide should appear on first launch")
        for gesture in ["Click to point", "Drag to draw a rectangle"] {
            let row = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@ OR label BEGINSWITH %@", gesture, gesture)).firstMatch
            XCTAssertTrue(row.exists, "The guide explains “\(gesture)”")
        }
        attachScreenshot(app, name: "Gesture guide")

        dismiss.click()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 5))

        app.menuBars.menuBarItems["Help"].click()
        app.menuItems["VideoPrompt Gestures"].click()
        XCTAssertTrue(app.buttons["gestureGuide.dismiss"].waitForExistence(timeout: 5), "Help should reopen the guide")
        app.buttons["gestureGuide.dismiss"].click()
        app.terminate()

        // Once dismissed, it stays out of the way on later launches.
        let relaunched = XCUIApplication()
        relaunched.launchArguments = ["-VideoPromptUITesting"]
        relaunched.launch()
        XCTAssertFalse(relaunched.buttons["gestureGuide.dismiss"].waitForExistence(timeout: 3))
    }

    // MARK: Full workflow

    // MARK: Settings

    @MainActor
    func testVocabularyRowsCanBeAddedAndRemoved() throws {
        let app = launchApp(hasSeenGuide: true)
        app.typeKey(",", modifierFlags: .command)

        let add = app.buttons["settings.vocabulary.add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Settings shows the vocabulary list")
        XCTAssertTrue(app.descendants(matching: .any)["settings.vocabulary.empty"].firstMatch.exists, "The list starts empty")

        add.click()
        app.typeText("Jeff")
        let word = app.textFields["settings.vocabulary.word"].firstMatch
        XCTAssertTrue(word.waitForExistence(timeout: 2))
        word.click()
        word.typeText("Jev")
        add.click()
        app.typeText("Quillow")

        let words = app.textFields.matching(identifier: "settings.vocabulary.word")
        let heard = app.textFields.matching(identifier: "settings.vocabulary.heardAs")
        XCTAssertEqual(words.count, 2)
        XCTAssertEqual(heard.element(boundBy: 0).value as? String, "Jeff", "A new row's Replace field is focused")
        XCTAssertEqual(words.element(boundBy: 0).value as? String, "Jev")
        XCTAssertEqual(heard.element(boundBy: 1).value as? String, "Quillow")
        attachScreenshot(app, name: "Vocabulary settings")

        app.buttons.matching(identifier: "settings.vocabulary.remove").element(boundBy: 1).click()
        XCTAssertEqual(words.count, 1)
        XCTAssertEqual(words.element(boundBy: 0).value as? String, "Jev")
    }

    @MainActor
    func testChoosingElevenLabsAsksForAnAPIKey() throws {
        let app = launchApp(hasSeenGuide: true)
        app.typeKey(",", modifierFlags: .command)

        let provider = app.popUpButtons["settings.provider"].firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout: 5), "Settings shows the engine choice")
        XCTAssertFalse(app.secureTextFields["settings.apiKey"].exists, "Apple Speech needs no key")

        provider.click()
        app.menuItems["ElevenLabs Scribe"].click()
        let key = app.secureTextFields["settings.apiKey"].firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 2), "ElevenLabs asks for a key")
        let status = app.staticTexts["settings.apiKeyStatus"].firstMatch
        func waitForStatus(_ text: String) {
            expectation(for: NSPredicate(format: "label == %@ OR value == %@", text, text), evaluatedWith: status)
            waitForExpectations(timeout: 3)
        }
        waitForStatus("No key saved")

        key.click()
        key.typeText("xi-uitest\r")
        waitForStatus("Saved in Keychain")
        attachScreenshot(app, name: "ElevenLabs settings")

        app.buttons["settings.removeKey"].click()
        waitForStatus("No key saved")
        provider.click()
        app.menuItems["Apple Speech (on this Mac)"].click()
        XCTAssertFalse(app.secureTextFields["settings.apiKey"].waitForExistence(timeout: 1))
    }

    @MainActor
    func testDraggingTimelineWhilePlayingLeavesVideoPaused() async throws {
        let url = workDirectory.appending(path: "Scrub.mov")
        try UITestVideo.write(to: url, frameCount: 600, framesPerSecond: 30)
        let app = launchApp(hasSeenGuide: true)
        if app.windows["open-panel"].firstMatch.waitForExistence(timeout: 3) {
            app.typeKey(.escape, modifierFlags: [])
        }
        let applicationURL = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "app.amorfati.VideoPrompt").first?.bundleURL)
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: applicationURL, configuration: .init())
        let frames = app.descendants(matching: .any)["playback.frame"].firstMatch
        XCTAssertTrue(waitFor(frames, labelContains: "1 of 600", timeout: 10))
        let transport = app.buttons["playback.playPause"]
        transport.click()
        XCTAssertTrue(waitFor(transport, labelContains: "Pause"))
        let slider = app.sliders["playback.scrubber"]
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
            .click(forDuration: 0.2, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)))
        XCTAssertTrue(waitFor(transport, labelContains: "Play"))
        let released = try XCTUnwrap(frames.value as? String)
        let frame = try XCTUnwrap(Int(released.split(separator: " ").first ?? ""))
        XCTAssertTrue((300...420).contains(frame), released)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(frames.value as? String, released)
    }

    @MainActor
    func testOpenPlayAnnotateAndSaveTwoRecordings() throws {
        let videoURL = workDirectory.appending(path: "Sample Clip.mov")
        try UITestVideo.write(to: videoURL, frameCount: 60, framesPerSecond: 30)

        let app = launchApp(hasSeenGuide: true)
        openVideo(at: videoURL, in: app)

        let frameReadout = app.descendants(matching: .any)["playback.frame"].firstMatch
        XCTAssertTrue(frameReadout.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(frameReadout, labelContains: "1 of 60", timeout: 10), "Frame readout: \(String(describing: frameReadout.value))")
        attachScreenshot(app, name: "Opened video")

        // Visible controls and menu commands drive the same playback.
        app.buttons["playback.nextFrame"].click()
        XCTAssertTrue(waitFor(frameReadout, labelContains: "2 of 60"))
        app.menuBars.menuBarItems["Playback"].click()
        app.menuItems["Next Frame"].click()
        XCTAssertTrue(waitFor(frameReadout, labelContains: "3 of 60"))
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(waitFor(frameReadout, labelContains: "2 of 60"))

        // First recording: a click makes a point and a drag makes a rectangle. Finishing saves
        // next to the video without asking.
        let firstExport = workDirectory.appending(path: "Sample Clip Feedback.json")
        try recordAndSave(in: app, to: firstExport, marks: { surface in
            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            XCTAssertTrue(self.waitFor(surface, labelContains: "1 mark on this frame"), "Point: \(String(describing: surface.value))")

            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2))
                .click(forDuration: 0.2, thenDragTo: surface.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.7)))
            XCTAssertTrue(self.waitFor(surface, labelContains: "2 marks on this frame"), "Rectangle: \(String(describing: surface.value))")

            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.3)).click()
            XCTAssertTrue(self.waitFor(surface, labelContains: "3 marks on this frame"), "Second point: \(String(describing: surface.value))")
            self.attachScreenshot(app, name: "Marks lingering")
            Thread.sleep(forTimeInterval: 4.5)
            self.attachScreenshot(app, name: "Marks faded")
            XCTAssertTrue(self.waitFor(surface, labelContains: "3 marks on this frame"), "Faded marks still belong to the frame")
        })

        let first = try loadExport(firstExport)
        let marks = try XCTUnwrap(first["marks"] as? [[String: Any]])
        XCTAssertEqual(marks.compactMap { $0["kind"] as? String }, ["point", "rectangle", "point"])
        for mark in marks {
            let source = try XCTUnwrap(mark["source"] as? [String: Any])
            XCTAssertEqual(source["frame"] as? Int, 2, "Marks anchor to the frame on screen")
        }
        let rectangle = try XCTUnwrap(marks[1]["rectangle"] as? [String: Double])
        XCTAssertEqual(try XCTUnwrap(rectangle["x"]), 0.2, accuracy: 0.03)
        XCTAssertEqual(try XCTUnwrap(rectangle["width"]), 0.4, accuracy: 0.03)
        let secondPoint = try XCTUnwrap(marks[2]["point"] as? [String: Double])
        XCTAssertEqual(try XCTUnwrap(secondPoint["x"]), 0.8, accuracy: 0.03)
        let point = try XCTUnwrap(marks[0]["point"] as? [String: Double])
        XCTAssertEqual(try XCTUnwrap(point["x"]), 0.5, accuracy: 0.03)
        XCTAssertEqual(try XCTUnwrap(point["y"]), 0.5, accuracy: 0.03)
        let transcript = try XCTUnwrap(first["transcript"] as? [[String: Any]])
        XCTAssertEqual(transcript.first?["text"] as? String, "This is fixture feedback for UI tests.")
        XCTAssertEqual((first["source"] as? [String: Any])?["fileName"] as? String, "Sample Clip.mov")

        // Second recording on the same video: the name is taken, so Keep Both numbers it.
        app.buttons["playback.nextFrame"].click()
        XCTAssertTrue(waitFor(frameReadout, labelContains: "3 of 60"))
        let secondExport = workDirectory.appending(path: "Sample Clip Feedback 2.json")
        try recordAndSave(in: app, to: secondExport, choosing: "Keep Both", marks: { surface in
            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).click()
        })
        let second = try loadExport(secondExport)
        let secondMarks = try XCTUnwrap(second["marks"] as? [[String: Any]])
        XCTAssertEqual(secondMarks.count, 1)
        XCTAssertEqual(secondMarks.first?["kind"] as? String, "point")
        XCTAssertEqual((secondMarks.first?["source"] as? [String: Any])?["frame"] as? Int, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstExport.path(percentEncoded: false)))
    }

    @MainActor
    func testReplacingExistingFeedback() throws {
        let videoURL = workDirectory.appending(path: "Replace Clip.mov")
        try UITestVideo.write(to: videoURL, frameCount: 30, framesPerSecond: 30)
        let existing = workDirectory.appending(path: "Replace Clip Feedback.json")
        try Data("old".utf8).write(to: existing)
        let app = launchApp(hasSeenGuide: true)
        openVideo(at: videoURL, in: app)

        try recordAndSave(in: app, to: existing, choosing: "Replace", marks: { _ in })
        XCTAssertNoThrow(try loadExport(existing), "Replace overwrote the old file with feedback JSON")
        XCTAssertFalse(FileManager.default.fileExists(atPath: workDirectory.appending(path: "Replace Clip Feedback 2.json").path(percentEncoded: false)))
    }

    @MainActor
    func testStillImageFeedbackWithoutPlayback() throws {
        let app = launchApp(hasSeenGuide: true)
        for ext in ["png", "jpg"] {
            let url = workDirectory.appending(path: "Design-\(ext).\(ext)")
            let context = try XCTUnwrap(CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
            let image = try XCTUnwrap(context.makeImage())
            let type: UTType = ext == "png" ? .png : .jpeg
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            openVideo(at: url, in: app)
            XCTAssertFalse(app.buttons["playback.nextFrame"].exists)
            XCTAssertFalse(app.descendants(matching: .any)["playback.frame"].exists)
            app.menuBars.menuBarItems["Playback"].click()
            XCTAssertFalse(app.menuItems["Play"].isEnabled)
            XCTAssertFalse(app.menuItems["Next Frame"].isEnabled)
            app.typeKey(.escape, modifierFlags: [])
            attachScreenshot(app, name: "Opened \(ext) image without playback")

            let exportURL = workDirectory.appending(path: "Design-\(ext) Feedback.json")
            try recordAndSave(in: app, to: exportURL, marks: { surface in
                // Center and a short mid-image drag are within the aspect-fit image.
                surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
                XCTAssertTrue(self.waitFor(surface, labelContains: "1 mark on this frame"))
                surface.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
                    .click(forDuration: 0.2, thenDragTo: surface.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6)))
                XCTAssertTrue(self.waitFor(surface, labelContains: "2 marks on this frame"))
            })
            let export = try loadExport(exportURL)
            let source = try XCTUnwrap(export["source"] as? [String: Any])
            XCTAssertEqual(source["mediaType"] as? String, "image")
            XCTAssertEqual(source["frameCount"] as? Int, 1)
            let marks = try XCTUnwrap(export["marks"] as? [[String: Any]])
            XCTAssertEqual(marks.compactMap { $0["kind"] as? String }, ["point", "rectangle"])
            for mark in marks {
                let position = try XCTUnwrap(mark["source"] as? [String: Any])
                XCTAssertEqual(position["frame"] as? Int, 1)
                XCTAssertEqual(position["seconds"] as? Double, 0)
            }
            let point = try XCTUnwrap(marks[0]["point"] as? [String: Double])
            XCTAssertEqual(try XCTUnwrap(point["x"]), 0.5, accuracy: 0.03)
            XCTAssertEqual(try XCTUnwrap(point["y"]), 0.5, accuracy: 0.03)
            if ext == "png" {
                try recordAndSave(in: app, to: workDirectory.appending(path: "Design-png Feedback 2.json"),
                                  choosing: "Keep Both", marks: { _ in })
                XCTAssertNoThrow(try loadExport(exportURL))
            }
            app.typeKey("w", modifierFlags: .command)
        }
    }

    @MainActor
    private func writeBatchImages(_ names: [String]) throws {
        for (i, name) in names.enumerated() {
            let url = workDirectory.appending(path: name)
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
            ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
            let circle = CGRect(x: 120, y: 120, width: 272, height: 272)
            if i == 0 { ctx.fillEllipse(in: circle) }
            if i == 1 { ctx.fill(circle) }
            if i == 2 {
                ctx.fillEllipse(in: circle.insetBy(dx: 0, dy: 65))
                ctx.fillEllipse(in: circle.insetBy(dx: 65, dy: 0))
            }
            let type: UTType = i == 1 ? .jpeg : .png
            let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
        }
    }

    @MainActor
    private func batchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-VideoPromptUITesting"]
        app.launchEnvironment["VIDEOPROMPT_UITEST_GESTURE_GUIDE"] = "hide"
        app.launchEnvironment["VIDEOPROMPT_UITEST_BATCH_ROOT"] = workDirectory.appending(path: "Sessions").path(percentEncoded: false)
        return app
    }

    @MainActor
    private func checkImageZoom(in app: XCUIApplication) throws {
        let surface = app.descendants(matching: .any)["video.surface"].firstMatch
        XCTAssertTrue(waitFor(surface, labelContains: "100% of fit"))
        let side = min(surface.frame.width, surface.frame.height)
        let center = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.withOffset(CGVector(dx: side * 0.2, dy: 0)).hover()
        app.typeKey("=", modifierFlags: .command)
        XCTAssertTrue(waitFor(surface, labelContains: "125% of fit"), app.debugDescription)

        // The circle's left edge moves from 23.4% to 11.8% with the pointer
        // at 70%, or to 16.8% with a centered zoom. Sample between those edges.
        func sample() throws -> CGFloat {
            let image = try XCTUnwrap(NSBitmapImageRep(data: surface.screenshot().pngRepresentation))
            let x = image.pixelsWide / 2 - Int(0.36 * Double(min(image.pixelsWide, image.pixelsHigh)))
            let pixel = try XCTUnwrap(image.colorAt(x: x, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            return pixel.redComponent
        }
        XCTAssertLessThan(try sample(), 0.4)
        attachScreenshot(app, name: "Image zoomed about the pointer")
        app.typeKey("-", modifierFlags: .command)
        XCTAssertTrue(waitFor(surface, labelContains: "100% of fit"))
        app.menuBars.menuBarItems["File"].hover()
        app.typeKey("=", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitFor(surface, labelContains: "125% of fit"))
        XCTAssertGreaterThan(try sample(), 0.8)
        app.typeKey("0", modifierFlags: .command)
        XCTAssertTrue(waitFor(surface, labelContains: "100% of fit"))
    }

    @MainActor
    func testSingleImageZoom() async throws {
        try writeBatchImages(["Circle.png"])
        let app = batchApp()
        app.launch()
        if app.windows["open-panel"].firstMatch.waitForExistence(timeout: 3) {
            app.typeKey(.escape, modifierFlags: [])
        }
        let target = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "VideoPrompt.app")
        let url = workDirectory.appending(path: "Circle.png")
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: target, configuration: .init())
        try checkImageZoom(in: app)
        let output = workDirectory.appending(path: "Circle Feedback.json")
        try recordAndSave(in: app, to: output) { surface in
            let side = min(surface.frame.width, surface.frame.height)
            let center = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            center.withOffset(CGVector(dx: side * 0.3, dy: -side * 0.3)).hover()
            app.typeKey("=", modifierFlags: .command)
            XCTAssertTrue(self.waitFor(surface, labelContains: "125% of fit"))
            center.click()
            XCTAssertTrue(self.waitFor(surface, labelContains: "1 mark on this frame"))
        }
        let marks = try XCTUnwrap(loadExport(output)["marks"] as? [[String: Any]])
        let point = try XCTUnwrap(marks.first?["point"] as? [String: Double])
        XCTAssertEqual(try XCTUnwrap(point["x"]), 0.56, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(point["y"]), 0.44, accuracy: 0.01)
    }

    @MainActor
    func testBatchImageZoom() async throws {
        let app = try await openSavedBatch(["Circle.png", "Square.jpg"])
        app.staticTexts["batch.row.0"].firstMatch.click()
        try checkImageZoom(in: app)
        app.typeKey("-", modifierFlags: .command)
        let surface = app.descendants(matching: .any)["video.surface"].firstMatch
        XCTAssertTrue(waitFor(surface, labelContains: "80% of fit"))
        app.staticTexts["batch.row.1"].firstMatch.click()
        XCTAssertTrue(waitFor(surface, labelContains: "100% of fit"))
    }

    @MainActor
    func testExternalImageBatch() async throws {
        let names = ["Acorn.png", "Boat.jpg", "Cloud.png"]
        try writeBatchImages(names)
        let app = batchApp()
        app.launch()
        if app.windows["open-panel"].firstMatch.waitForExistence(timeout: 3) {
            app.typeKey(.escape, modifierFlags: [])
        }
        let target = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "VideoPrompt.app")
        let urls = names.map { workDirectory.appending(path: $0) }
        _ = try await NSWorkspace.shared.open(urls, withApplicationAt: target, configuration: .init())
        let count = app.staticTexts["batch.count"].firstMatch
        XCTAssertTrue(waitFor(count, labelContains: "0 of 3 approved", timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["toolbar.record"].exists)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(count.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["toolbar.record"].exists)

        _ = try await NSWorkspace.shared.open([urls[0]], withApplicationAt: target, configuration: .init())
        XCTAssertTrue(app.buttons["toolbar.record"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(count.exists)
    }

    @MainActor
    func testExternalImageBatchAtLaunch() async throws {
        let names = ["Acorn.png", "Boat.jpg"]
        try writeBatchImages(names)
        let app = batchApp()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = app.launchArguments
        configuration.environment = app.launchEnvironment
        configuration.createsNewApplicationInstance = true
        let target = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "VideoPrompt.app")
        let urls = names.map { workDirectory.appending(path: $0) }
        let instance = try await NSWorkspace.shared.open(urls, withApplicationAt: target, configuration: configuration)
        defer { instance.terminate() }
        let count = app.staticTexts["batch.count"].firstMatch
        XCTAssertTrue(waitFor(count, labelContains: "0 of 2 approved", timeout: 10), app.debugDescription)
        XCTAssertFalse(app.windows["open-panel"].firstMatch.exists)
    }

    @MainActor
    private func openSavedBatch(_ names: [String]) async throws -> XCUIApplication {
        try writeBatchImages(names)
        let directory = workDirectory.appending(path: "Sessions/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let review = directory.appending(path: "Approval.vpbatch")
        let images: [[String: Any]] = names.map {
            ["url": workDirectory.appending(path: $0).absoluteString, "width": 512, "height": 512]
        }
        try JSONSerialization.data(withJSONObject: images).write(to: review)
        let app = batchApp()
        app.launch()
        if app.windows["open-panel"].firstMatch.waitForExistence(timeout: 3) {
            app.typeKey(.escape, modifierFlags: [])
        }
        let target = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "VideoPrompt.app")
        _ = try await NSWorkspace.shared.open([review], withApplicationAt: target, configuration: .init())
        XCTAssertTrue(app.buttons["batch.record"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        return app
    }

    @MainActor
    func testBatchExclusion() async throws {
        let app = try await openSavedBatch(["One.png", "Two.png", "Xray.png"])
        let exclude = app.buttons["batch.exclude"].firstMatch
        let count = app.staticTexts["batch.count"].firstMatch
        let filename = app.staticTexts["batch.filename"].firstMatch
        app.staticTexts["batch.row.0"].firstMatch.click()
        app.typeKey("x", modifierFlags: [])
        XCTAssertTrue(waitFor(filename, labelContains: "Two.png"))
        XCTAssertTrue(waitFor(count, labelContains: "1 excluded"))
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(waitFor(exclude, labelContains: "Undo Exclusion"))
        attachScreenshot(app, name: "Batch excluded")
        exclude.click()
        XCTAssertTrue(waitFor(count, labelContains: "0 excluded"))
        XCTAssertTrue(waitFor(filename, labelContains: "One.png"))
    }

    @MainActor
    func testApprovalShortcutWithSidebarFocus() async throws {
        let names = ["Acorn.png", "Arrow.jpg", "Boat.png", "Cloud.png", "Door.png"]
        let app = try await openSavedBatch(names)
        let filename = app.staticTexts["batch.filename"].firstMatch
        let count = app.staticTexts["batch.count"].firstMatch
        let approve = app.buttons["batch.approve"].firstMatch
        app.staticTexts["batch.row.2"].firstMatch.click()
        XCTAssertTrue(waitFor(filename, labelContains: names[2]))

        // The list has focus. A must approve Boat and advance once, even with A matches above it.
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(waitFor(filename, labelContains: names[3]), "Expected Cloud after approving Boat, got \(String(describing: filename.value))")
        XCTAssertTrue(waitFor(count, labelContains: "1 of 5 approved"))
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(waitFor(filename, labelContains: names[2]))
        XCTAssertTrue(waitFor(approve, labelContains: "Revoke Approval"))
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(waitFor(count, labelContains: "0 of 5 approved"))
        XCTAssertTrue(waitFor(filename, labelContains: names[2]))

        // Other filename initials must not start type selection either.
        app.staticTexts["batch.row.3"].firstMatch.click()
        app.typeKey("b", modifierFlags: [])
        XCTAssertTrue(waitFor(filename, labelContains: names[3]))
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(waitFor(filename, labelContains: names[4]))
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(waitFor(approve, labelContains: "Revoke Approval"))
        XCTAssertTrue(waitFor(filename, labelContains: names[4]))

        // Repeated approvals must keep advancing while recording with focus back in the list.
        let record = app.buttons["batch.record"].firstMatch
        record.click()
        XCTAssertTrue(waitFor(record, labelContains: "Pause Recording"))
        app.staticTexts["batch.row.1"].firstMatch.click()
        for _ in 0..<3 { app.typeKey("a", modifierFlags: []) }
        XCTAssertTrue(waitFor(count, labelContains: "4 of 5 approved"))
        XCTAssertTrue(waitFor(filename, labelContains: names[4]))
        XCTAssertTrue(waitFor(record, labelContains: "Pause Recording"))
        record.click()
        app.typeKey("w", modifierFlags: .command)
    }

    @MainActor
    func testImageBatchReview() throws {
        let names = ["Acorn.png", "Boat-" + String(repeating: "revision-", count: 15) + "regular.jpg", "Cloud.png"]
        try writeBatchImages(names)
        let app = batchApp()
        app.launch()
        let panel = app.windows["open-panel"].firstMatch
        if panel.waitForExistence(timeout: 3) { app.typeKey(.escape, modifierFlags: []) }
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Open Image Batch…"].click()
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        goToPath(workDirectory.appending(path: names[0]).path(percentEncoded: false), in: app)
        XCTAssertTrue(panel.sheets.firstMatch.waitForNonExistence(timeout: 5))
        app.typeKey("a", modifierFlags: .command)
        app.typeKey(.return, modifierFlags: [])
        let record = app.buttons["batch.record"].firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 8), app.debugDescription)
        let approve = app.buttons["batch.approve"].firstMatch
        let count = app.descendants(matching: .any)["batch.count"].firstMatch
        let surface = app.descendants(matching: .any)["video.surface"].firstMatch
        XCTAssertTrue(waitFor(count, labelContains: "0 of 3 approved"), app.debugDescription)
        XCTAssertFalse(app.buttons["toolbar.record"].exists)
        XCTAssertFalse(app.buttons["playback.nextFrame"].exists)
        XCTAssertTrue(surface.waitForExistence(timeout: 3))
        attachScreenshot(app, name: "Batch initial")
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(waitFor(count, labelContains: "1 of 3 approved"), app.debugDescription)
        XCTAssertTrue(waitFor(approve, labelContains: "Approve Image"))
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(waitFor(approve, labelContains: "Revoke Approval"), app.debugDescription)
        attachScreenshot(app, name: "Batch approved")
        approve.click()
        XCTAssertTrue(waitFor(count, labelContains: "0 of 3 approved"))
        approve.click()
        XCTAssertTrue(waitFor(count, labelContains: "1 of 3 approved"))
        record.click()
        XCTAssertTrue(waitFor(record, labelContains: "Pause Recording"), app.debugDescription)
        let finish = app.buttons["batch.finish"].firstMatch
        XCTAssertTrue(approve.isHittable && record.isHittable && finish.isHittable)
        let titleWidth = ("Finish Review" as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        ]).width
        XCTAssertGreaterThanOrEqual(finish.frame.width - titleWidth, 28, "Keep space around the toolbar title")
        // The center of pause.circle.fill is the solid area between the two bars.
        let pauseIcon = try XCTUnwrap(NSBitmapImageRep(data: record.screenshot().pngRepresentation))
        let center = try XCTUnwrap(pauseIcon.colorAt(x: pauseIcon.pixelsWide / 2, y: pauseIcon.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(min(center.redComponent, center.greenComponent, center.blueComponent), 0.9)
        XCTAssertTrue(waitFor(app.staticTexts["batch.filename"].firstMatch, labelContains: names[1]))
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(waitFor(surface, labelContains: "1 mark"))
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(waitFor(surface, labelContains: "0 marks"))
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4))
            .click(forDuration: 0.2, thenDragTo: surface.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.6)))
        XCTAssertTrue(waitFor(surface, labelContains: "1 mark"))
        attachScreenshot(app, name: "Batch recording")
        app.typeKey("r", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitFor(record, labelContains: "Resume Recording"))
        let output = workDirectory.appending(path: "Image Batch Feedback/Review.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path(percentEncoded: false)))
        app.staticTexts["batch.row.1"].firstMatch.click()
        record.click()
        XCTAssertTrue(waitFor(record, labelContains: "Pause Recording"))
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).click()
        XCTAssertTrue(waitFor(surface, labelContains: "2 marks"))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(record.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        if panel.waitForExistence(timeout: 3) { app.typeKey(.escape, modifierFlags: []) }
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Open Recent"].hover()
        let recent = app.menuItems["Open Recent"].menuItems.matching(NSPredicate(format: "title CONTAINS 'Acorn' AND title CONTAINS '3 Images'")).firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 4), app.debugDescription)
        recent.click()
        XCTAssertTrue(waitFor(record, labelContains: "Resume Recording"))
        XCTAssertTrue(waitFor(surface, labelContains: "2 marks"))
        XCTAssertTrue(waitFor(count, labelContains: "1 of 3 approved"))
        attachScreenshot(app, name: "Batch restored")
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(waitFor(surface, labelContains: "1 mark"))
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(waitFor(approve, labelContains: "Revoke Approval"))
        app.typeKey("r", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitFor(record, labelContains: "Pause Recording"))
        finish.click()
        XCTAssertTrue(app.descendants(matching: .any)["batch.exported"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        attachScreenshot(app, name: "Batch exported")
        let review = try loadExport(output)
        let items = try XCTUnwrap(review["images"] as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["approved"] as? Bool }, [true, false, true])
        XCTAssertEqual((review["recordings"] as? [Any])?.count, 3)
        for (i, item) in items.enumerated() {
            let path = try XCTUnwrap(item["feedbackFile"] as? String)
            let individual = try loadExport(output.deletingLastPathComponent().appending(path: path))
            let source = try XCTUnwrap(individual["source"] as? [String: Any])
            XCTAssertEqual(source["fileName"] as? String, names[i])
            let marks = try XCTUnwrap(individual["marks"] as? [[String: Any]])
            XCTAssertEqual(marks.compactMap { $0["kind"] as? String }, [[], ["point", "point"], ["rectangle"]][i])
            XCTAssertEqual(individual["approved"] as? Bool, i != 1)
            let transcript = try XCTUnwrap(individual["transcript"] as? [[String: Any]])
            XCTAssertEqual(transcript.isEmpty, i == 0)
        }
        app.typeKey("w", modifierFlags: .command)
    }

    // MARK: Helpers

    // MARK: Typed notes

    @MainActor
    func testTypedNotesOnASingleImageSurviveClosingAndSaveWithoutRecording() async throws {
        try writeBatchImages(["Circle.png"])
        let url = workDirectory.appending(path: "Circle.png")
        let app = batchApp()
        app.launch()
        if app.windows["open-panel"].firstMatch.waitForExistence(timeout: 3) {
            app.typeKey(.escape, modifierFlags: [])
        }
        let target = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "VideoPrompt.app")
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: target, configuration: .init())
        let surface = app.descendants(matching: .any)["video.surface"].firstMatch
        let finish = app.buttons["toolbar.finish"].firstMatch
        let imageNote = app.textViews["notes.image"].firstMatch
        let markNote = app.textViews["notes.mark.1"].firstMatch
        XCTAssertTrue(imageNote.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(finish.isEnabled)

        // A click that isn't followed by a note leaves nothing behind.
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).click()
        XCTAssertTrue(markNote.waitForExistence(timeout: 3), app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(markNote.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitFor(surface, labelContains: "0 marks"))

        // Clicking puts the cursor in the new note, and Return adds a line.
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(markNote.waitForExistence(timeout: 3))
        app.typeText("Make this\nrounder")
        XCTAssertTrue(waitFor(markNote, labelContains: "Make this\nrounder"))
        imageNote.click()
        app.typeText("Too heavy")
        XCTAssertTrue(waitFor(imageNote, labelContains: "Too heavy"))
        XCTAssertTrue(finish.isEnabled)
        attachScreenshot(app, name: "Typed notes on one image")

        // The smallest window still fits the notes and the toolbar.
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
            .click(forDuration: 0.3, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1)))
        XCTAssertLessThan(window.frame.width, 900)
        XCTAssertLessThanOrEqual(app.buttons["notes.delete.1"].firstMatch.frame.maxX, window.frame.maxX)
        XCTAssertTrue(finish.isHittable)

        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(surface.waitForNonExistence(timeout: 5), "Closing shouldn't ask to save the image")
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: target, configuration: .init())
        XCTAssertTrue(waitFor(imageNote, labelContains: "Too heavy"), app.debugDescription)
        XCTAssertTrue(waitFor(markNote, labelContains: "Make this\nrounder"))

        // Delete and undo.
        app.buttons["notes.delete.1"].firstMatch.click()
        XCTAssertTrue(markNote.waitForNonExistence(timeout: 3))
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(waitFor(markNote, labelContains: "Make this\nrounder"))

        app.typeKey("e", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.descendants(matching: .any)["capture.banner"].firstMatch.waitForExistence(timeout: 5))
        let export = try loadExport(workDirectory.appending(path: "Circle Feedback.json"))
        XCTAssertEqual((export["writtenNote"] as? [String: Any])?["text"] as? String, "Too heavy")
        let marks = try XCTUnwrap(export["marks"] as? [[String: Any]])
        XCTAssertEqual(marks.count, 1)
        XCTAssertEqual((marks[0]["note"] as? [String: Any])?["text"] as? String, "Make this\nrounder")
        XCTAssertNil(marks[0]["audioTimeSeconds"])
        XCTAssertTrue(waitFor(surface, labelContains: "0 marks"))
        attachScreenshot(app, name: "Typed notes saved")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(surface.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testTypingInABatchNoteNeverTriggersShortcuts() async throws {
        let app = try await openSavedBatch(["One.png", "Two.jpg", "Three.png"])
        let surface = app.descendants(matching: .any)["video.surface"].firstMatch
        let filename = app.staticTexts["batch.filename"].firstMatch
        let count = app.staticTexts["batch.count"].firstMatch
        let markNote = app.textViews["notes.mark.1"].firstMatch
        let imageNote = app.textViews["notes.image"].firstMatch
        XCTAssertTrue(waitFor(filename, labelContains: "One.png"))
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4))
            .click(forDuration: 0.2, thenDragTo: surface.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.6)))
        XCTAssertTrue(markNote.waitForExistence(timeout: 3), app.debugDescription)
        app.typeKey("a", modifierFlags: [])
        app.typeKey("x", modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.upArrow, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(waitFor(markNote, labelContains: "axa"), app.debugDescription)
        XCTAssertTrue(waitFor(filename, labelContains: "One.png"))
        XCTAssertTrue(waitFor(count, labelContains: "0 of 3 approved · 0 excluded"))
        attachScreenshot(app, name: "Typed note in a batch")

        // Escape gives the keyboard back to the review.
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(waitFor(filename, labelContains: "Two.jpg"))
        XCTAssertFalse(markNote.exists)
        XCTAssertTrue(waitFor(surface, labelContains: "0 marks"))
        imageNote.click()
        app.typeText("ax")
        app.staticTexts["batch.row.0"].firstMatch.click()
        XCTAssertTrue(waitFor(markNote, labelContains: "axa"))
        XCTAssertFalse(waitFor(imageNote, labelContains: "ax", timeout: 1))
        XCTAssertEqual(app.images.matching(NSPredicate(format: "label == 'Has notes'")).count, 2)
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(waitFor(count, labelContains: "1 of 3 approved"))
        XCTAssertTrue(waitFor(imageNote, labelContains: "ax"))

        // Hiding and showing the notes.
        app.typeKey("i", modifierFlags: [.control, .command])
        XCTAssertTrue(imageNote.waitForNonExistence(timeout: 3))
        attachScreenshot(app, name: "Batch without notes")
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(markNote.waitForExistence(timeout: 3), "A new mark opens the notes")
        app.typeText("Here")
        XCTAssertTrue(waitFor(markNote, labelContains: "Here"))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(count.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func openVideo(at url: URL, in app: XCUIApplication) {
        // DocumentGroup shows the Open panel at launch; open it from the File menu otherwise.
        let panel = app.windows["open-panel"].firstMatch
        if !panel.waitForExistence(timeout: 5) {
            app.menuBars.menuBarItems["File"].click()
            app.menuItems["Open…"].click()
            XCTAssertTrue(panel.waitForExistence(timeout: 5), "File › Open… shows the Open panel")
        }
        goToPath(url.path(percentEncoded: false), in: app)
        let openButton = panel.buttons["Open"].firstMatch
        if openButton.waitForExistence(timeout: 2), openButton.isEnabled {
            openButton.click()
        } else {
            app.typeKey(.return, modifierFlags: [])
        }
        XCTAssertTrue(app.buttons["toolbar.record"].firstMatch.waitForExistence(timeout: 15), "The video window should open")
    }

    @MainActor
    private func goToPath(_ path: String, in app: XCUIApplication) {
        app.typeKey("g", modifierFlags: [.command, .shift])
        let field = app.textFields.matching(NSPredicate(format: "value BEGINSWITH '/' OR placeholderValue != nil")).firstMatch
        _ = field.waitForExistence(timeout: 3)
        app.typeKey("a", modifierFlags: .command)
        app.typeText(path)
        app.typeKey(.return, modifierFlags: [])
    }

    /// Records, pauses, resumes, finishes, and waits for the file to appear next to the video. `choosing` answers
    /// the alert shown when a feedback file with the same name exists.
    @MainActor
    private func recordAndSave(in app: XCUIApplication, to destination: URL, choosing answer: String? = nil, marks: (XCUIElement) -> Void) throws {
        let record = app.buttons["toolbar.record"].firstMatch
        XCTAssertTrue(record.isEnabled)
        XCTAssertFalse(app.descendants(matching: .any)["toolbar.tool"].firstMatch.exists, "The toolbar has no tool picker")
        record.click()
        let status = app.descendants(matching: .any)["capture.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5), "The toolbar shows that the microphone is recording")

        let surface = app.descendants(matching: .any)["video.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 5))
        marks(surface)
        attachScreenshot(app, name: "Recording with marks")

        // Pause saves nothing. Resume and finish work like an image batch.
        record.click()
        XCTAssertTrue(waitFor(record, labelContains: "Resume Recording"))
        XCTAssertTrue(waitFor(status, labelContains: "Paused"))
        attachScreenshot(app, name: "Paused")
        app.typeKey("r", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitFor(record, labelContains: "Pause Recording"))
        XCTAssertTrue(app.buttons["toolbar.finish"].firstMatch.isHittable)
        app.menuBars.menuBarItems["Feedback"].click()
        XCTAssertTrue(app.menuItems["Pause Recording"].waitForExistence(timeout: 2))
        app.menuItems["Finish Review"].click()

        if answer == nil {
            XCTAssertFalse(app.sheets.firstMatch.waitForExistence(timeout: 2), "Finishing doesn't show a Save panel")
        }
        if let answer {
            XCTAssertFalse(app.sheets.textFields.firstMatch.exists, "The alert isn't a Save panel")
            let button = app.buttons[answer].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 15), "A file with the same name asks Replace or Keep Both")
            XCTAssertTrue(app.buttons["Replace"].firstMatch.exists && app.buttons["Keep Both"].firstMatch.exists)
            attachScreenshot(app, name: "Replace or Keep Both")
            button.click()
        }

        let deadline = Date.now.addingTimeInterval(15)
        while (try? loadExport(destination)) == nil, Date.now < deadline {
            RunLoop.current.run(until: .now.addingTimeInterval(0.2))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)), "Saved \(destination.lastPathComponent)")
        let banner = app.descendants(matching: .any)["capture.banner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 5), "A banner confirms the save")
        attachScreenshot(app, name: "Saved banner")
        XCTAssertTrue(record.waitForExistence(timeout: 2) && record.isEnabled, "A fresh recording can start after saving")
    }

    private func loadExport(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @MainActor
    private func waitFor(_ element: XCUIElement, labelContains text: String, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// Writes a small constant-frame-rate H.264 clip whose frames differ in color.
enum UITestVideo {
    static func write(to url: URL, frameCount: Int, framesPerSecond: Int32, size: CGSize = CGSize(width: 320, height: 180)) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.005)
            }
            guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            let shade = UInt8(40 + (frame * 200 / max(frameCount, 1)))
            for row in 0..<Int(size.height) {
                for column in 0..<Int(size.width) {
                    let pixel = base + row * bytesPerRow + column * 4
                    pixel[0] = shade
                    pixel[1] = UInt8(column * 255 / Int(size.width))
                    pixel[2] = UInt8(row * 255 / Int(size.height))
                    pixel[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: framesPerSecond))
        }
        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
