import Foundation

public enum PolicyResult: Equatable, Sendable { case autoProcess(grantID: String), ask }

public enum Policy {
    /// A grant matches when it is not revoked, now < expiresAt, now - lastUsedAt < idleTimeout,
    /// and contact + session + project all match. `once` grants match only their own requestID.
    public static func evaluate(_ request: Request, grants: [Grant], now: Date) -> PolicyResult {
        fatalError("TODO(phase1)")
    }

    /// True only for a session grant whose draft has no flags and whose sources all sit inside the project
    /// (relative paths, no `..` escape, not matched by default or project excludes).
    public static func canAutoSend(_ draft: Draft, grant: Grant, project: Project) -> Bool {
        fatalError("TODO(phase1)")
    }

    /// docs/design.md §9 default excludes.
    public static let defaultExcludes = [".git/", ".env*", "*.pem", "*.key", "*.p12", "id_*", "*secret*", "*credential*"]

    /// Glob match of a project-relative path against default + project excludes.
    public static func isExcluded(_ relativePath: String, project: Project) -> Bool {
        fatalError("TODO(phase1)")
    }
}
