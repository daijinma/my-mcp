import Testing
@testable import CollabNode

@Test func memorySecretStoreRoundTrip() throws {
    let s = MemorySecretStore()
    try s.set("k", Data("v".utf8))
    #expect(try s.get("k") == Data("v".utf8))
}

import Foundation
