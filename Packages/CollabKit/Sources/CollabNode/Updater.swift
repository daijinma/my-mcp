import Foundation
import Security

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
        let candidateParts = versionParts(candidate)
        let currentParts = versionParts(current)
        for index in 0..<max(candidateParts.count, currentParts.count) {
            let candidatePart = index < candidateParts.count ? candidateParts[index] : ""
            let currentPart = index < currentParts.count ? currentParts[index] : ""
            if candidatePart.count != currentPart.count {
                return candidatePart.count > currentPart.count
            }
            if candidatePart != currentPart {
                return candidatePart > currentPart
            }
        }
        return false
    }

    /// Parses the `releases/latest` JSON body.
    public static func parseRelease(_ json: Data) throws -> ReleaseInfo {
        guard let release = try? JSONDecoder().decode(GitHubRelease.self, from: json) else {
            throw UpdateError.badResponse
        }
        return ReleaseInfo(
            version: withoutVersionPrefix(release.tag),
            notes: release.body ?? "",
            pageURL: release.pageURL,
            zipURL: release.assets.first { $0.name.hasSuffix(".zip") }?.downloadURL
        )
    }

    /// Fetches the latest non-draft, non-prerelease release.
    public static func latestRelease(repository: String = repository, session: URLSession = .shared) async throws -> ReleaseInfo {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw UpdateError.badResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MyMCP-Updater", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try checkResponse(response)
        return try parseRelease(data)
    }

    /// Unzips `zip` into a fresh temp dir and returns the single top-level `.app`, after checking that it is validly
    /// signed and that its bundle identifier (and team ID, when `current` has one) equals the app at `current`.
    public static func unpackAndVerify(zip: URL, against current: URL) throws -> URL {
        let files = FileManager.default
        let directory = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: current, create: true)
        do {
            guard try run("/usr/bin/ditto", ["-x", "-k", zip.path, directory.path]) else {
                throw UpdateError.badArchive
            }
            let apps = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "app" }
            guard apps.count == 1, let app = apps.first else { throw UpdateError.badArchive }
            let attributes = try app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attributes.isDirectory == true, attributes.isSymbolicLink == false else {
                throw UpdateError.badArchive
            }
            guard try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) else {
                throw UpdateError.bundleMismatch("signature")
            }
            guard let id = Bundle(url: current)?.bundleIdentifier, Bundle(url: app)?.bundleIdentifier == id else {
                throw UpdateError.bundleMismatch("bundle id")
            }
            // A stale or wrong zip must not downgrade the app or loop on the same update.
            guard let newVersion = shortVersion(app), let currentVersion = shortVersion(current),
                  isNewer(newVersion, than: currentVersion) else {
                throw UpdateError.bundleMismatch("version")
            }
            // The running app's team ID is the trust anchor. Ad-hoc builds have none, so they never self-install
            // (the caller falls back to the release page).
            guard let currentTeam = try signingTeam(for: current) else { throw UpdateError.bundleMismatch("unsigned") }
            guard try signingTeam(for: app) == currentTeam else { throw UpdateError.bundleMismatch("team") }
            return app
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    /// Downloads `release.zipURL`, runs `unpackAndVerify`, then starts a detached helper that waits for process `pid`
    /// to exit, replaces `appURL` with the new bundle and opens it. The caller quits the app right after this returns.
    public static func install(_ release: ReleaseInfo, replacing appURL: URL, pid: Int32 = ProcessInfo.processInfo.processIdentifier,
                               session: URLSession = .shared) async throws {
        guard let zipURL = release.zipURL else { throw UpdateError.noZipAsset }
        let files = FileManager.default
        let parent = appURL.deletingLastPathComponent()
        guard files.isWritableFile(atPath: appURL.path) else { throw UpdateError.notWritable(appURL.path) }
        guard files.isWritableFile(atPath: parent.path) else { throw UpdateError.notWritable(parent.path) }
        let backup = appURL.path + ".old"
        guard !files.fileExists(atPath: backup), (try? files.destinationOfSymbolicLink(atPath: backup)) == nil else {
            throw CocoaError(.fileWriteFileExists)
        }

        let (download, response) = try await session.download(from: zipURL)
        defer { try? files.removeItem(at: download) }
        try checkResponse(response)
        let zip = files.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip")
        try files.moveItem(at: download, to: zip)
        defer { try? files.removeItem(at: zip) }

        let verified = try unpackAndVerify(zip: zip, against: appURL)
        defer { try? files.removeItem(at: verified.deletingLastPathComponent()) }

        // The replacement directory is temporary. Give the helper a sibling
        // directory that will survive the app's exit and stay on the same volume.
        let staging = parent.appendingPathComponent(".MyMCP-update-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let replacement = staging.appendingPathComponent(verified.lastPathComponent, isDirectory: true)
            try files.moveItem(at: verified, to: replacement)
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = ["-c", installScript, "sh", String(pid), appURL.path, replacement.path]
            helper.standardInput = FileHandle.nullDevice
            helper.standardOutput = FileHandle.nullDevice
            helper.standardError = FileHandle.nullDevice
            try helper.run()
        } catch {
            try? files.removeItem(at: staging)
            throw error
        }
    }

    private static func withoutVersionPrefix(_ version: String) -> String {
        guard version.first == "v" || version.first == "V" else { return version }
        return String(version.dropFirst())
    }

    private static func versionParts(_ version: String) -> [Substring] {
        withoutVersionPrefix(version).split(separator: ".", omittingEmptySubsequences: false).map { part in
            part.prefix { ("0"..."9").contains($0) }.drop(while: { $0 == "0" })
        }
    }

    private struct GitHubRelease: Decodable {
        let tag: String
        let body: String?
        let pageURL: URL
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tag = "tag_name"
            case body
            case pageURL = "html_url"
            case assets
        }

        struct Asset: Decodable {
            let name: String
            let downloadURL: URL

            enum CodingKeys: String, CodingKey {
                case name
                case downloadURL = "browser_download_url"
            }
        }
    }

    private static func checkResponse(_ response: URLResponse) throws {
        guard let response = response as? HTTPURLResponse else { throw UpdateError.badResponse }
        guard (200..<300).contains(response.statusCode) else { throw UpdateError.http(response.statusCode) }
    }

    private static func run(_ executable: String, _ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private static func shortVersion(_ app: URL) -> String? {
        Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private static func signingTeam(for app: URL) throws -> String? {
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
                == errSecSuccess else {
            throw UpdateError.bundleMismatch("team")
        }
        return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private static let installScript = """
        trap '' HUP
        trap '/bin/rm -rf "${3%/*}"' EXIT
        while kill -0 "$1" 2>/dev/null; do /bin/sleep 1; done
        backup="$2.old"
        if [ -e "$backup" ] || [ -L "$backup" ]; then exit 1; fi
        /bin/mv "$2" "$backup" || exit 1
        if ! /bin/mv "$3" "$2"; then
            /bin/mv "$backup" "$2"
            exit 1
        fi
        /usr/bin/xattr -dr com.apple.quarantine "$2" || true
        # Keep the old app until the new one launches; if it does not, put the old one back and open it.
        if /usr/bin/open "$2"; then
            /bin/rm -rf "$backup"
        else
            /bin/rm -rf "$2" && /bin/mv "$backup" "$2"
            /usr/bin/open "$2"
        fi
        """
}
