import AppKit
import SwiftUI

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if CommandLine.arguments.contains("--list-browsers") {
    let preferences = BrowserPreferences()
    preferences.reconcile(with: AppDelegate.installedBrowserModels())
    for browser in preferences.enabledBrowsers {
        print("\(browser.name)\t\(browser.id)")
    }
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--transform-test"), i + 1 < CommandLine.arguments.count {
    guard let url = URL(string: CommandLine.arguments[i + 1]) else { print("invalid URL"); exit(2) }
    print(LinkHygiene.transform(url).absoluteString)
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--rules-test"), i + 2 < CommandLine.arguments.count {
    guard let url = URL(string: CommandLine.arguments[i + 1]) else { print("invalid URL"); exit(2) }
    let source = CommandLine.arguments[i + 2] == "-" ? nil : CommandLine.arguments[i + 2]
    let store = RuleStore()
    let transformed = LinkHygiene.transform(url)
    // Same resolution as URL arrival: a rule whose browser is not installed falls back to the picker.
    if let rule = store.match(transformed, source: source), store.browserURL(for: transformed, source: source) != nil {
        print(appName(forBundleID: rule.browserID))
    } else {
        print("picker")
    }
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--private-test"), i + 1 < CommandLine.arguments.count {
    // Print how a private window would open, one `executable`/`arg` line each, without launching.
    let id = CommandLine.arguments[i + 1]
    let url = URL(string: "https://example.com/a?q=%22x%22&y='1'")!
    let command: (executable: String, arguments: [String])
    switch privateMode(for: id) {
    case .safariScript?:
        command = ("/usr/bin/osascript", safariPrivateArguments(for: url))
    case .flag(let flag)?:
        let executable = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            .flatMap { Bundle(url: $0)?.executableURL?.path } ?? "(\(id) not installed)"
        command = (executable, privateArguments(flag, for: url))
    case nil:
        print("unsupported")
        exit(1)
    }
    print("executable\t\(command.executable)")
    command.arguments.forEach { print("arg\t\($0)") }
    exit(0)
}
if CommandLine.arguments.contains("--private-flag-test") {
    // Present a real picker, post ⌘ down/up flagsChanged events to it, and check the live private state.
    let delegate = AppDelegate(scansSynchronously: true)
    delegate.application(app, open: [URL(string: "about:blank")!])
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    guard let panel = delegate.picker, let sheet = delegate.sheet, panel.isVisible else {
        print("FAIL: picker did not appear")
        exit(2)
    }
    func post(_ flags: NSEvent.ModifierFlags) {
        panel.sendEvent(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: panel.windowNumber, context: nil, characters: "",
                                         charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)!)
    }
    let frame = panel.frame
    post(.command)
    let held = sheet.isPrivate && !sheet.privateCapsule.isHidden && sheet.privateCapsule.frame.width > 0
        && sheet.openHint.stringValue.contains("Private") && sheet.rows.allSatisfy(\.privateMode)
    post([])
    let released = !sheet.isPrivate && sheet.privateCapsule.isHidden
        && !sheet.openHint.stringValue.contains("Private") && !sheet.rows.contains(where: \.privateMode)
    let stable = panel.frame == frame
    print("⌘ down: capsule, hint, keycaps \(held ? "on" : "WRONG"); ⌘ up: \(released ? "off" : "WRONG"); "
          + "panel frame \(stable ? "unchanged" : "CHANGED"); \(sheet.rows.count) rows")
    exit(held && released && stable ? 0 : 1)
}
if let i = CommandLine.arguments.firstIndex(of: "--settings-snapshot"),
   i + 1 < CommandLine.arguments.count {
    let path = CommandLine.arguments[i + 1]
    if CommandLine.arguments.contains("--dark") {
        app.appearance = NSAppearance(named: .darkAqua)
    } else if CommandLine.arguments.contains("--light") {
        app.appearance = NSAppearance(named: .aqua)
    }
    let preferences = BrowserPreferences()
    preferences.reconcile(with: AppDelegate.installedBrowserModels())
    let window = makeSettingsWindow(preferences: preferences, rememberFrame: false)
    if let view = window.contentView {
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]),
               (try? png.write(to: URL(fileURLWithPath: path))) != nil {
                print("settings snapshot \(path) \(Int(view.bounds.width))x\(Int(view.bounds.height))")
                exit(0)
            }
        }
    }
    print("settings snapshot failed")
    exit(2)
}
if let i = CommandLine.arguments.firstIndex(of: "--rules-snapshot"),
   i + 1 < CommandLine.arguments.count {
    let path = CommandLine.arguments[i + 1]
    if CommandLine.arguments.contains("--dark") {
        app.appearance = NSAppearance(named: .darkAqua)
    } else if CommandLine.arguments.contains("--light") {
        app.appearance = NSAppearance(named: .aqua)
    }
    let preferences = BrowserPreferences()
    preferences.reconcile(with: AppDelegate.installedBrowserModels())
    let store = RuleStore()
    let window = makeRulesWindow(rules: store, preferences: preferences, rememberFrame: false)
    if let view = window.contentView {
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]),
               (try? png.write(to: URL(fileURLWithPath: path))) != nil {
                print("rules snapshot \(path) \(Int(view.bounds.width))x\(Int(view.bounds.height))")
                exit(0)
            }
        }
    }
    print("rules snapshot failed")
    exit(2)
}
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"),
   i + 1 < CommandLine.arguments.count {
    // Test hook: render the picker to PNG without screen-recording permission.
    renderWithoutGlass = true
    let delegate = AppDelegate(scansSynchronously: true)
    let path = CommandLine.arguments[i + 1]
    var sample = [URL(string: "https://developer.apple.com/documentation/appkit/nswindow?language=objc")!]
    if CommandLine.arguments.contains("--batch") {
        sample = [URL(string: "https://developer.apple.com/documentation/appkit")!,
                  URL(string: "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/")!]
    }
    if CommandLine.arguments.contains("--dark") {
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    } else if CommandLine.arguments.contains("--light") {
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
    }
    delegate.application(NSApplication.shared, open: sample)
    RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    if let sheet = delegate.picker?.contentView as? CommandSheet {
        if CommandLine.arguments.contains("--private") { sheet.setPrivate(true) }
        if CommandLine.arguments.contains("--always-open") {
            sheet.setModifiers(privateOn: false, alwaysOpenOn: true)
        }
        let view = sheet.contentHost
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: path))
            print("snapshot \(path) \(Int(view.bounds.width))x\(Int(view.bounds.height))")
            exit(0)
        }
    }
    print("snapshot failed")
    exit(2)
}

if CommandLine.arguments.contains("--bench-present") {
    let delegate = AppDelegate()
    let urls = [URL(string: "about:blank")!]
    print("Cache warm at start: \(delegate.cacheWasWarmAtStart)")
    app.delegate = delegate
    app.finishLaunching()

    // Time URL delivery through order-in, including discovery on the first open.
    func waitFor(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.001))
        }
        return condition()
    }

    var timings: [Double] = []
    for _ in 0..<20 {
        let start = ProcessInfo.processInfo.systemUptime
        delegate.application(app, open: urls)
        guard waitFor({ delegate.picker?.isVisible == true }), let panel = delegate.picker else {
            print("Picker did not appear")
            exit(2)
        }
        timings.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        delegate.cancelPicker(from: panel)
        guard waitFor({ !panel.isVisible && delegate.picker == nil }) else {
            print("Picker did not dismiss")
            exit(2)
        }
    }
    print(String(format: "Cold %.2f ms (1); warm mean %.2f ms (19); overall mean %.2f ms (20)",
                 timings[0], timings.dropFirst().reduce(0, +) / 19, timings.reduce(0, +) / 20))
    exit(0)
}

let delegate = AppDelegate()
app.delegate = delegate
app.run()

