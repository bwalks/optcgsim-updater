// Test runner: built by test.sh together with Sources/ (minus Sources/main.swift).
// Each test prints PASS/FAIL; the process exits non-zero if any test fails.
import Foundation

var failures = 0
func check(_ cond: @autoclosure () -> Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if cond() { print("PASS  \(name)") } else { failures += 1; print("FAIL  \(name) \(detail())") }
}

let fm = FileManager.default
let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OPTCG_TEST_ROOT"]!, isDirectory: true)

@discardableResult
func sh(_ args: String...) -> (Int32, String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: args[0]); p.arguments = Array(args.dropFirst())
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    try! p.run()
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit(); return (p.terminationStatus, out)
}

// Same steps as the OPEN_ME_FIRST.applescript shipped in the sim's 1.45b–1.46b Mac zips,
// including its unquoted `chmod` paths (the cause of the 1.46a/1.46b install failures).
let setupScript = """
set scriptPath to (path to me as text)
set scriptDirectory to POSIX path of scriptPath
set scriptDirectory to do shell script "dirname " & quoted form of scriptDirectory
set filePath to scriptDirectory & "/OPTCGSim.app"
do shell script "xattr -c " & quoted form of filePath
do shell script "xattr -r -d com.apple.quarantine " & quoted form of filePath
set bountyPath to scriptDirectory & "/OPTCGSim.app/Contents/Resources/Data/StreamingAssets/OPBounty/mac/OPBounty.app"
do shell script "xattr -c " & quoted form of bountyPath
do shell script "xattr -r -d com.apple.quarantine " & quoted form of bountyPath
do shell script "bash -c " & quoted form of ("chmod +x " & filePath & "/Contents/MacOS/*")
do shell script "bash -c " & quoted form of ("chmod +x " & bountyPath & "/Contents/MacOS/*")
"""

/// Builds a zip laid out like the real download: <version>_Mac/{OPEN_ME_FIRST.applescript, OPTCGSim.app}.
func makeFakeSimZip(version: String) -> URL {
    let src = root.appendingPathComponent("zipsrc-\(version)")
    let top = src.appendingPathComponent("\(version)_Mac")
    let exe = top.appendingPathComponent("OPTCGSim.app/Contents/MacOS/OPTCGSim")
    let bounty = top.appendingPathComponent("OPTCGSim.app/Contents/Resources/Data/StreamingAssets/OPBounty/mac/OPBounty.app/Contents/MacOS/OPBounty")
    for f in [exe, bounty] {
        try! fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! "#!/bin/sh\necho \(version)\n".write(to: f, atomically: true, encoding: .utf8)
        try! fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.path)   // not executable yet
    }
    try! setupScript.write(to: top.appendingPathComponent("OPEN_ME_FIRST.applescript"), atomically: true, encoding: .utf8)
    let zip = root.appendingPathComponent("\(version)_Mac.zip")
    sh("/usr/bin/ditto", "-c", "-k", "--keepParent", top.path, zip.path)
    return zip
}

func isExecutable(_ u: URL) -> Bool { fm.isExecutableFile(atPath: u.path) }

// MARK: unzip folder

do {
    let spaced = URL(fileURLWithPath: "/Users/x/Library/Application Support/Caches", isDirectory: true)
    let plain = URL(fileURLWithPath: "/Users/x/Library/Caches", isDirectory: true)
    let tmp = URL(fileURLWithPath: "/var/folders/ab/T", isDirectory: true)
    check(Paths.stagingBase(caches: plain, temp: tmp).path == "/Users/x/Library/Caches/OPTCGSimUpdater/staging",
          "unzip folder: uses Caches when its path has no spaces")
    check(Paths.stagingBase(caches: spaced, temp: tmp).path == "/var/folders/ab/T/OPTCGSimUpdater-staging",
          "unzip folder: falls back to the temp folder when Caches has a space")
    check(Paths.stagingBase(caches: spaced, temp: URL(fileURLWithPath: "/tmp/a b")).path == "/private/tmp/OPTCGSimUpdater-staging",
          "unzip folder: falls back to /private/tmp when both have spaces")
    check(!Paths.staging.path.contains(" "), "unzip folder: real path has no spaces", Paths.staging.path)
}

// MARK: regression — the sim's setup script in a folder with a space

do {
    // Confirms the cause: the shipped script fails when run from a path with a space.
    let zip = makeFakeSimZip(version: "9.98a")
    let bad = root.appendingPathComponent("Application Support/staging")
    try! fm.createDirectory(at: bad, withIntermediateDirectories: true)
    sh("/usr/bin/ditto", "-x", "-k", zip.path, bad.path)
    let (code, out) = sh("/usr/bin/osascript", bad.appendingPathComponent("9.98a_Mac/OPEN_ME_FIRST.applescript").path)
    check(code != 0 && out.contains("No such file or directory"),
          "cause confirmed: setup script fails in a folder with a space", "exit \(code): \(out)")
}

do {
    // The real install step, with the updater's own folder containing a space (like Application Support).
    let zip = makeFakeSimZip(version: "9.99a")
    do {
        let appDir = try Installer.extractAndPrepare(zip: zip, version: "9.99a")
        let app = appDir.appendingPathComponent("OPTCGSim.app")
        check(!appDir.path.contains(" "), "install: unzips into a folder without spaces", appDir.path)
        check(isExecutable(app.appendingPathComponent("Contents/MacOS/OPTCGSim")),
              "install: setup script made the sim executable")
        check(isExecutable(app.appendingPathComponent("Contents/Resources/Data/StreamingAssets/OPBounty/mac/OPBounty.app/Contents/MacOS/OPBounty")),
              "install: setup script made OPBounty executable")
        let (_, attrs) = sh("/usr/bin/xattr", "-r", app.path)
        check(!attrs.contains("com.apple.quarantine"), "install: no quarantine flag left")

        // Swap into a fake Applications folder that also has a space in its path.
        let target = root.appendingPathComponent("My Apps/OPTCGSim.app")
        try fm.createDirectory(at: target.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        UserDefaults.standard.set(target.path, forKey: "TargetAppPath")
        try Installer.replaceApp(from: appDir, previousVersion: "9.98z")
        check(isExecutable(target.appendingPathComponent("Contents/MacOS/OPTCGSim")), "install: new app is in place")
        check(fm.fileExists(atPath: Paths.backups.appendingPathComponent("OPTCGSim-9.98z.app").path), "install: old app backed up")
        Installer.cleanup(zip: zip, version: "9.99a")
        check(!fm.fileExists(atPath: Paths.staging.appendingPathComponent("9.99a").path), "install: unzip folder cleaned up")
    } catch {
        check(false, "install: extract and prepare succeeds", "\(error.localizedDescription)")
    }
}

// MARK: history rows

do {
    let t = Date(timeIntervalSince1970: 0)
    var h: [VersionRecord] = []
    History.markAvailable(&h, version: "1.46a", now: t)
    History.markAvailable(&h, version: "1.46a", now: t)
    check(h.count == 1 && h[0].status == .available, "history: one Available row per version")

    var i = History.beginInstall(&h, version: "1.46a", bytes: 10, now: t)
    check(h.count == 1 && i == 0 && h[0].status == .downloading, "history: install reuses the Available row")

    h[i].status = .failed; h[i].error = "boom"
    History.markAvailable(&h, version: "1.46a", now: t)
    check(h.count == 1 && h[0].status == .failed, "history: a later check doesn't add a second row after a failure")

    i = History.beginInstall(&h, version: "1.46a", bytes: 10, now: t)
    check(h.count == 1 && h[i].status == .downloading && h[i].error == nil, "history: retry reuses the Failed row")
    h[i].status = .failed

    History.markAvailable(&h, version: "1.46b", now: t)
    check(h.count == 2 && h[0].version == "1.46b" && h[0].status == .available, "history: newer version gets its own row")
    check(h[1].status == .failed, "history: a failed older version stays Failed, not Skipped")

    var h2: [VersionRecord] = []
    History.markAvailable(&h2, version: "1.46a", now: t)
    History.markAvailable(&h2, version: "1.46b", now: t)
    check(h2.first { $0.version == "1.46a" }?.status == .skipped, "history: never-installed older version becomes Skipped")
}

// MARK: version comparison

MainActor.assumeIsolated {
    check(Updater.isNewer("1.10.0", than: "1.9.2"), "versions: 1.10.0 is newer than 1.9.2")
    check(!Updater.isNewer("1.2.0", than: "1.2.0"), "versions: same version is not newer")
    check(Updater.isNewer("1.2.1", than: "1.2"), "versions: 1.2.1 is newer than 1.2")
}

print(failures == 0 ? "\nAll tests passed" : "\n\(failures) test(s) failed")
exit(failures == 0 ? 0 : 1)
