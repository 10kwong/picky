import AppKit

enum BrowserProfile: Codable, Equatable, Hashable {
    case chromium(directory: String, displayName: String), firefox(name: String)
    var displayName: String { switch self { case .chromium(_, let n), .firefox(let n): return n } }
}
struct Browser: Codable, Identifiable, Equatable {
    let id: String, bundleID: String, url: URL, name: String
    var profile: BrowserProfile?, isNonBrowser: Bool
    init(id: String, bundleID: String? = nil, url: URL, name: String, profile: BrowserProfile? = nil, isNonBrowser: Bool = false) {
        self.id = id; self.bundleID = bundleID ?? Rule.baseBundleID(for: id); self.url = url; self.name = name; self.profile = profile; self.isNonBrowser = isNonBrowser
    }
    var badgeLabel: String? { profile?.displayName }
    var baseDisplayName: String { badgeLabel.flatMap { name.hasSuffix(" · \($0)") ? String(name.dropLast($0.count + 3)) : nil } ?? name }
}
struct SafariPrivateError: Error {
    static let message = "Safari needs Accessibility permission for private windows — choose another browser."
    let detail: String
}

func discoverProfiles(for bundleID: String, appURL: URL, appName: String) -> [Browser] {
    let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    func isDir(_ u: URL) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue }
    func make(_ key: String, _ p: BrowserProfile) -> Browser { Browser(id: "\(bundleID)#\(key)", bundleID: bundleID, url: appURL, name: "\(appName) · \(p.displayName)", profile: p) }
    let chromiumPaths = [
        "com.google.Chrome": "Google/Chrome", "com.google.Chrome.beta": "Google/Chrome Beta", "com.google.Chrome.canary": "Google/Chrome Canary",
        "com.brave.Browser": "BraveSoftware/Brave-Browser", "com.microsoft.edgemac": "Microsoft Edge", "com.vivaldi.Vivaldi": "Vivaldi",
        "org.chromium.Chromium": "Chromium", "company.thebrowser.Browser": "Arc/User Data"
    ]
    if let path = chromiumPaths[bundleID] {
        let root = support.appendingPathComponent(path)
        guard let data = try? Data(contentsOf: root.appendingPathComponent("Local State")),
              let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let cache = (state["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]] else { return [] }
        let keys = cache.keys.filter { !["System Profile", "Guest Profile", ".", ".."].contains($0) && !$0.contains("/") && isDir(root.appendingPathComponent($0)) }
            .sorted { $0 == "Default" || ($1 != "Default" && $0.localizedStandardCompare($1) == .orderedAscending) }
        guard keys.count >= 2 || (keys.count == 1 && cache[keys[0]]?["is_using_default_name"] as? Bool == false) else { return [] }
        return keys.map { key in
            let info = cache[key] ?? [:]
            func text(_ k: String) -> String? { (info[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
            let account = info["is_using_default_name"] as? Bool == true ? text("gaia_name") ?? text("user_name") : nil
            return make(key, .chromium(directory: key, displayName: account ?? text("name") ?? key))
        }
    }
    let firefoxPaths = ["org.mozilla.firefox": "Firefox", "net.librewolf.librebrowser": "LibreWolf", "net.waterfox.waterfox": "Waterfox", "app.zen-browser.zen": "zen"]
    guard let path = firefoxPaths[bundleID], let ini = try? String(contentsOf: support.appendingPathComponent(path + "/profiles.ini"), encoding: .utf8) else { return [] }
    let root = support.appendingPathComponent(path)
    let profiles = ini.components(separatedBy: "[").dropFirst().compactMap { section -> Browser? in
        guard section.hasPrefix("Profile"), let end = section.firstIndex(of: "]") else { return nil }
        var info: [String: String] = [:]
        for raw in section[section.index(after: end)...].components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.hasPrefix(";"), !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            info[line[..<eq].trimmingCharacters(in: .whitespaces)] = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        }
        guard let name = info["Name"]?.nilIfEmpty, let p = info["Path"]?.nilIfEmpty else { return nil }
        let rel = info["IsRelative"].map { $0 == "1" } ?? !p.hasPrefix("/")
        return isDir(rel ? root.appendingPathComponent(p) : URL(fileURLWithPath: p)) ? make(name, .firefox(name: name)) : nil
    }
    return profiles.count >= 2 ? profiles : []
}
private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }

enum PrivateMode: Equatable { case flag(String), safariScript }
func privateMode(for bundleID: String) -> PrivateMode? {
    if bundleID == "com.apple.Safari" { return .safariScript }
    let groups = [
        ("--incognito", ["com.google.Chrome", "com.brave.Browser", "org.chromium.Chromium", "com.vivaldi.Vivaldi", "company.thebrowser.Browser", "com.kagi.kagimacOS"]),
        ("--inprivate", ["com.microsoft.edgemac"]), ("--private", ["com.operasoftware.Opera"]),
        ("-private-window", ["org.mozilla.firefox", "app.zen-browser.zen", "net.librewolf.librebrowser", "net.waterfox.waterfox", "org.mozilla.floorp", "net.mullvad.mullvadbrowser", "org.torproject.torbrowser"])
    ]
    return groups.first { g in g.1.contains { bundleID.hasPrefix($0) } }.map { .flag($0.0) }
}

let safariPrivateScript = """
on run argv
tell application "Safari" to activate
delay 0.3
tell application "System Events" to tell process "Safari"
set startCount to count of windows
set clicked to false
repeat with mb in menu bar items of menu bar 1
if (name of mb) is in {"File", "檔案", "文件", "ファイル", "Fichier", "Ablage", "Archivo"} then
repeat with mi in menu items of menu 1 of mb
try
set n to name of mi
if n contains "Private" or n contains "私密" or n contains "无痕" or n contains "プライベート" or n contains "privée" or n contains "Privates" or n contains "privada" then
click mi
set clicked to true
exit repeat
end if
end try
end repeat
end if
if clicked then exit repeat
end repeat
if not clicked then error "Private Window menu item not found"
repeat 40 times
if (count of windows) > startCount then exit repeat
delay 0.05
end repeat
if (count of windows) <= startCount then error "Safari did not open a private window"
end tell
delay 0.3
tell application "Safari"
set URL of front document to item 1 of argv
if (count of argv) > 1 then
repeat with extraURL in items 2 thru -1 of argv
tell front window to make new tab with properties {URL: extraURL}
end repeat
end if
end tell
end run
""".components(separatedBy: .newlines)

func safariPrivateArguments(for urls: [URL]) -> [String] { urls.isEmpty ? [] : safariPrivateScript.flatMap { ["-e", $0] } + urls.map(\.absoluteString) }

func launchBrowser(_ browser: Browser, urls: [URL], privately: Bool, activates: Bool = true, completion: @escaping (Error?) -> Void) {
    guard urls.allSatisfy({ $0.scheme != nil }) else { return completion(URLError(.badURL)) }
    guard !urls.isEmpty else { return completion(nil) }
    if !privately && browser.profile == nil {
        let cfg = NSWorkspace.OpenConfiguration(); cfg.allowsRunningApplicationSubstitution = false; cfg.activates = activates
        NSWorkspace.shared.open(urls, withApplicationAt: browser.url, configuration: cfg) { _, e in completion(e) }; return
    }
    let safari = privately && privateMode(for: browser.bundleID) == .safariScript
    var args: [String] = []
    if case .chromium(let dir, _) = browser.profile { args = ["--profile-directory=\(dir)"] }
    else if case .firefox(let name) = browser.profile { args = ["-P", name] }
    if privately && !safari {
        guard case .flag(let flag) = privateMode(for: browser.bundleID) else {
            return completion(NSError(domain: "Picky.BrowserLaunch", code: 1, userInfo: [NSLocalizedDescriptionKey: "This browser does not support private windows."]))
        }
        args.append(flag)
    }
    args = safari ? safariPrivateArguments(for: urls) : args + urls.map(\.absoluteString)
    DispatchQueue.global(qos: .userInitiated).async {
        guard let exec = safari ? URL(fileURLWithPath: "/usr/bin/osascript") : Bundle(url: browser.url)?.executableURL else { return completion(CocoaError(.fileNoSuchFile)) }
        func run(_ argv: [String]) throws -> Error? {
            let p = Process(), done = DispatchSemaphore(value: 0), err = Pipe()
            p.executableURL = exec; p.arguments = argv; p.terminationHandler = { _ in done.signal() }
            if safari { p.standardError = err }
            try p.run()
            if safari {
                let detail = err.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
                return p.terminationStatus == 0 && p.terminationReason == .exit ? nil : SafariPrivateError(detail: String(data: detail, encoding: .utf8) ?? "")
            }
            guard done.wait(timeout: .now() + 0.25) == .success, p.terminationStatus != 0 || p.terminationReason != .exit else { return nil }
            return NSError(domain: "Picky.BrowserLaunch", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "\(browser.baseDisplayName) could not open the links."])
        }
        do {
            var error = try run(args)
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).first
            if error != nil, case .firefox = browser.profile, app != nil { error = try run(["-no-remote"] + args) }
            if error == nil && activates && !safari, let app {
                if #available(macOS 14.0, *) { app.activate() } else { app.activate(options: .activateIgnoringOtherApps) }
            }
            completion(error)
        } catch { completion(error) }
    }
}
