import AppKit

enum BrowserProfile: Codable, Equatable, Hashable {
    case chromium(directory: String, displayName: String)
    case firefox(name: String)

    var displayName: String {
        switch self {
        case .chromium(_, let displayName): return displayName
        case .firefox(let name): return name
        }
    }

    var key: String {
        switch self {
        case .chromium(let directory, _): return directory
        case .firefox(let name): return name
        }
    }
}

struct Browser: Codable, Identifiable, Equatable {
    let id: String
    let bundleID: String
    let url: URL
    let name: String
    var profile: BrowserProfile?
    var isNonBrowser: Bool

    init(id: String, bundleID: String? = nil, url: URL, name: String,
         profile: BrowserProfile? = nil, isNonBrowser: Bool = false) {
        self.id = id
        self.bundleID = bundleID ?? (id.components(separatedBy: "#").first ?? id)
        self.url = url
        self.name = name
        self.profile = profile
        self.isNonBrowser = isNonBrowser
    }

    var badgeLabel: String? { profile?.displayName }

    var baseDisplayName: String {
        if let label = profile?.displayName {
            let suffix = " · \(label)"
            if name.hasSuffix(suffix) { return String(name.dropLast(suffix.count)) }
        }
        return name
    }
}

struct SafariPrivateError: Error {
    static let message = "Safari needs Accessibility permission for private windows — choose another browser."
    let detail: String
}

private let firefoxProfilePaths = [
    "org.mozilla.firefox": "Firefox",
    "net.librewolf.librebrowser": "LibreWolf",
    "net.waterfox.waterfox": "Waterfox",
    "app.zen-browser.zen": "zen"
]

func discoverProfiles(for bundleID: String, appURL: URL, appName: String) -> [Browser] {
    let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support", isDirectory: true)
    let chromiumPaths = [
        "com.google.Chrome": "Google/Chrome",
        "com.google.Chrome.beta": "Google/Chrome Beta",
        "com.google.Chrome.canary": "Google/Chrome Canary",
        "com.brave.Browser": "BraveSoftware/Brave-Browser",
        "com.microsoft.edgemac": "Microsoft Edge",
        "com.vivaldi.Vivaldi": "Vivaldi",
        "org.chromium.Chromium": "Chromium",
        "company.thebrowser.Browser": "Arc/User Data"
    ]
    if let path = chromiumPaths[bundleID] {
        let userData = support.appendingPathComponent(path, isDirectory: true)
        guard let data = try? Data(contentsOf: userData.appendingPathComponent("Local State")),
              let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let profile = state["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: [String: Any]] else { return [] }
        let directories = cache.keys.filter { directory in
            guard directory != "System Profile", directory != "Guest Profile",
                  directory != ".", directory != "..", !directory.contains("/") else { return false }
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: userData.appendingPathComponent(directory).path,
                                                  isDirectory: &isDirectory) && isDirectory.boolValue
        }.sorted {
            if $0 == "Default" { return true }
            if $1 == "Default" { return false }
            return $0.localizedStandardCompare($1) == .orderedAscending
        }
        guard directories.count >= 2 || (directories.count == 1
            && cache[directories[0]]?["is_using_default_name"] as? Bool == false) else { return [] }
        return directories.map { directory in
            let info = cache[directory] ?? [:]
            func text(_ key: String) -> String? {
                guard let value = info[key] as? String else { return nil }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            let accountName = text("gaia_name") ?? text("user_name")
            let displayName = (info["is_using_default_name"] as? Bool == true ? accountName : nil)
                ?? text("name") ?? directory
            return Browser(id: "\(bundleID)#\(directory)", bundleID: bundleID, url: appURL,
                           name: "\(appName) · \(displayName)",
                           profile: .chromium(directory: directory, displayName: displayName))
        }
    }
    guard let path = firefoxProfilePaths[bundleID] else { return [] }
    let root = support.appendingPathComponent(path, isDirectory: true)
    guard let contents = try? String(contentsOf: root.appendingPathComponent("profiles.ini"),
                                     encoding: .utf8) else { return [] }
    var sections: [[String: String]] = []
    var section: [String: String] = [:]
    var isProfile = false
    for line in contents.components(separatedBy: .newlines) {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("[") && line.hasSuffix("]") {
            if isProfile { sections.append(section) }
            section = [:]
            isProfile = line.hasPrefix("[Profile")
        } else if isProfile, !line.hasPrefix(";"), !line.hasPrefix("#"),
                  let separator = line.firstIndex(of: "=") {
            section[String(line[..<separator]).trimmingCharacters(in: .whitespaces)] =
                String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
        }
    }
    if isProfile { sections.append(section) }
    let profiles = sections.compactMap { info -> Browser? in
        guard let name = info["Name"], !name.isEmpty,
              let path = info["Path"], !path.isEmpty else { return nil }
        let isRelative = info["IsRelative"].map { $0 == "1" } ?? !path.hasPrefix("/")
        let profileURL = isRelative
            ? root.appendingPathComponent(path, isDirectory: true)
            : URL(fileURLWithPath: path, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: profileURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return Browser(id: "\(bundleID)#\(name)", bundleID: bundleID, url: appURL,
                       name: "\(appName) · \(name)", profile: .firefox(name: name))
    }
    return profiles.count >= 2 ? profiles : []
}

/// How a browser opens a private window: a command-line switch, or (Safari) a script.
enum PrivateMode: Equatable {
    case flag(String)
    case safariScript
}

func privateMode(for bundleID: String) -> PrivateMode? {
    if bundleID == "com.apple.Safari" { return .safariScript }
    let groups = [
        ("--incognito", [
            "com.google.Chrome", "com.brave.Browser", "org.chromium.Chromium", "com.vivaldi.Vivaldi",
            "company.thebrowser.Browser", "com.kagi.kagimacOS"
        ]),
        ("--inprivate", ["com.microsoft.edgemac"]),
        ("--private", ["com.operasoftware.Opera"]),
        ("-private-window", [
            "org.mozilla.firefox", "app.zen-browser.zen", "net.librewolf.librebrowser",
            "net.waterfox.waterfox", "org.mozilla.floorp", "net.mullvad.mullvadbrowser",
            "org.torproject.torbrowser"
        ])
    ]
    return groups.first { group in group.1.contains { bundleID.hasPrefix($0) } }.map { .flag($0.0) }
}

func privateArguments(_ flag: String, for url: URL) -> [String] {
    [flag, url.absoluteString]
}

// Safari has no private-window switch. ⌘⇧N needs Accessibility; the URL arrives as argv,
// so it is never interpolated into script text.
let safariPrivateScript = [
    "on run argv",
    "tell application \"Safari\" to activate",
    "delay 0.3",
    "tell application \"System Events\" to tell process \"Safari\"",
    "set startCount to count of windows",
    "set clicked to false",
    "repeat with mb in menu bar items of menu bar 1",
    "if (name of mb) is in {\"File\", \"檔案\", \"文件\", \"ファイル\", \"Fichier\", \"Ablage\", \"Archivo\"} then",
    "repeat with mi in menu items of menu 1 of mb",
    "try",
    "set miName to name of mi",
    "if miName contains \"Private\" or miName contains \"私密\" or miName contains \"无痕\" or miName contains \"プライベート\" or miName contains \"privée\" or miName contains \"Privates\" or miName contains \"privada\" then",
    "click mi",
    "set clicked to true",
    "exit repeat",
    "end if",
    "end try",
    "end repeat",
    "end if",
    "if clicked then exit repeat",
    "end repeat",
    "if not clicked then error \"Private Window menu item not found\"",
    "repeat 40 times",
    "if (count of windows) > startCount then exit repeat",
    "delay 0.05",
    "end repeat",
    "if (count of windows) <= startCount then error \"Safari did not open a private window\"",
    "end tell",
    "delay 0.3",
    "tell application \"Safari\" to set URL of front document to item 1 of argv",
    "end run"
]

func safariPrivateArguments(for url: URL) -> [String] {
    safariPrivateScript.flatMap { ["-e", $0] } + [url.absoluteString]
}

func safariPrivateBatchArguments(for urls: [URL]) -> [String] {
    guard let first = urls.first else { return [] }
    guard urls.count > 1 else { return safariPrivateArguments(for: first) }
    let script = Array(safariPrivateScript.dropLast(2)) + [
        "tell application \"Safari\"",
        "set URL of front document to item 1 of argv",
        "repeat with extraURL in items 2 thru -1 of argv",
        "tell front window to make new tab with properties {URL: extraURL}",
        "end repeat",
        "end tell",
        "end run"
    ]
    return script.flatMap { ["-e", $0] } + urls.map(\.absoluteString)
}

func launchBrowser(_ browser: Browser, urls: [URL], privately: Bool, activates: Bool = true,
                   completion: @escaping (Error?) -> Void) {
    guard urls.allSatisfy({ $0.scheme != nil }) else {
        completion(URLError(.badURL))
        return
    }
    guard !urls.isEmpty else { completion(nil); return }
    if !privately && browser.profile == nil {
        let config = NSWorkspace.OpenConfiguration()
        config.allowsRunningApplicationSubstitution = false
        config.activates = activates
        NSWorkspace.shared.open(urls, withApplicationAt: browser.url, configuration: config) { _, error in
            completion(error)
        }
        return
    }
    let mode = privateMode(for: browser.bundleID)
    if privately && mode == .safariScript {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = safariPrivateBatchArguments(for: urls)
            let stderr = Pipe()
            process.standardError = stderr
            do {
                try process.run()
                // Drain while the script runs so a full stderr pipe cannot block termination.
                let detail = stderr.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus != 0 || process.terminationReason != .exit {
                    completion(SafariPrivateError(detail: String(data: detail, encoding: .utf8) ?? ""))
                } else {
                    completion(nil)
                }
            } catch {
                completion(error)
            }
        }
        return
    }
    var privateFlag: String?
    if privately {
        guard case .flag(let flag) = mode else {
            completion(NSError(domain: "Picky.BrowserLaunch", code: 1,
                               userInfo: [NSLocalizedDescriptionKey: "This browser does not support private windows."]))
            return
        }
        privateFlag = flag
    }
    let profileArgs: [String]
    switch browser.profile {
    case .chromium(let directory, _): profileArgs = ["--profile-directory=\(directory)"]
    case .firefox(let name): profileArgs = ["-P", name]
    case nil: profileArgs = []
    }
    let arguments = profileArgs + (privateFlag.map { [$0] } ?? []) + urls.map(\.absoluteString)
    DispatchQueue.global(qos: .userInitiated).async {
        guard let executable = Bundle(url: browser.url)?.executableURL else {
            completion(CocoaError(.fileNoSuchFile))
            return
        }
        func run(_ arguments: [String]) throws -> Error? {
            let process = Process()
            let terminated = DispatchSemaphore(value: 0)
            process.executableURL = executable
            process.arguments = arguments
            process.terminationHandler = { _ in terminated.signal() }
            try process.run()
            if terminated.wait(timeout: .now() + 0.25) == .success,
               process.terminationStatus != 0 || process.terminationReason != .exit {
                return NSError(domain: "Picky.BrowserLaunch", code: Int(process.terminationStatus),
                               userInfo: [NSLocalizedDescriptionKey: "\(browser.baseDisplayName) could not open the links."])
            }
            return nil
        }
        do {
            var error = try run(arguments)
            if error != nil, case .firefox = browser.profile,
               !NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).isEmpty {
                error = try run(["-no-remote"] + arguments)
            }
            if error == nil && activates {
                NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID)
                    .first?.activate(options: .activateIgnoringOtherApps)
            }
            completion(error)
        } catch {
            completion(error)
        }
    }
}
