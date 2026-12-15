import Foundation

enum Phase: String, Codable {
    case idle, checking, downloading, extracting, waitingForQuit, installing, failed
}

enum RecordStatus: String, Codable {
    case available, skipped, downloading, downloaded, installed, failed, baseline
}

struct VersionRecord: Codable, Identifiable {
    var id = UUID()
    var version: String
    var detectedAt: Date
    var downloadStartedAt: Date?
    var downloadFinishedAt: Date?
    var installedAt: Date?
    var bytes: Int64?
    var status: RecordStatus
    var error: String?
}

struct PersistedState: Codable {
    var installedVersion: String?
    var latestRemoteVersion: String?
    var latestPatchNotesTitle: String?
    var latestPatchNotesURL: String?
    var lastCheck: Date?
    var lastCheckError: String?
    var downloadURL: String?
    var lastNotifiedVersion: String?
    /// When checks started failing in a row (nil while checks succeed).
    var failingSince: Date?
    var failureNotified: Bool?
    /// Newer release of this updater on GitHub, if any.
    var updaterLatestVersion: String?
    var updaterReleaseURL: String?
    var updaterLastCheck: Date?
    var updaterNotifiedVersion: String?
    var checkIntervalMinutes: Int = 60
    var history: [VersionRecord] = []
}

enum Paths {
    /// OPTCG_SUPPORT_DIR lets a test run keep its state away from the real one.
    static let isTestRun = ProcessInfo.processInfo.environment["OPTCG_SUPPORT_DIR"] != nil
    static let support: URL = {
        let u = ProcessInfo.processInfo.environment["OPTCG_SUPPORT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OPTCGSimUpdater", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static var state: URL { support.appendingPathComponent("state.json") }
    static var log: URL { support.appendingPathComponent("updater.log") }
    static var downloads: URL { dir("downloads") }
    /// Where downloads are unzipped. Never inside Application Support: see `stagingBase`.
    static var staging: URL {
        let env = ProcessInfo.processInfo.environment
        let u = stagingBase(
            caches: env["OPTCG_CACHES_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0],
            temp: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true))
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// The sim's OPEN_ME_FIRST script doesn't quote paths in its `chmod` step, so it fails
    /// in any folder whose path has a space (like "Application Support"). Pick a folder without one.
    static func stagingBase(caches: URL, temp: URL) -> URL {
        let candidates = [caches.appendingPathComponent("OPTCGSimUpdater/staging", isDirectory: true),
                          temp.appendingPathComponent("OPTCGSimUpdater-staging", isDirectory: true)]
        return candidates.first { !$0.path.contains(where: \.isWhitespace) }
            ?? URL(fileURLWithPath: "/private/tmp/OPTCGSimUpdater-staging", isDirectory: true)
    }
    static var backups: URL { dir("backups") }

    /// Override with `defaults write com.local.OPTCGSimUpdater TargetAppPath /some/path/OPTCGSim.app` for testing.
    static var targetApp: URL {
        if let p = UserDefaults.standard.string(forKey: "TargetAppPath"), !p.isEmpty { return URL(fileURLWithPath: p) }
        return URL(fileURLWithPath: "/Applications/OPTCGSim.app")
    }

    private static func dir(_ name: String) -> URL {
        let u = support.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}

enum Log {
    private static let fmt: ISO8601DateFormatter = ISO8601DateFormatter()
    static func write(_ msg: String) {
        let line = "\(fmt.string(from: Date())) \(msg)\n"
        NSLog("%@", msg)
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: Paths.log) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: Paths.log)
        }
    }
}

/// History rules, kept separate so they can be tested: one row per version where possible.
enum History {
    /// Older versions that were announced but never installed become Skipped once a newer one shows up.
    static func markSuperseded(_ h: inout [VersionRecord], by version: String) {
        for i in h.indices where h[i].status == .available && h[i].version != version {
            h[i].status = .skipped
            h[i].error = "Superseded by \(version)"
        }
    }

    /// Records that `version` is available, unless it already has a row waiting on you (Available or Failed).
    static func markAvailable(_ h: inout [VersionRecord], version: String, now: Date = Date()) {
        markSuperseded(&h, by: version)
        if !h.contains(where: { $0.version == version && [.available, .failed].contains($0.status) }) {
            h.insert(VersionRecord(version: version, detectedAt: now, status: .available), at: 0)
        }
    }

    /// Starts an install of `version`, reusing its Available or Failed row; returns that row's index.
    @discardableResult
    static func beginInstall(_ h: inout [VersionRecord], version: String, bytes: Int64, now: Date = Date()) -> Int {
        markSuperseded(&h, by: version)
        if let i = h.firstIndex(where: { $0.version == version && [.available, .failed].contains($0.status) }) {
            h[i].downloadStartedAt = now; h[i].downloadFinishedAt = nil
            h[i].bytes = bytes; h[i].status = .downloading; h[i].error = nil
            return i
        }
        h.insert(VersionRecord(version: version, detectedAt: now, downloadStartedAt: now, bytes: bytes, status: .downloading), at: 0)
        return 0
    }
}
