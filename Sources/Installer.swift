import Foundation
import AppKit

enum InstallError: LocalizedError {
    case noAppInZip, command(String, Int32, String)
    var errorDescription: String? {
        switch self {
        case .noAppInZip: return "The downloaded zip did not contain OPTCGSim.app"
        case .command(let c, let code, let out): return "\(c) failed (exit \(code)): \(out)"
        }
    }
}

/// Downloads a zip with progress reporting.
final class Downloader: NSObject, URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<URL, Error>?
    private let progress: (Int64, Int64) -> Void
    private let destination: URL
    private var session: URLSession!

    init(destination: URL, progress: @escaping (Int64, Int64) -> Void) {
        self.destination = destination
        self.progress = progress
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 60 * 60 * 3
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    func download(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            continuation = c
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let h = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            finish(.failure(RemoteError.http(h.statusCode))); return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch { finish(.failure(error)) }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }

    private func finish(_ r: Result<URL, Error>) {
        continuation?.resume(with: r); continuation = nil
        session.finishTasksAndInvalidate()
    }
}

enum Installer {
    static let simBundleID = "com.Batsu.OPTCGSim"

    static var isSimRunning: Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == simBundleID || $0.bundleURL?.standardizedFileURL == Paths.targetApp.standardizedFileURL
        }
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            throw InstallError.command(([exe] + args).joined(separator: " "), p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out
    }

    /// Unzips into a fresh staging folder, runs the bundled OPEN_ME_FIRST script(s)
    /// next to the app, and returns the folder holding the prepared OPTCGSim.app.
    static func extractAndPrepare(zip: URL, version: String) throws -> URL {
        let fm = FileManager.default
        let stage = Paths.staging.appendingPathComponent(version, isDirectory: true)
        try? fm.removeItem(at: stage)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        Log.write("Extracting \(zip.lastPathComponent) to \(stage.path)")
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, stage.path])

        guard let appDir = findAppFolder(in: stage) else { throw InstallError.noAppInZip }

        // Run the setup script(s) shipped next to the app (e.g. OPEN_ME_FIRST.applescript).
        let siblings = (try? fm.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil)) ?? []
        let scripts = siblings.filter { ["applescript", "scpt", "command"].contains($0.pathExtension.lowercased()) }
            .sorted { a, b in a.lastPathComponent.uppercased().contains("FIRST") && !b.lastPathComponent.uppercased().contains("FIRST") }
        for s in scripts {
            Log.write("Running setup script \(s.lastPathComponent)")
            if s.pathExtension.lowercased() == "command" {
                try run("/bin/chmod", ["+x", s.path])
                try run("/bin/bash", [s.path])
            } else {
                try run("/usr/bin/osascript", [s.path])
            }
        }
        if scripts.isEmpty {
            Log.write("No setup script found; clearing quarantine directly")
            _ = try? run("/usr/bin/xattr", ["-cr", appDir.appendingPathComponent("OPTCGSim.app").path])
        }
        return appDir
    }

    /// Swaps the prepared app into place. Keeps the previous app as a single backup.
    static func replaceApp(from appDir: URL, previousVersion: String?) throws {
        let fm = FileManager.default
        let newApp = appDir.appendingPathComponent("OPTCGSim.app")
        let target = Paths.targetApp
        // Keep exactly one backup.
        for old in (try? fm.contentsOfDirectory(at: Paths.backups, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: old)
        }
        if fm.fileExists(atPath: target.path) {
            let backup = Paths.backups.appendingPathComponent("OPTCGSim-\(previousVersion ?? "previous").app")
            Log.write("Moving current app to backup \(backup.path)")
            try fm.moveItem(at: target, to: backup)
        }
        do {
            Log.write("Installing new app to \(target.path)")
            try fm.moveItem(at: newApp, to: target)
        } catch {
            // Put the old one back if the move failed.
            if let b = try? fm.contentsOfDirectory(at: Paths.backups, includingPropertiesForKeys: nil).first {
                try? fm.moveItem(at: b, to: target)
            }
            throw error
        }
        _ = try? run("/usr/bin/touch", [target.path])
    }

    static func cleanup(zip: URL?, version: String) {
        if let zip { try? FileManager.default.removeItem(at: zip) }
        try? FileManager.default.removeItem(at: Paths.staging.appendingPathComponent(version, isDirectory: true))
    }

    private static func findAppFolder(in root: URL) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: root.appendingPathComponent("OPTCGSim.app").path) { return root }
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return nil }
        for case let u as URL in e {
            if u.lastPathComponent == "OPTCGSim.app" { return u.deletingLastPathComponent() }
            if u.pathExtension == "app" { e.skipDescendants() }
            if u.pathComponents.count - root.pathComponents.count > 3 { e.skipDescendants() }
        }
        return nil
    }
}
