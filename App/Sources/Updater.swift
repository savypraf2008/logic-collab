import AppKit
import Foundation

/// In-place updates from GitHub Releases.
///
/// Downloads the newest release zip, checks it is Logic Collab (same bundle id,
/// newer version, intact code signature), then a tiny helper waits for this app
/// to quit, swaps the new app into the *same location* and relaunches it.
/// You always have exactly one copy; there's never a second "Logic Collab 2".
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    struct Release: Equatable {
        var version: String
        var zipURL: URL
        var notes: String
        var page: URL?
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(Double)
        case installing
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastChecked: Date?
    /// Set while swapping in an update, so quitting doesn't ask questions.
    nonisolated(unsafe) static var isInstalling = false

    let bundleID = "com.logiccollab.app"
    /// Override for testing: LC_UPDATE_FEED=http://127.0.0.1:8000/latest.json
    let feed = URL(string: ProcessInfo.processInfo.environment["LC_UPDATE_FEED"]
                   ?? "https://api.github.com/repos/savypraf2008/logic-collab/releases/latest")!

    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    var available: Release? {
        if case .available(let r) = state { return r }
        return nil
    }

    private var timer: Timer?

    /// Check now and every 6 hours.
    func startAutomaticChecks() {
        guard timer == nil else { return }
        Task { await check() }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.check() }
        }
    }

    func check(userInitiated: Bool = false) async {
        switch state {
        case .downloading, .installing: return
        default: break
        }
        state = .checking
        do {
            var req = URLRequest(url: feed)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.timeoutInterval = 20
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode ?? 200 < 300 else { throw URLError(.badServerResponse) }
            let gh = try JSONDecoder().decode(GitHubRelease.self, from: data)
            lastChecked = Date()
            let version = gh.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            guard Self.isNewer(version, than: currentVersion),
                  let asset = gh.assets.first(where: { $0.name.hasSuffix(".zip") }),
                  let zip = URL(string: asset.browser_download_url) else {
                state = .upToDate
                return
            }
            let release = Release(version: version, zipURL: zip, notes: gh.body ?? "", page: gh.html_url.flatMap(URL.init))
            state = .available(release)
            if ProcessInfo.processInfo.environment["LC_AUTO_INSTALL"] != nil { await install() }
        } catch {
            state = userInitiated ? .failed("Couldn't check for updates: \(error.localizedDescription)") : .idle
        }
    }

    /// Download, verify, and replace this app in place, then relaunch.
    func install() async {
        guard let release = available else { return }
        let appURL = Bundle.main.bundleURL
        guard !appURL.path.contains("/AppTranslocation/") else {
            state = .failed("Move Logic Collab into your Applications folder first, then reopen it and update.")
            return
        }
        guard FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path) else {
            state = .failed("Can't write to \(appURL.deletingLastPathComponent().path). Move Logic Collab to Applications.")
            return
        }

        do {
            state = .downloading(0)
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("LogicCollabUpdate-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let zip = work.appendingPathComponent("update.zip")
            try await download(release.zipURL, to: zip)

            state = .installing
            let unzipped = work.appendingPathComponent("unzipped")
            try run("/usr/bin/ditto", ["-x", "-k", zip.path, unzipped.path])
            guard let newApp = Self.findApp(in: unzipped, bundleID: bundleID) else {
                throw UpdateError("The download doesn't contain Logic Collab.")
            }
            let newVersion = Bundle(url: newApp)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            guard Self.isNewer(newVersion, than: currentVersion) else {
                throw UpdateError("The download is version \(newVersion), not newer than \(currentVersion).")
            }
            try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
            // If this copy is signed with the Logic Collab certificate, the update
            // must be signed by the same certificate (rejects tampered downloads).
            if let requirement = Self.designatedRequirement(of: Bundle.main.bundleURL),
               requirement.contains("certificate") {
                try run("/usr/bin/codesign", ["--verify", "--deep", "-R=\(requirement)", newApp.path])
            }

            // Helper: wait for us to quit, swap the bundle at the same path, relaunch.
            let script = work.appendingPathComponent("swap.sh")
            try Self.swapScript.write(to: script, atomically: true, encoding: .utf8)
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), newApp.path, appURL.path, work.path]
            helper.standardOutput = FileHandle.nullDevice
            helper.standardError = FileHandle.nullDevice
            try helper.run()
            Self.isInstalling = true
            NSApp.terminate(nil)
        } catch {
            state = .failed("Update failed: \(error.localizedDescription)")
        }
    }

    // MARK: Helpers

    private static let swapScript = """
    #!/bin/sh
    # args: <pid> <new.app> <installed.app> <workdir>
    PID="$1"; NEW="$2"; DEST="$3"; WORK="$4"
    i=0
    while kill -0 "$PID" 2>/dev/null && [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done
    STAGE="$DEST.updating"; OLD="$DEST.previous"
    rm -rf "$STAGE" "$OLD"
    /usr/bin/ditto "$NEW" "$STAGE" || exit 1
    if mv "$DEST" "$OLD" && mv "$STAGE" "$DEST"; then
      rm -rf "$OLD"
    else
      [ -d "$OLD" ] && [ ! -d "$DEST" ] && mv "$OLD" "$DEST"
      rm -rf "$STAGE"
    fi
    /usr/bin/xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
    # New modification date + re-registration so Finder and the Dock fetch the
    # new icon instead of an entry cached while the old copy was being replaced.
    /usr/bin/touch "$DEST" "$DEST/Contents" "$DEST/Contents/Info.plist"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" 2>/dev/null
    sleep 0.5
    /usr/bin/open "$DEST"
    rm -rf "$WORK"
    """

    /// System download task (fast, off the main thread) with progress updates.
    private func download(_ url: URL, to dest: URL) async throws {
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let task = URLSession.shared.downloadTask(with: url) { tmp, resp, error in
                if let error { c.resume(throwing: error); return }
                guard let tmp, (resp as? HTTPURLResponse)?.statusCode ?? 200 < 300 else {
                    c.resume(throwing: URLError(.badServerResponse)); return
                }
                do {
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: tmp, to: dest)
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
            observation = task.progress.observe(\.fractionCompleted) { progress, _ in
                let f = progress.fractionCompleted
                Task { @MainActor in Updater.shared.state = .downloading(f) }
            }
            task.resume()
        }
        state = .downloading(1)
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw UpdateError("\(URL(fileURLWithPath: tool).lastPathComponent) failed (\(p.terminationStatus)).")
        }
    }

    /// e.g. identifier "com.logiccollab.app" and certificate root = H"4286…"
    static func designatedRequirement(of app: URL) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["-d", "-r-", app.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard let line = out.split(separator: "\n").first(where: { $0.hasPrefix("designated => ") }) else { return nil }
        return String(line.dropFirst("designated => ".count))
    }

    static func findApp(in dir: URL, bundleID: String) -> URL? {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        for case let url as URL in e where url.pathExtension == "app" {
            e.skipDescendants()
            if Bundle(url: url)?.bundleIdentifier == bundleID { return url }
        }
        return nil
    }

    /// "0.10.0" > "0.9.3"; missing parts count as 0.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    struct UpdateError: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable { var name: String; var browser_download_url: String }
        var tag_name: String
        var body: String?
        var html_url: String?
        var assets: [Asset]
    }
}
