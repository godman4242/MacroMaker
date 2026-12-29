import Foundation
import Testing
@testable import MacroMaker

/// The update check's whole judgement: dotted-version comparison and the GitHub
/// release payload. Pure, so a wrong answer can never hide inside a network call.
@Suite struct UpdateCheckerTests {

    // MARK: Version comparison

    @Test func aHigherMinorVersionIsNewer() {
        #expect(VersionCompare.isNewer("2.3.0", than: "2.2.0"))
        #expect(!VersionCompare.isNewer("2.2.0", than: "2.2.0"))
        #expect(!VersionCompare.isNewer("2.1.9", than: "2.2.0"))
    }

    @Test func tenBeatsNineNumericallyNotAlphabetically() {
        // The classic string-compare bug: "2.10.0" < "2.9.0" as text.
        #expect(VersionCompare.isNewer("2.10.0", than: "2.9.0"))
        #expect(!VersionCompare.isNewer("2.9.0", than: "2.10.0"))
    }

    @Test func aVTagPrefixIsIgnored() {
        #expect(VersionCompare.isNewer("v2.3.0", than: "2.2.0"))
        #expect(VersionCompare.isNewer("V2.3.0", than: "2.2.0"))
    }

    @Test func missingTrailingComponentsCountAsZero() {
        #expect(VersionCompare.isNewer("2.3", than: "2.2.0"))
        #expect(!VersionCompare.isNewer("2.2", than: "2.2.0"))
        #expect(!VersionCompare.isNewer("2.2.0", than: "2.2"))
    }

    @Test func aPreReleaseDoesNotBeatItsOwnRelease() {
        #expect(!VersionCompare.isNewer("2.3.0-beta", than: "2.3.0"))
    }

    @Test func garbageIsNeverNewer() {
        #expect(!VersionCompare.isNewer("", than: "2.2.0"))
        #expect(!VersionCompare.isNewer("banana", than: "2.2.0"))
    }

    // MARK: Release payload

    private func payload(tag: String, asset: String? = "https://example.test/MacroMaker.zip") -> Data {
        var assets: [[String: Any]] = []
        if let asset { assets.append(["name": "MacroMaker.zip", "browser_download_url": asset]) }
        let json: [String: Any] = [
            "tag_name": tag,
            "html_url": "https://github.com/godman4242/MacroMaker/releases/tag/\(tag)",
            "body": "notes",
            "assets": assets,
        ]
        return try! JSONSerialization.data(withJSONObject: json)
    }

    @Test func aNewerReleaseIsReportedWithItsZip() {
        let info = UpdateChecker.newerRelease(from: payload(tag: "v2.3.0"), current: "2.2.0")
        #expect(info?.version == "v2.3.0")
        #expect(info?.assetURL == "https://example.test/MacroMaker.zip")
        #expect(info?.releaseURL.contains("v2.3.0") == true)
    }

    @Test func theSameVersionIsNotAnUpdate() {
        #expect(UpdateChecker.newerRelease(from: payload(tag: "v2.2.0"), current: "2.2.0") == nil)
        #expect(UpdateChecker.newerRelease(from: payload(tag: "v2.1.1"), current: "2.2.0") == nil)
    }

    @Test func anOlderReleaseIsNotOffered() {
        #expect(UpdateChecker.newerRelease(from: payload(tag: "v2.1.1"), current: "2.2.0") == nil)
    }

    @Test func aReleaseWithoutAZipStillOffersThePage() {
        let info = UpdateChecker.newerRelease(from: payload(tag: "v2.3.0", asset: nil), current: "2.2.0")
        #expect(info?.assetURL == nil)
        #expect(info?.releaseURL.contains("v2.3.0") == true)
    }

    @Test func malformedJsonIsNotAnUpdate() {
        #expect(UpdateChecker.newerRelease(from: Data("not json".utf8), current: "2.2.0") == nil)
        #expect(UpdateChecker.newerRelease(from: Data("{}".utf8), current: "2.2.0") == nil)
    }

    @Test func theCurrentVersionIsReadFromTheBundle() {
        // Never empty — a missing key must not make every release look newer.
        #expect(!UpdateChecker.currentVersion.isEmpty)
    }
}

/// The self-updater's guards — the parts that keep a bad download from breaking
/// the installed app.
@Suite struct UpdateInstallerTests {

    @Test func onlyAnAppInApplicationsIsReplacedInPlace() {
        let inApps = URL(fileURLWithPath: "/Applications/Macro Maker.app")
        #expect(UpdateInstaller.isInApplications(inApps))
        #expect(!UpdateInstaller.isInApplications(URL(fileURLWithPath: "/Users/x/Downloads/Macro Maker.app")))
        #expect(!UpdateInstaller.isInApplications(URL(fileURLWithPath: "/Applications/Sub/Macro Maker.app")))
    }

    @Test func findsAnAppAtTheTopOfTheZip() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("upd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Macro Maker.app"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(UpdateInstaller.findApp(in: root)?.lastPathComponent == "Macro Maker.app")
    }

    @Test func findsAnAppNestedOneLevelDown() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("upd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("dist/Macro Maker.app"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(UpdateInstaller.findApp(in: root)?.lastPathComponent == "Macro Maker.app")
    }

    @Test func noAppIsNilNotACrash() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("upd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(UpdateInstaller.findApp(in: root) == nil)
        #expect(UpdateInstaller.findApp(in: root.appendingPathComponent("nope")) == nil)
    }
}

/// Runs the REAL swap script against dummy bundles in a temp dir.
///
/// This is the one step that could destroy the installed app, so it is executed
/// rather than assumed: success path, failure path, and the restore-on-failure.
@Suite struct UpdateSwapScriptTests {

    private func makeBundle(at url: URL, marker: String) throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try marker.write(to: url.appendingPathComponent("Contents/marker.txt"), atomically: true, encoding: .utf8)
    }

    private func run(_ script: String) throws -> Int32 {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("swap-\(UUID().uuidString).sh")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [file.path]
        // OPEN_CMD=true: never actually launch anything during a test.
        var env = ProcessInfo.processInfo.environment
        env["OPEN_CMD"] = "true"
        p.environment = env
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    @Test func aDeadPidLetsTheSwapRunAndReplacesTheApp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("swap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let app = root.appendingPathComponent("Macro Maker.app")
        let newApp = root.appendingPathComponent("new/Macro Maker.app")
        let backup = root.appendingPathComponent("old.app")
        try makeBundle(at: app, marker: "old")
        try makeBundle(at: newApp, marker: "new")

        // A pid that has already exited (1 is launchd — use a fresh one-shot).
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try p.run(); p.waitUntilExit()
        let gone = p.processIdentifier

        let script = UpdateInstaller.swapScript(app: app, newApp: newApp, backup: backup, waitFor: gone)
        #expect(try run(script) == 0)
        #expect(try String(contentsOf: app.appendingPathComponent("Contents/marker.txt"), encoding: .utf8) == "new")
        #expect(FileManager.default.fileExists(atPath: backup.path))
    }

    @Test func aMissingNewAppRestoresTheOldOneAndFailsLoudly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("swap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let app = root.appendingPathComponent("Macro Maker.app")
        let newApp = root.appendingPathComponent("new/Macro Maker.app")   // never created
        let backup = root.appendingPathComponent("old.app")
        try makeBundle(at: app, marker: "old")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try p.run(); p.waitUntilExit()

        let script = UpdateInstaller.swapScript(app: app, newApp: newApp, backup: backup, waitFor: p.processIdentifier)
        let status = try run(script)
        #expect(status == 3, "a failed swap must exit non-zero so the caller can tell")
        // The old app is back exactly where it was.
        #expect(FileManager.default.fileExists(atPath: app.path))
        #expect(try String(contentsOf: app.appendingPathComponent("Contents/marker.txt"), encoding: .utf8) == "old")
    }
}

/// Live check against the real GitHub releases API. Opt-in via MM_UPDATE_LIVE=1.
@Suite struct UpdateCheckerLiveTests {

    @Test func theRealFeedReportsAnOlderBuildAsOutdated() async throws {
        guard ProcessInfo.processInfo.environment["MM_UPDATE_LIVE"] == "1" else { return }
        let checker = UpdateChecker()
        // Pretend we're on the 2.1.1 release: the live feed should offer 2.2.0 (or later).
        let found = await checker.check(current: "2.1.1")
        print("LIVE UPDATE CHECK →", found?.version ?? "nil", found?.assetURL ?? "-")
        #expect(found != nil, "an older build should be offered the latest release")
        #expect(found?.assetURL?.hasSuffix(".zip") == true, "the release should expose a .zip asset")

        // And a brand-new version is NOT offered anything.
        let upToDate = await checker.check(current: "99.0.0")
        #expect(upToDate == nil)
    }
}
