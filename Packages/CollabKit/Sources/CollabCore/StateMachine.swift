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
    /// The answering peer owns outgoing status transitions. Polls may skip intermediate states.
    static func apply(outgoing status: RequestStatus, to request: Request) throws -> RequestStatus {
        guard request.direction == .outgoing else { throw CollabError.notFound }
        return request.status.isTerminal ? request.status : status
    }

    /// Pure transition function. Throws `CollabError.invalidTransition(from:event:)` for anything not in §11.
    public static func apply(_ event: RequestEvent, to status: RequestStatus) throws -> RequestStatus {
        switch (status, event) {
        case (.received, .grantMatched), (.awaitingApproval, .decided(.allowOnce)),
             (.awaitingApproval, .decided(.allowSession)), (.awaitingApproval, .decided(.allowTemporary)),
             (.awaitingApproval, .decided(.allowToday)), (.awaitingApproval, .decided(.allowAlways)):
            return .processing
        case (.received, .needsApproval):
            return .awaitingApproval
        case (.awaitingApproval, .decided(.deny)), (.draftReady, .reject), (.held, .reject):
            return .rejected
        case (.processing, .draftForReview):
            return .draftReady
        case (.processing, .hold):
            return .held
        case (.processing, .autoSent), (.draftReady, .approveSend), (.held, .approveSend):
            return .sent
        case (.processing, .executorFailed):
            return .failed
        case (.awaitingApproval, .timeout), (.draftReady, .timeout), (.held, .timeout):
            return .expired
        case (_, .cancel) where !status.isTerminal:
            return .cancelled
        case (_, .revoke) where !status.isTerminal:
            return .revoked
        default:
            throw CollabError.invalidTransition(from: status, event: event.name)
        }
    }
}
