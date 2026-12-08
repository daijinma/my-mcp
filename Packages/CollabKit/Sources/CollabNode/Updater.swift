import Foundation

/// One GitHub release, from `GET /repos/{owner}/{repo}/releases/latest`.
public struct ReleaseInfo: Equatable, Sendable {
    public var version: String      // tag_name without a leading "v"
    public var notes: String        // body
    public var pageURL: URL         // html_url
    public var zipURL: URL?         // browser_download_url of the first asset whose name ends in ".zip"
    public init(version: String, notes: String, pageURL: URL, zipURL: URL?) {
        self.version = version; self.notes = notes; self.pageURL = pageURL; self.zipURL = zipURL
    }
}

public enum UpdateError: Error, Equatable {
    case http(Int)                  // non-2xx from GitHub
    case badResponse                // JSON missing tag_name / html_url
    case noZipAsset
    case badArchive                 // zip has no single .app at its top level
    case bundleMismatch(String)     // new app's bundle ID or signing team differs from the running app
    case notWritable(String)        // cannot replace the app at this path
}

/// Self-update from GitHub Releases: check, download the zip, verify, swap the bundle after quit, relaunch.
public enum Updater {
    public static let repository = "daijinma/my-mcp"

    /// Numeric dotted compare, "v" prefix ignored: isNewer("1.10.0", than: "1.9.2") == true. Missing parts count as 0.
    /// Non-numeric suffixes ("1.2.0-beta") compare by their numeric prefix only.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        fatalError("unimplemented")
    }

    /// Parses the `releases/latest` JSON body.
    public static func parseRelease(_ json: Data) throws -> ReleaseInfo {
        fatalError("unimplemented")
    }

    /// Fetches the latest non-draft, non-prerelease release.
    public static func latestRelease(repository: String = repository, session: URLSession = .shared) async throws -> ReleaseInfo {
        fatalError("unimplemented")
    }

    /// Unzips `zip` into a fresh temp dir and returns the single top-level `.app`, after checking that it is validly
    /// signed and that its bundle identifier (and team ID, when `current` has one) equals the app at `current`.
    public static func unpackAndVerify(zip: URL, against current: URL) throws -> URL {
        fatalError("unimplemented")
    }

    /// Downloads `release.zipURL`, runs `unpackAndVerify`, then starts a detached helper that waits for process `pid`
    /// to exit, replaces `appURL` with the new bundle and opens it. The caller quits the app right after this returns.
    public static func install(_ release: ReleaseInfo, replacing appURL: URL, pid: Int32 = ProcessInfo.processInfo.processIdentifier,
                               session: URLSession = .shared) async throws {
        fatalError("unimplemented")
    }
}
