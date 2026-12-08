//
//  VideoPromptUITests.swift
//  VideoPromptUITests
//
//  Created by Edward Sanchez on 12/7/26.
//

import XCTest

final class VideoPromptUITests: XCTestCase {
    @MainActor
    func testLaunchShowsMainWindow() {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))
    }
}
