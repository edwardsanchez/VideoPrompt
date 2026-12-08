//
//  VideoPromptTests.swift
//  VideoPromptTests
//
//  Created by Edward Sanchez on 12/7/26.
//

import Foundation
import SwiftData
import Testing
@testable import VideoPrompt

struct VideoPromptTests {

    @MainActor
    @Test func itemPersistsAcrossModelContainers() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let schema = Schema([Item.self])
        let configuration = ModelConfiguration(schema: schema, url: directory.appending(path: "VideoPrompt.store"))
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)

        do {
            let container = try ModelContainer(for: schema, configurations: [configuration])
            container.mainContext.insert(Item(timestamp: timestamp))
            try container.mainContext.save()
        }

        let reopenedContainer = try ModelContainer(for: schema, configurations: [configuration])
        let items = try reopenedContainer.mainContext.fetch(FetchDescriptor<Item>())
        #expect(items.map(\.timestamp) == [timestamp])
    }

}
