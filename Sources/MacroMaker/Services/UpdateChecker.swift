import Foundation

/// Compares dotted version numbers ("2.2.0" vs "2.1.10") the way a person would.
///
/// Pure and testable: the update check's whole judgement lives here so a wrong
/// answer can never hide inside a network call.
enum VersionCompare {
    /// Splits "v2.2.0 (12)" and "2.2" into numeric components.
    static func parts(_ raw: String) -> [Int] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let noPrefix = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
            ? String(trimmed.dropFirst())
            : trimmed
        var out: [Int] = []
        for chunk in noPrefix.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == " " }) {
            let digits = chunk.prefix(while: \.isNumber)
            if digits.isEmpty { break }
            out.append(Int(digits) ?? 0)
        }
        return out
    }

    /// True when `candidate` is NEWER than `current`.
    ///
    /// Missing trailing components count as 0, and a pre-release suffix
    /// ("2.3.0-beta") is NOT treated as newer than its release: only the numeric
    /// parts decide, which is what the app's own tags use.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = parts(candidate)
        let b = parts(current)
        guard !a.isEmpty else { return false }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

/// The result of looking for a newer release.
struct UpdateInfo: Equatable, Sendable {
    var version: String
    var releaseURL: String
    var assetURL: String?
    var notes: String
}

/// Asks GitHub for the latest release and says whether it is newer than this build.
///
/// Never fails loudly: an update check is a courtesy, so a bad network is simply
/// "no update" — the app keeps working exactly as before.
struct UpdateChecker: Sendable {
    /// The public releases feed for the project.
    static let defaultFeed = URL(string: "https://api.github.com/repos/godman4242/MacroMaker/releases/latest")!

    /// The version this copy is running.
    static var currentVersion: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return (v?.isEmpty == false) ? v! : "0.0.0"
    }

    var feed: URL = UpdateChecker.defaultFeed
    var session: URLSession = .shared

    /// Fetches the latest release. Returns nil on any error or when up to date.
    func check(current: String = UpdateChecker.currentVersion) async -> UpdateInfo? {
        var request = URLRequest(url: feed)
        request.timeoutInterval = 8
        request.setValue("MacroMaker/\(current)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return nil }
            return UpdateChecker.newerRelease(from: data, current: current)
        } catch {
            return nil
        }
    }

    /// Parses a GitHub release payload and keeps it only when it is newer than `current`.
    static func newerRelease(from data: Data, current: String) -> UpdateInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let tag = json["tag_name"] as? String, !tag.isEmpty else { return nil }
        guard VersionCompare.isNewer(tag, than: current) else { return nil }
        let html = (json["html_url"] as? String) ?? "https://github.com/godman4242/MacroMaker/releases"
        var asset: String?
        if let assets = json["assets"] as? [[String: Any]] {
            let zip = assets.first { ($0["name"] as? String)?.lowercased().hasSuffix(".zip") == true }
            asset = zip?["browser_download_url"] as? String
        }
        let body = (json["body"] as? String) ?? ""
        return UpdateInfo(version: tag, releaseURL: html, assetURL: asset, notes: body)
    }
}
