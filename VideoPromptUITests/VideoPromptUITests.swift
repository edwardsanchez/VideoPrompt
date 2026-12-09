import AVFoundation
import CoreVideo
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

        // First recording: a click makes a point and a drag makes a rectangle, then save.
        let firstExport = workDirectory.appending(path: "First Feedback.json")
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

        // Second recording on the same video, saved separately.
        app.buttons["playback.nextFrame"].click()
        XCTAssertTrue(waitFor(frameReadout, labelContains: "3 of 60"))
        let secondExport = workDirectory.appending(path: "Second Feedback.json")
        try recordAndSave(in: app, to: secondExport, marks: { surface in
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
    func testCancellingSaveKeepsFeedbackAvailable() throws {
        let videoURL = workDirectory.appending(path: "Cancel Clip.mov")
        try UITestVideo.write(to: videoURL, frameCount: 30, framesPerSecond: 30)
        let app = launchApp(hasSeenGuide: true)
        openVideo(at: videoURL, in: app)

        let record = app.buttons["toolbar.record"].firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 10))
        record.click()
        XCTAssertTrue(app.descendants(matching: .any)["capture.status"].firstMatch.waitForExistence(timeout: 5))
        record.click()

        let saveDialog = app.sheets.firstMatch
        XCTAssertTrue(saveDialog.waitForExistence(timeout: 10), "Stopping should offer the Save dialog")
        XCTAssertEqual(saveDialog.buttons["OKButton"].firstMatch.title, "Save")
        attachScreenshot(app, name: "Save dialog")
        saveDialog.buttons["Cancel"].click()

        let saveAgain = app.buttons["capture.save"].firstMatch
        XCTAssertTrue(saveAgain.waitForExistence(timeout: 5), "The unsaved capture stays available")
        XCTAssertFalse(record.isEnabled, "A new recording waits until this one is saved or discarded")
        attachScreenshot(app, name: "Unsaved capture banner")

        app.menuBars.menuBarItems["Feedback"].click()
        app.menuItems["Discard Feedback…"].click()
        let confirm = app.buttons["Discard Feedback"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        XCTAssertTrue(saveAgain.waitForNonExistence(timeout: 5))
        XCTAssertTrue(record.isEnabled)
    }

    // MARK: Helpers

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

    @MainActor
    private func recordAndSave(in app: XCUIApplication, to destination: URL, marks: (XCUIElement) -> Void) throws {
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

        app.menuBars.menuBarItems["Feedback"].click()
        XCTAssertTrue(app.menuItems["Stop Recording"].waitForExistence(timeout: 2))
        app.menuItems["Stop Recording"].click()

        let saveDialog = app.sheets.firstMatch
        XCTAssertTrue(saveDialog.waitForExistence(timeout: 15), "Stopping should offer the Save dialog")
        goToPath(destination.deletingLastPathComponent().path(percentEncoded: false), in: app)
        let nameField = saveDialog.textFields.firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.click()
        nameField.typeKey("a", modifierFlags: .command)
        nameField.typeText(destination.lastPathComponent)
        saveDialog.buttons["OKButton"].firstMatch.click()

        XCTAssertTrue(saveDialog.waitForNonExistence(timeout: 10))
        let deadline = Date.now.addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)), Date.now < deadline {
            RunLoop.current.run(until: .now.addingTimeInterval(0.2))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)), "Saved \(destination.lastPathComponent)")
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
