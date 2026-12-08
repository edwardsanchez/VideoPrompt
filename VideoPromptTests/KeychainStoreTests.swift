import Foundation
import Testing
@testable import VideoPrompt

/// A Keychain item under a throwaway service, deleted when the test ends.
struct ThrowawayKeychain: ~Copyable {
    let store = KeychainStore(service: "app.amorfati.VideoPrompt.tests.\(UUID().uuidString)")

    deinit {
        try? store.delete()
    }
}

@Suite(.serialized)
struct KeychainStoreTests {
    @Test func roundTripsAddUpdateAndDelete() throws {
        let keychain = ThrowawayKeychain()
        let store = keychain.store

        #expect(try store.read() == nil)
        try store.save("sk-first")
        #expect(try store.read() == "sk-first")
        try store.save("sk-second")
        #expect(try store.read() == "sk-second")
        try store.delete()
        #expect(try store.read() == nil)
    }

    @Test func deletingAMissingItemSucceeds() throws {
        let keychain = ThrowawayKeychain()
        try keychain.store.delete()
    }

    @Test func accountsAreIndependent() throws {
        let keychain = ThrowawayKeychain()
        let other = KeychainStore(service: keychain.store.service, account: "other-account")
        defer { try? other.delete() }

        try keychain.store.save("sk-one")
        #expect(try other.read() == nil)
    }
}
