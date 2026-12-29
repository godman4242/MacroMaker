import AppKit
import Foundation

/// Downloads a new release and swaps it in for the running app.
///
/// The swap happens in a tiny shell script that runs AFTER the app quits (a
/// running bundle cannot reliably replace itself). If anything about the
/// download looks wrong the app quits nothing and the user is told.
enum UpdateInstaller {
    enum Failure: Error, LocalizedError {
        case noAsset
        case badDownload(String)
        case notInApplications(String)
        case unpackFailed(String)

        var errorDescription: String? {
            switch self {
            case .noAsset: "This release has no download to install."
            case let .badDownload(why): "The download didn't finish: \(why)"
            case let .notInApplications(path):
                "Automatic install only works when Macro Maker lives in /Applications (it's at \(path)). Download the zip and replace it yourself."
            case let .unpackFailed(why): "The downloaded app couldn't be unpacked: \(why)"
            }
        }
    }

    /// Where the running app actually is.
    static var installedAppURL: URL {
        Bundle.main.bundleURL
    }

    /// True when the app is in /Applications (the only place a self-replace is safe).
    static func isInApplications(_ url: URL = UpdateInstaller.installedAppURL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == "/Applications"
    }

    /// Downloads, verifies and swaps in `info`, then relaunches. Throws with a
    /// message the user can read; never leaves the old app broken.
    static func install(_ info: UpdateInfo, progress: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        guard let asset = info.assetURL, let url = URL(string: asset) else { throw Failure.noAsset }
        let app = installedAppURL
        guard isInApplications(app) else { throw Failure.notInApplications(app.path) }

        progress("Downloading \(info.version)…")
        let (tmpZip, _) = try await URLSession.shared.download(from: url)
        let zip = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacroMaker-\(UUID().uuidString).zip")
        try? FileManager.default.removeItem(at: zip)
        try FileManager.default.moveItem(at: tmpZip, to: zip)

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacroMaker-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        progress("Unpacking…")
        let unpack = work.appendingPathComponent("unpacked", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: unpack, withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", zip.path, unpack.path]
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw Failure.unpackFailed("ditto exit \(p.terminationStatus)") }
        } catch let e as Failure {
            throw e
        } catch {
            throw Failure.unpackFailed(error.localizedDescription)
        }

        // Find the .app inside the zip (it may be nested one level).
        guard let newApp = findApp(in: unpack) else { throw Failure.unpackFailed("no .app inside the zip") }
        guard let newVersion = Bundle(url: newApp)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              VersionCompare.isNewer(newVersion, than: UpdateChecker.currentVersion)
        else {
            throw Failure.unpackFailed("the downloaded app isn't a newer version")
        }

        progress("Installing…")
        // A detached script: wait for this process to exit, move the old app
        // aside, move the new one in, reopen. A failure restores the old app.
        let script = work.appendingPathComponent("swap.sh")
        let oldBackup = work.appendingPathComponent("old.app")
        let body = UpdateInstaller.swapScript(app: app, newApp: newApp, backup: oldBackup,
                                              waitFor: ProcessInfo.processInfo.processIdentifier)
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script.path]
        try p.run()
        // The script waits on THIS pid, so the app must now quit.
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    /// The shell that swaps the new app in once this process has exited.
    ///
    /// Separate from `install` so a test can run it against dummy bundles — the
    /// one place an update could destroy the installed app.
    static func swapScript(app: URL, newApp: URL, backup: URL, waitFor pid: Int32) -> String {
        """
        #!/bin/sh
        while kill -0 \(pid) 2>/dev/null; do sleep 0.3; done
        rm -rf "\(backup.path)"
        mv "\(app.path)" "\(backup.path)" || exit 2
        if mv "\(newApp.path)" "\(app.path)"; then
          xattr -dr com.apple.quarantine "\(app.path)" 2>/dev/null
          ${OPEN_CMD:-open} "\(app.path)"
          exit 0
        else
          mv "\(backup.path)" "\(app.path)"
          ${OPEN_CMD:-open} "\(app.path)"
          exit 3
        fi
        """
    }

    /// Finds the first .app bundle inside `root` (depth <= 2).
    static func findApp(in root: URL) -> URL? {
        let fm = FileManager.default
        guard let top = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return nil }
        if let app = top.first(where: { $0.pathExtension == "app" }) { return app }
        for dir in top where (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if let inner = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
               let app = inner.first(where: { $0.pathExtension == "app" }) { return app }
        }
        return nil
    }
}
