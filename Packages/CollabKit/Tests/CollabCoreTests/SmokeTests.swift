import Testing
@testable import CollabCore

@Test func terminalStates() {
    #expect(RequestStatus.sent.isTerminal)
    #expect(!RequestStatus.held.isTerminal)
}
