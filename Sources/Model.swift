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
    static var staging: URL { dir("staging") }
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
