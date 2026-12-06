import Foundation
import AppKit
import UserNotifications
import ServiceManagement

@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    @Published var state: PersistedState
    @Published var phase: Phase = .idle
    @Published var message: String = "Idle"
    @Published var downloadedBytes: Int64 = 0
    @Published var totalBytes: Int64 = 0
    @Published var activeVersion: String?
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    private var timer: Timer?
    private var pending: (appDir: URL, version: String, zip: URL, recordID: UUID)?

    private init() {
        if let d = try? Data(contentsOf: Paths.state),
           let s = try? Self.decoder.decode(PersistedState.self, from: d) {
            state = s
        } else {
            state = PersistedState()
        }
        // Anything left "downloading" from a previous run was interrupted.
        for i in state.history.indices where state.history[i].status == .downloading {
            state.history[i].status = .failed
            state.history[i].error = "Interrupted (updater quit)"
        }
    }

    // MARK: lifecycle

    func start() {
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, err in
            Log.write("Notification permission: \(ok) \(err?.localizedDescription ?? "")")
        }
        if !Paths.isTestRun, !UserDefaults.standard.bool(forKey: "didFirstLaunch") {
            UserDefaults.standard.set(true, forKey: "didFirstLaunch")
            setLaunchAtLogin(true)
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in self.checkNow() }
        }
        ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == Installer.simBundleID {
                Task { @MainActor in self.installPendingIfPossible() }
            }
        }
        reschedule()
        checkNow()
    }

    func reschedule() {
        timer?.invalidate()
        let interval = TimeInterval(max(5, state.checkIntervalMinutes) * 60)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            Task { @MainActor in self.checkNow() }
        }
        timer?.tolerance = 60
    }

    func setInterval(_ minutes: Int) {
        state.checkIntervalMinutes = minutes
        save(); reschedule()
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.write("Launch at login change failed: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    var isBusy: Bool { [.checking, .downloading, .extracting, .installing].contains(phase) }

    // MARK: check

    /// A newer build is on the site (or the sim is missing) and hasn't been installed.
    var updateAvailable: Bool {
        guard let latest = state.latestRemoteVersion else { return false }
        return latest != state.installedVersion || !FileManager.default.fileExists(atPath: Paths.targetApp.path)
    }

    /// Downloads and installs the latest build. Only ever runs when you ask.
    func installLatest() { checkNow(install: true) }

    /// Checks the site. With `install: false` (background checks) it never downloads anything;
    /// it only records and announces that an update is available.
    func checkNow(install: Bool = false) {
        checkForUpdaterRelease()
        guard !isBusy, phase != .waitingForQuit else { return }
        phase = .checking
        message = "Checking optcgsim.com…"
        Task {
            do {
                let remote = try await RemoteSource.fetch(fallbackURL: state.downloadURL)
                state.lastCheck = Date()
                state.lastCheckError = nil
                if state.failingSince != nil { Log.write("Checks working again") }
                state.failingSince = nil
                state.failureNotified = nil
                state.latestRemoteVersion = remote.version
                state.downloadURL = remote.downloadURL.absoluteString
                state.latestPatchNotesTitle = remote.patchNotesTitle
                state.latestPatchNotesURL = remote.patchNotesURL
                Log.write("Check: remote \(remote.version), installed \(state.installedVersion ?? "unknown")")

                let appExists = FileManager.default.fileExists(atPath: Paths.targetApp.path)
                if state.installedVersion == nil && appExists && !install {
                    // First run: assume the copy already in Applications is the current build.
                    state.installedVersion = remote.version
                    state.history.insert(VersionRecord(version: remote.version, detectedAt: Date(), status: .baseline,
                                                       error: "Already installed when the updater was first run"), at: 0)
                    finishIdle("Up to date (\(remote.version))")
                } else if install {
                    save()
                    await downloadAndInstall(remote)
                } else if !appExists || remote.version != state.installedVersion {
                    announceAvailable(remote.version)
                } else {
                    finishIdle("Up to date (\(remote.version))")
                }
            } catch {
                state.lastCheck = Date()
                state.lastCheckError = error.localizedDescription
                Log.write("Check failed: \(error.localizedDescription)")
                noteCheckFailure(error)
                phase = .failed
                message = "Check failed: \(error.localizedDescription)"
                save()
            }
        }
    }

    /// Hours of failed checks in a row before you're notified (`-FailureAlertHours` overrides for testing).
    private var failureAlertHours: Double {
        let h = UserDefaults.standard.double(forKey: "FailureAlertHours")
        return UserDefaults.standard.object(forKey: "FailureAlertHours") == nil ? 24 : h
    }

    private func noteCheckFailure(_ error: Error) {
        let since = state.failingSince ?? Date()
        state.failingSince = since
        guard state.failureNotified != true, Date().timeIntervalSince(since) >= failureAlertHours * 3600 else { return }
        state.failureNotified = true
        Log.write("Checks failing since \(since); notifying")
        notify(title: "OPTCGSim Updater can't check for updates",
               body: "Checks have been failing since \(Self.shortDate.string(from: since)): \(error.localizedDescription). The site may have changed.")
    }

    static let shortDate: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f }()

    /// Older versions that were announced but never installed are marked Skipped once something newer shows up.
    private func markSuperseded(except version: String) {
        for i in state.history.indices where state.history[i].status == .available && state.history[i].version != version {
            state.history[i].status = .skipped
            state.history[i].error = "Superseded by \(version)"
        }
    }

    private func announceAvailable(_ version: String) {
        markSuperseded(except: version)
        if !state.history.contains(where: { $0.version == version && $0.status == .available }) {
            state.history.insert(VersionRecord(version: version, detectedAt: Date(), status: .available), at: 0)
        }
        if state.lastNotifiedVersion != version {
            state.lastNotifiedVersion = version
            notify(title: "OPTCGSim \(version) is available",
                   body: "Open OPTCGSim Updater and click Install Update when you're ready.")
        }
        finishIdle("Update available: \(version)")
    }

    // MARK: download + install

    private func downloadAndInstall(_ remote: RemoteInfo) async {
        markSuperseded(except: remote.version)
        // Reuse the "available" row for this version if there is one, so history shows one line per version.
        var rec: VersionRecord
        if let i = state.history.firstIndex(where: { $0.version == remote.version && $0.status == .available }) {
            rec = state.history[i]
            rec.downloadStartedAt = Date(); rec.bytes = remote.size; rec.status = .downloading
            state.history[i] = rec
        } else {
            rec = VersionRecord(version: remote.version, detectedAt: Date(), downloadStartedAt: Date(),
                                bytes: remote.size, status: .downloading)
            state.history.insert(rec, at: 0)
        }
        save()
        activeVersion = remote.version
        phase = .downloading
        message = "Downloading \(remote.version)…"
        downloadedBytes = 0; totalBytes = remote.size

        if Installer.isSimRunning {
            notify(title: "OPTCGSim \(remote.version) is downloading",
                   body: "It will be installed after you quit OPTCGSim.")
        }

        let zipURL = Paths.downloads.appendingPathComponent("\(remote.version)_Mac.zip")
        do {
            let dl = Downloader(destination: zipURL) { done, total in
                Task { @MainActor in
                    self.downloadedBytes = done
                    if total > 0 { self.totalBytes = total }
                }
            }
            _ = try await dl.download(remote.downloadURL)
            rec.downloadFinishedAt = Date()
            rec.status = .downloaded
            update(rec)
            Log.write("Downloaded \(remote.version) (\(downloadedBytes) bytes)")

            phase = .extracting
            message = "Unpacking \(remote.version) and running OPEN_ME_FIRST…"
            let version = remote.version
            let appDir = try await Task.detached { try Installer.extractAndPrepare(zip: zipURL, version: version) }.value
            pending = (appDir, remote.version, zipURL, rec.id)
            installPendingIfPossible()
        } catch {
            rec.status = .failed
            rec.error = error.localizedDescription
            update(rec)
            Log.write("Update \(remote.version) failed: \(error.localizedDescription)")
            Installer.cleanup(zip: zipURL, version: remote.version)
            phase = .failed
            message = "Update failed: \(error.localizedDescription)"
            activeVersion = nil
            save()
        }
    }

    func installPendingIfPossible() {
        guard let p = pending else { return }
        if Installer.isSimRunning {
            if phase != .waitingForQuit {
                phase = .waitingForQuit
                message = "\(p.version) is ready. It will install when you quit OPTCGSim."
                notify(title: "OPTCGSim \(p.version) is ready",
                       body: "Quit the sim and the update will install automatically.")
            }
            return
        }
        phase = .installing
        message = "Installing \(p.version)…"
        let previous = state.installedVersion
        Task {
            var rec = state.history.first { $0.id == p.recordID }
            do {
                try await Task.detached { try Installer.replaceApp(from: p.appDir, previousVersion: previous) }.value
                state.installedVersion = p.version
                rec?.installedAt = Date(); rec?.status = .installed; rec?.error = nil
                if let rec { update(rec) }
                Installer.cleanup(zip: p.zip, version: p.version)
                pending = nil
                activeVersion = nil
                Log.write("Installed \(p.version)")
                notify(title: "OPTCGSim updated to \(p.version)", body: "The new version is in your Applications folder.")
                finishIdle("Up to date (\(p.version))")
            } catch {
                rec?.status = .failed; rec?.error = error.localizedDescription
                if let rec { update(rec) }
                pending = nil
                activeVersion = nil
                Installer.cleanup(zip: p.zip, version: p.version)
                Log.write("Install failed: \(error.localizedDescription)")
                phase = .failed
                message = "Install failed: \(error.localizedDescription)"
                notify(title: "OPTCGSim update failed", body: error.localizedDescription)
                save()
            }
        }
    }

    // MARK: updater self-check

    static let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    var updaterUpdateAvailable: Bool {
        guard let v = state.updaterLatestVersion else { return false }
        return Self.isNewer(v, than: Self.currentVersion)
    }

    /// At most once a day, asks GitHub for this app's latest release and notifies once per newer version.
    func checkForUpdaterRelease(force: Bool = false) {
        if !force, let last = state.updaterLastCheck, Date().timeIntervalSince(last) < 24 * 3600 { return }
        state.updaterLastCheck = Date()
        let api = UserDefaults.standard.string(forKey: "UpdaterReleasesURL")
            ?? "https://api.github.com/repos/bwalks/optcgsim-updater/releases/latest"
        guard let url = URL(string: api) else { return }
        Task {
            do {
                var req = URLRequest(url: url)
                req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, resp) = try await RemoteSource.session.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200,
                      let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = json["tag_name"] as? String else { return }
                let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                state.updaterLatestVersion = version
                state.updaterReleaseURL = json["html_url"] as? String
                Log.write("Updater release check: latest \(version), running \(Self.currentVersion)")
                if Self.isNewer(version, than: Self.currentVersion), state.updaterNotifiedVersion != version {
                    state.updaterNotifiedVersion = version
                    notify(title: "OPTCGSim Updater \(version) is available",
                           body: "You're on \(Self.currentVersion). Open the status window to get the new version.")
                }
                save()
            } catch {
                Log.write("Updater release check failed: \(error.localizedDescription)")
            }
        }
    }

    /// Compares dotted numeric versions ("1.10.0" > "1.9.2").
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }, pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: helpers

    private func finishIdle(_ msg: String) {
        phase = .idle
        message = msg
        save()
    }

    private func update(_ rec: VersionRecord) {
        if let i = state.history.firstIndex(where: { $0.id == rec.id }) { state.history[i] = rec }
        save()
    }

    func save() {
        if state.history.count > 200 { state.history = Array(state.history.prefix(200)) }
        if let d = try? Self.encoder.encode(state) { try? d.write(to: Paths.state, options: .atomic) }
    }

    func notify(title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)) { err in
            if let err { Log.write("Notification failed: \(err.localizedDescription)") }
        }
    }

    static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted]; return e }()
    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound, .list])
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        DispatchQueue.main.async { AppDelegate.showStatusWindow() }
        done()
    }
}
