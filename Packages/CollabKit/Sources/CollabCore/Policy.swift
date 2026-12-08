import Foundation

public enum PolicyResult: Equatable, Sendable { case autoProcess(grantID: String), ask }

public enum Policy {
    /// A grant matches when it is not revoked, now < expiresAt, now - lastUsedAt < idleTimeout,
    /// and contact + project match. `session` also needs the same session; `temporary`/`today`/`always` cover any session;
    /// `once` matches only its own requestID. When a request has no project specified (`""`), a contact's
    /// `today`/`always` grant (or empty-project grant) also matches.
    public static func evaluate(_ request: Request, grants: [Grant], now: Date) -> PolicyResult {
        guard let grant = grants.first(where: {
            isActive($0, at: now) && $0.contactID == request.contactID &&
                projectMatches(requestProject: request.project, grant: $0) && {
                    switch $0.kind {
                    case .session: $0.sessionID == request.sessionID
                    case .temporary, .today, .always: true
                    case .once: $0.requestID == request.id
                    }
                }($0)
        }) else { return .ask }
        return .autoProcess(grantID: grant.id)
    }

    private static func projectMatches(requestProject: String, grant: Grant) -> Bool {
        if grant.project == requestProject { return true }
        if requestProject.isEmpty && (grant.kind == .today || grant.kind == .always) { return true }
        return false
    }

    static func isActive(_ grant: Grant, at now: Date) -> Bool {
        grant.revokedAt == nil && now < grant.expiresAt &&
            now.timeIntervalSince(grant.lastUsedAt) < grant.idleTimeout
    }

    /// True when the draft has no flags and whose sources all sit inside the project
    /// (relative paths, no `..` escape, not matched by default or project excludes).
    public static func canAutoSend(_ draft: Draft, grant: Grant, project: Project) -> Bool {
        draft.flags.isEmpty && draft.sources.allSatisfy {
            guard let components = normalizedComponents($0.path) else { return false }
            return !matchesExcludes(components, project: project)
        }
    }

    /// docs/design.md §9 default excludes.
    public static let defaultExcludes = [".git/", ".env*", "*.pem", "*.key", "*.p12", "id_*", "*secret*", "*credential*"]

    /// Glob match of a project-relative path against default + project excludes.
    public static func isExcluded(_ relativePath: String, project: Project) -> Bool {
        guard let components = normalizedComponents(relativePath) else { return false }
        return matchesExcludes(components, project: project)
    }

    private static func normalizedComponents(_ path: String) -> [Substring]? {
        guard !path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        var components: [Substring] = []
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                guard !components.isEmpty else { return nil }
                components.removeLast()
            default: components.append(component)
            }
        }
        return components.isEmpty ? nil : components
    }

    private static func matchesExcludes(_ components: [Substring], project: Project) -> Bool {
        (defaultExcludes + project.excludes).contains { pattern in
            if pattern.hasSuffix("/") {
                let directory = String(pattern.dropLast())
                return components.contains { fnmatch(directory, String($0), 0) == 0 }
            }
            return components.last.map { fnmatch(pattern, String($0), 0) == 0 } ?? false
        }
    }
}
