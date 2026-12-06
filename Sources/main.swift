import AppKit
import SwiftUI
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static var window: NSWindow?
    private var statusItem: NSStatusItem!
    private var statusLine = NSMenuItem(title: "Idle", action: nil, keyEquivalent: "")
    private var installItem: NSMenuItem!
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ n: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "arrow.down.app", accessibilityDescription: "OPTCGSim Updater")

        let menu = NSMenu()
        menu.delegate = self
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())
        installItem = item("Install Update", #selector(installUpdate), "")
        installItem.isHidden = true
        menu.addItem(installItem)
        menu.addItem(item("Open Status Window…", #selector(openWindow), "o"))
        menu.addItem(item("Check for Updates Now", #selector(checkNow), "r"))
        menu.addItem(item("Launch OPTCGSim", #selector(launchSim), ""))
        menu.addItem(.separator())
        menu.addItem(item("Quit Updater", #selector(quit), "q"))
        statusItem.menu = menu

        Task { @MainActor in
            let u = Updater.shared
            u.$phase.combineLatest(u.$downloadedBytes, u.$message)
                .receive(on: RunLoop.main)
                .sink { [self] phase, _, _ in
                    self.refreshStatus()
                    self.statusItem.button?.image = NSImage(
                        systemSymbolName: phase == .downloading ? "arrow.down.circle.fill"
                            : phase == .failed ? "exclamationmark.arrow.circlepath"
                            : u.updateAvailable ? "arrow.down.app.fill" : "arrow.down.app",
                        accessibilityDescription: "OPTCGSim Updater")
                }.store(in: &cancellables)
            u.start()
        }
        if CommandLine.arguments.contains("--show") { Self.showStatusWindow() }
    }

    // Opening the app again from Finder/Spotlight while it's running shows the window.
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Self.showStatusWindow(); return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }

    func menuWillOpen(_ menu: NSMenu) { refreshStatus() }

    private func refreshStatus() {
        MainActor.assumeIsolated {
            let u = Updater.shared
            var s = u.message
            if u.phase == .downloading, u.totalBytes > 0 {
                s += String(format: " %.0f%%", Double(u.downloadedBytes) / Double(u.totalBytes) * 100)
            }
            statusLine.title = "Installed: \(u.state.installedVersion ?? "?") — \(s)"
            let canInstall = u.updateAvailable && !u.isBusy && u.phase != .waitingForQuit
            installItem.isHidden = !canInstall
            installItem.title = "Install Update (\(u.state.latestRemoteVersion ?? ""))"
        }
    }

    private func item(_ t: String, _ a: Selector, _ k: String) -> NSMenuItem {
        let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.target = self; return i
    }

    @objc func openWindow() { Self.showStatusWindow() }
    @objc func installUpdate() { MainActor.assumeIsolated { Updater.shared.installLatest() } }
    @objc func checkNow() { MainActor.assumeIsolated { Updater.shared.checkNow() } }
    @objc func launchSim() { NSWorkspace.shared.open(Paths.targetApp) }
    @objc func quit() { NSApp.terminate(nil) }

    static func showStatusWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "OPTCGSim Updater"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: MainActor.assumeIsolated { StatusView() })
            w.center()
            w.setFrameAutosaveName("StatusWindow")
            window = w
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                NSApp.setActivationPolicy(.accessory)
            }
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
