import SwiftUI
import AppKit

struct StatusView: View {
    @ObservedObject var u = Updater.shared

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f
    }()
    private func d(_ date: Date?) -> String { date.map { Self.dateFmt.string(from: $0) } ?? "—" }
    private func mb(_ b: Int64?) -> String {
        guard let b, b > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if u.updaterUpdateAvailable, let v = u.state.updaterLatestVersion {
                HStack {
                    Image(systemName: "sparkles")
                    Text("OPTCGSim Updater \(v) is available (you have \(Updater.currentVersion)).")
                    Spacer()
                    if let l = u.state.updaterReleaseURL, let url = URL(string: l) { Link("View release", destination: url) }
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            header
            currentActivity
            settings
            Divider()
            Text("Version history").font(.headline)
            historyTable
        }
        .padding(20)
        .frame(minWidth: 720, minHeight: 520)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 32) {
            stat("Installed", u.state.installedVersion ?? "Unknown")
            stat("Latest on optcgsim.com", u.state.latestRemoteVersion ?? "—")
            stat("Last checked", d(u.state.lastCheck))
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                if u.updateAvailable && !u.isBusy && u.phase != .waitingForQuit {
                    Button("Install Update (\(u.state.latestRemoteVersion ?? ""))") { u.installLatest() }
                        .buttonStyle(.borderedProminent)
                }
                Button("Check now") { u.checkNow() }.disabled(u.isBusy || u.phase == .waitingForQuit)
                Button("Open OPTCGSim") { NSWorkspace.shared.open(Paths.targetApp) }
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3).bold()
        }
    }

    private var currentActivity: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: icon).foregroundStyle(u.phase == .failed ? .red : .accentColor)
                    Text(u.message)
                    Spacer()
                }
                if u.phase == .downloading {
                    ProgressView(value: Double(u.downloadedBytes), total: Double(max(u.totalBytes, 1)))
                    Text("\(mb(u.downloadedBytes)) of \(mb(u.totalBytes))").font(.caption).foregroundStyle(.secondary)
                } else if [.checking, .extracting, .installing].contains(u.phase) {
                    ProgressView().progressViewStyle(.linear)
                }
                if let since = u.state.failingSince {
                    Text("Checks failing since \(d(since)). You'll be notified if this lasts a day.")
                        .font(.caption).foregroundStyle(.red)
                }
                if let t = u.state.latestPatchNotesTitle, let l = u.state.latestPatchNotesURL, let url = URL(string: l) {
                    Link("Latest patch notes: \(t)", destination: url).font(.caption)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
        } label: { Text("Current status") }
    }

    private var icon: String {
        switch u.phase {
        case .idle: return u.updateAvailable ? "arrow.down.circle" : "checkmark.circle.fill"
        case .checking: return "arrow.triangle.2.circlepath"
        case .downloading: return "arrow.down.circle.fill"
        case .extracting, .installing: return "gearshape.fill"
        case .waitingForQuit: return "clock.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var settings: some View {
        HStack(spacing: 20) {
            Picker("Check every", selection: Binding(get: { u.state.checkIntervalMinutes }, set: { u.setInterval($0) })) {
                Text("15 minutes").tag(15); Text("30 minutes").tag(30); Text("1 hour").tag(60)
                Text("3 hours").tag(180); Text("6 hours").tag(360)
            }.frame(width: 220)
            Toggle("Run at login", isOn: Binding(get: { u.launchAtLogin }, set: { u.setLaunchAtLogin($0) }))
            Spacer()
            Button("Reinstall latest") { u.installLatest() }
                .disabled(u.isBusy || u.phase == .waitingForQuit)
            Button("Show log") { NSWorkspace.shared.activateFileViewerSelecting([Paths.log]) }
        }
    }

    private var historyTable: some View {
        Table(u.state.history) {
            TableColumn("Version") { Text($0.version).bold() }.width(70)
            TableColumn("Status") { r in
                Text(r.status.rawValue.capitalized)
                    .foregroundStyle(r.status == .failed ? .red : r.status == .skipped ? .secondary : .primary)
                    .help(r.error ?? "")
            }.width(90)
            TableColumn("Found") { Text(d($0.detectedAt)) }
            TableColumn("Downloaded") { Text(d($0.downloadFinishedAt)) }
            TableColumn("Installed") { Text(d($0.installedAt)) }
            TableColumn("Size") { Text(mb($0.bytes)) }.width(70)
            TableColumn("Note") { Text($0.error ?? "").foregroundStyle(.secondary).help($0.error ?? "") }
        }
    }
}
