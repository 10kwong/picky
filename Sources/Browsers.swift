import AppKit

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
