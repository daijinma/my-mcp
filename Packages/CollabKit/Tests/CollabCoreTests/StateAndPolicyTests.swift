import Foundation
import Testing
@testable import CollabCore

private let now = Date(timeIntervalSince1970: 1_750_000_000)
private let project = Project(id: "p", name: "main", description: "", path: "/repo",
                              excludes: ["private*/", "*.bak"])

@Test func incomingTransitions() throws {
    let transitions: [(RequestStatus, RequestEvent, RequestStatus)] = [
        (.received, .grantMatched, .processing), (.received, .needsApproval, .awaitingApproval),
        (.awaitingApproval, .decided(.deny), .rejected), (.awaitingApproval, .decided(.allowOnce), .processing),
        (.awaitingApproval, .decided(.allowSession), .processing), (.awaitingApproval, .timeout, .expired),
        (.processing, .draftForReview, .draftReady), (.processing, .autoSent, .sent),
        (.processing, .hold, .held), (.processing, .executorFailed, .failed),
        (.draftReady, .approveSend, .sent), (.draftReady, .reject, .rejected), (.draftReady, .timeout, .expired),
        (.held, .approveSend, .sent), (.held, .reject, .rejected), (.held, .timeout, .expired),
    ]
    for (from, event, to) in transitions {
        #expect(try StateMachine.apply(event, to: from) == to)
    }
    for status in RequestStatus.allCases where !status.isTerminal {
        #expect(try StateMachine.apply(.cancel, to: status) == .cancelled)
        #expect(try StateMachine.apply(.revoke, to: status) == .revoked)
    }
}

@Test func invalidTransitions() {
    let invalid: [(RequestStatus, RequestEvent)] = [
        (.received, .approveSend), (.processing, .timeout), (.awaitingApproval, .autoSent),
        (.sent, .revoke), (.failed, .cancel), (.held, .hold),
    ]
    for (status, event) in invalid {
        #expect(throws: CollabError.invalidTransition(from: status, event: event.name)) {
            try StateMachine.apply(event, to: status)
        }
    }
}

@Test func grantMatching() {
    let request = Request(id: "r", direction: .incoming, contactID: "c", sessionID: "s", project: "main",
                          question: "How?", status: .received, createdAt: now, expiresAt: now)
    let session = Grant(id: "g", contactID: "c", sessionID: "s", project: "main", kind: .session,
                        createdAt: now, expiresAt: now + 120, idleTimeout: 60, lastUsedAt: now)
    #expect(Policy.evaluate(request, grants: [session], now: now) == .autoProcess(grantID: "g"))
    func expectAsk(_ change: (inout Grant) -> Void) {
        var grant = session
        change(&grant)
        #expect(Policy.evaluate(request, grants: [grant], now: now) == .ask)
    }
    expectAsk { $0.project = "other" }
    expectAsk { $0.sessionID = "other" }
    expectAsk { $0.contactID = "other" }
    expectAsk { $0.lastUsedAt = now - 60 }
    expectAsk { $0.expiresAt = now }
    expectAsk { $0.revokedAt = now }
    expectAsk { $0.kind = .once; $0.requestID = "another" }
    var once = session
    once.kind = .once
    once.requestID = request.id
    #expect(Policy.evaluate(request, grants: [once], now: now) == .autoProcess(grantID: "g"))
}

@Test(arguments: [
    ("Sources/Core.swift", true), ("Sources/../Core.swift", true), ("Sources/.env.dev", false),
    ("Sources/.git/config", false), ("Sources/private-data/nested/settings.txt", false),
    ("Sources/Core.bak", false), ("Sources/../../escape.swift", false), ("/repo/Core.swift", false),
    ("Core.swift/../.env.local", false), ("Sources/.git", false), ("", false),
])
func sourcePolicy(_ item: (String, Bool)) {
    let (path, allowed) = item
    let grant = Grant(id: "g", contactID: "c", sessionID: "s", project: project.name, kind: .session,
                      createdAt: now, expiresAt: now + 1, idleTimeout: 1, lastUsedAt: now)
    let draft = Draft(id: "d", requestID: "r", version: 1, body: "answer",
                      sources: [.init(path: path, startLine: 1, endLine: 2)], sha256: "", author: .executor)
    #expect(Policy.canAutoSend(draft, grant: grant, project: project) == allowed)
}

@Test func canonicalDraftHash() {
    #expect(Draft.hash(body: "answer", sources: []) ==
            "c872245ac5a03ccab0e0f9f4eff7268df34d608137fed318b9e11812afda9b35")
}

@Test func highEntropyIgnoresLongIdentifiers() {
    #expect(SecretScan.scan("see hr_tiger_ai_workbench-local-backup-20261102-091847 for details").isEmpty)
    #expect(SecretScan.scan("key: Zk3pQ9vX2mL7wR4tY8nB1cF6hJ0dS5aG3eK9uI2oP7").contains(.secret(pattern: "high-entropy")))
}
