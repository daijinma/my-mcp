import CollabNode
import Foundation
import Testing

@Suite
struct UpdaterTests {
    @Test(arguments: [
        ("1.10.0", "1.9.2", true),
        ("v1.2.0", "1.2", false),
        ("1.2.1", "1.2", true),
        ("2.0.0-beta", "2.0.0", false),
        ("garbage", "1.2", false),
        ("V1.2.3", "v1.2.2", true),
    ])
    func comparesNumericVersion(candidate: String, current: String, expected: Bool) {
        #expect(Updater.isNewer(candidate, than: current) == expected)
    }

    @Test func parsesReleaseAndFindsZipAsset() throws {
        let json = Data("""
            {
                "tag_name": "v1.2.3",
                "body": "Release notes",
                "html_url": "https://example.com/release",
                "assets": [
                    {"name": "MyMCP.dmg.sha256", "browser_download_url": "https://example.com/checksum"},
                    {"name": "MyMCP.zip", "browser_download_url": "https://example.com/download"}
                ]
            }
            """.utf8)

        let release = try Updater.parseRelease(json)
        #expect(release.version == "1.2.3")
        #expect(release.notes == "Release notes")
        #expect(release.pageURL.absoluteString == "https://example.com/release")
        #expect(release.zipURL?.absoluteString == "https://example.com/download")
    }

    @Test func parsesReleaseWithoutZipOrNotes() throws {
        let json = Data("""
            {
                "tag_name": "1.2.3",
                "html_url": "https://example.com/release",
                "assets": [
                    {"name": "MyMCP.dmg.sha256", "browser_download_url": "https://example.com/checksum"}
                ]
            }
            """.utf8)

        let release = try Updater.parseRelease(json)
        #expect(release.zipURL == nil)
        #expect(release.notes.isEmpty)
    }

    @Test(arguments: [
        #"{"html_url":"https://example.com/release","assets":[]}"#,
        #"{"tag_name":"v1.2.3","assets":[]}"#,
    ])
    func rejectsReleaseMissingRequiredField(_ json: String) {
        #expect(throws: UpdateError.badResponse) {
            try Updater.parseRelease(Data(json.utf8))
        }
    }

    // Ad-hoc fixtures have no team ID: a newer, validly signed app still must not self-install without a trust anchor.
    @Test func rejectsNewerAppWhenRunningAppHasNoTeam() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = try makeApp("Current", id: "test.updater.app", in: directory)
        let candidate = try makeApp("Candidate", id: "test.updater.app", version: "1.3.0", in: directory)
        let zip = try archive(candidate, in: directory)

        #expect(throws: UpdateError.bundleMismatch("unsigned")) {
            try Updater.unpackAndVerify(zip: zip, against: current)
        }
    }

    @Test(arguments: ["1.2.0", "1.1.9"])
    func rejectsAppThatIsNotNewer(_ version: String) throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = try makeApp("Current", id: "test.updater.app", in: directory)
        let candidate = try makeApp("Candidate", id: "test.updater.app", version: version, in: directory)
        let zip = try archive(candidate, in: directory)

        #expect(throws: UpdateError.bundleMismatch("version")) {
            try Updater.unpackAndVerify(zip: zip, against: current)
        }
    }

    @Test func rejectsSignedAppWithDifferentBundleID() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = try makeApp("Current", id: "test.updater.app", in: directory)
        let candidate = try makeApp("Candidate", id: "test.updater.other", in: directory)
        let zip = try archive(candidate, in: directory)

        #expect(throws: UpdateError.bundleMismatch("bundle id")) {
            try Updater.unpackAndVerify(zip: zip, against: current)
        }
    }

    @Test func rejectsZipWithoutTopLevelApp() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = try makeApp("Current", id: "test.updater.app", in: directory)
        let readme = directory.appendingPathComponent("README.txt")
        try Data("fixture".utf8).write(to: readme)
        let zip = try archive(readme, in: directory)

        #expect(throws: UpdateError.badArchive) {
            try Updater.unpackAndVerify(zip: zip, against: current)
        }
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func makeApp(_ name: String, id: String, version: String = "1.2.0", in directory: URL) throws -> URL {
        let app = directory.appendingPathComponent("\(name).app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let executables = contents.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: executables, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": id, "CFBundleExecutable": "fixture", "CFBundlePackageType": "APPL",
                                "CFBundleShortVersionString": version],
            format: .xml, options: 0
        )
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let executable = executables.appendingPathComponent("fixture")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try run("/usr/bin/codesign", ["-s", "-", "--force", app.path])
        return app
    }

    private func archive(_ item: URL, in directory: URL) throws -> URL {
        let zip = directory.appendingPathComponent("fixture.zip")
        try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", item.path, zip.path])
        return zip
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "Fixture command failed: \(executable)")
    }
}
