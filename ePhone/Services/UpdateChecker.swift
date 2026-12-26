//
//  UpdateChecker.swift
//  ePhone
//
//  Checks the public source JSON (or the latest GitHub Release as a fallback)
//  for a newer build and shows one notice per new build. Network errors and
//  offline use stay silent.
//

import Foundation
import UIKit

/// One newer build found by UpdateChecker.
struct UpdateNotice: Identifiable, Equatable {
    let id: String
    let version: String
    let build: Int
    let message: String
    let downloadURL: URL
}

final class UpdateChecker: ObservableObject {
    @Published var notice: UpdateNotice?

    /// Where the Download button sends the user.
    static let downloadPageURL = URL(string: "https://ephone-ios.github.io/ePhone/download/")!
    private static let sourceURL = URL(string: "https://ephone-ios.github.io/ePhone/source.json")!
    private static let releaseAPIURL = URL(string: "https://api.github.com/repos/ePhone-ios/ePhone/releases/latest")!
    /// Build number of the last notice shown, so one build pops up once.
    private static let shownBuildKey = "ephone.updateNoticeShownBuild"
    /// Automatic checks run at most once per hour.
    private static let minimumCheckInterval: TimeInterval = 3600

    fileprivate struct RemoteBuild {
        let version: String
        let build: Int
        let notes: String?
    }

    private var lastCheck: Date?
    private var isChecking = false

    private var localBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0
    }

    /// Checks for a newer build. Call on the main thread. A failed check stays
    /// silent. `force` skips the one-hour throttle.
    func checkForUpdates(force: Bool = false) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.checkForUpdates(force: force) }
            return
        }
        // The CI screenshot job passes this argument and must not get a popup.
        guard !ProcessInfo.processInfo.arguments.contains("-ephone-screenshot") else { return }
        if !force, let last = lastCheck, Date().timeIntervalSince(last) < Self.minimumCheckInterval {
            return
        }
        guard !isChecking else { return }
        lastCheck = Date()
        isChecking = true
        fetchRemote { [weak self] remote in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isChecking = false
                guard let remote = remote else { return }
                self.presentIfNewer(remote)
            }
        }
    }

    // MARK: - Network

    private func fetchRemote(completion: @escaping (RemoteBuild?) -> Void) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)

        var request = URLRequest(url: Self.sourceURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        session.dataTask(with: request) { [weak self] data, _, _ in
            if let data = data, let remote = Self.parseSource(data) {
                session.finishTasksAndInvalidate()
                completion(remote)
                return
            }
            self?.fetchLatestRelease(session: session, completion: completion)
        }.resume()
    }

    private func fetchLatestRelease(session: URLSession, completion: @escaping (RemoteBuild?) -> Void) {
        var request = URLRequest(url: Self.releaseAPIURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { data, _, _ in
            defer { session.finishTasksAndInvalidate() }
            guard let data = data, let remote = Self.parseLatestRelease(data) else {
                completion(nil)
                return
            }
            completion(remote)
        }.resume()
    }

    // MARK: - Parsing

    /// Reads the newest version from the AltStore-style source JSON.
    private static func parseSource(_ data: Data) -> RemoteBuild? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let apps = json["apps"] as? [[String: Any]], !apps.isEmpty else { return nil }
        let app = apps.first(where: { ($0["bundleIdentifier"] as? String) == "com.ephone.app" }) ?? apps[0]
        guard let versions = app["versions"] as? [[String: Any]],
              let latest = versions.first else { return nil }
        guard let build = intValue(latest["buildVersion"]),
              let version = latest["version"] as? String, !version.isEmpty else { return nil }
        let notes = latest["localizedDescription"] as? String
        return RemoteBuild(version: version, build: build, notes: notes)
    }

    /// Reads the build number from a release tag like "v2.2.6-build.74".
    private static func parseLatestRelease(_ data: Data) -> RemoteBuild? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else { return nil }
        let pattern = "build[.-]?(\\d+)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              let buildRange = Range(match.range(at: 1), in: tag),
              let build = Int(tag[buildRange]) else { return nil }
        var version = tag
        if let buildMarker = tag.range(of: "-build", options: [.caseInsensitive]) {
            version = String(tag[..<buildMarker.lowerBound])
        } else if let cut = tag.range(of: "build", options: [.caseInsensitive]) {
            version = String(tag[..<cut.lowerBound])
        }
        while version.hasPrefix("v") || version.hasPrefix("V") {
            version.removeFirst()
        }
        version = version.trimmingCharacters(in: CharacterSet(charactersIn: "-_. "))
        if version.isEmpty { version = "New" }
        let body = json["body"] as? String
        return RemoteBuild(version: version, build: build, notes: body)
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    // MARK: - Notice

    private func presentIfNewer(_ remote: RemoteBuild) {
        let local = localBuild
        guard remote.build > local else { return }
        // One popup per remote build.
        guard UserDefaults.standard.integer(forKey: Self.shownBuildKey) < remote.build else { return }
        UserDefaults.standard.set(remote.build, forKey: Self.shownBuildKey)
        let message = Self.noticeMessage(remote: remote, localBuild: local)
        notice = UpdateNotice(id: String(remote.build),
                              version: remote.version,
                              build: remote.build,
                              message: message,
                              downloadURL: Self.downloadPageURL)
    }

    /// "ePhone 2.2.6 (build 74) is out. You have build 73." plus the first
    /// sentence of the release notes when it is short.
    fileprivate static func noticeMessage(remote: RemoteBuild, localBuild: Int) -> String {
        let head = "ePhone \(remote.version) (build \(remote.build)) is out. You have build \(localBuild)."
        guard let notes = remote.notes, let sentence = firstSentence(of: notes), !sentence.isEmpty else {
            return head
        }
        return head + " " + sentence
    }

    /// Strips common Markdown and returns the first sentence, limited in length.
    private static func firstSentence(of notes: String) -> String? {
        var text = notes
        // Markdown links [title](url) become their title.
        if let linkRegex = try? NSRegularExpression(pattern: "\\[([^\\]]+)\\]\\([^)]*\\)") {
            let range = NSRange(text.startIndex..., in: text)
            text = linkRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
        }
        let stripped = CharacterSet(charactersIn: "*#_`>~")
        text = text.unicodeScalars.map { stripped.contains($0) ? " " : String($0) }.joined()
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard var first = lines.first else { return nil }
        if let dot = first.range(of: ". ") ?? first.range(of: ".\n") {
            first = String(first[..<dot.lowerBound]) + "."
        } else if first.count > 170 {
            first = String(first.prefix(160)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return first
    }
}
