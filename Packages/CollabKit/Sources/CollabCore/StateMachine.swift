import Foundation

/// Events that move an incoming request through docs/design.md §11.
public enum RequestEvent: Equatable, Sendable {
    case grantMatched            // received → processing
    case needsApproval           // received → awaitingApproval
    case decided(Decision)       // awaitingApproval → processing | rejected
    case draftForReview          // processing → draftReady   (once grant, or manual)
    case autoSent                // processing → sent         (session grant, clean draft)
    case hold                    // processing → held         (session grant, flagged draft)
    case approveSend             // draftReady | held → sent
    case reject                  // draftReady | held → rejected
    case executorFailed          // processing → failed
    case timeout                 // awaitingApproval | draftReady | held → expired
    case cancel                  // any non-terminal → cancelled
    case revoke                  // any non-terminal → revoked

    public var name: String { String(describing: self) }
}

public enum StateMachine {
    /// Pure transition function. Throws `CollabError.invalidTransition(from:event:)` for anything not in §11.
    public static func apply(_ event: RequestEvent, to status: RequestStatus) throws -> RequestStatus {
        fatalError("TODO(phase1)")
    }
}
