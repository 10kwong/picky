import AppKit

let app = NSApplication.shared, args = CommandLine.arguments
app.setActivationPolicy(.accessory)

func argValue(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
func applySnapshotAppearance() {
    if args.contains("--dark") { app.appearance = NSAppearance(named: .darkAqua) }
    else if args.contains("--light") { app.appearance = NSAppearance(named: .aqua) }
}
func savePNG(_ view: NSView?, to path: String, label: String) -> Never {
    view?.layoutSubtreeIfNeeded()
    if let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]), (try? png.write(to: URL(fileURLWithPath: path))) != nil {
            print("\(label) \(path) \(Int(view.bounds.width))x\(Int(view.bounds.height))"); exit(0)
        }
    }
    print("\(label) failed"); exit(2)
}

if args.contains("--list-browsers") {
    let prefs = BrowserPreferences(); prefs.reconcile(with: AppDelegate.installedBrowserModels())
    prefs.enabledBrowsers.forEach { print("\($0.name)\t\($0.id)") }; exit(0)
}
if let raw = argValue("--transform-test") {
    guard let url = URL(string: raw) else { print("invalid URL"); exit(2) }
    print(LinkHygiene.transform(url).absoluteString); exit(0)
}
if let i = args.firstIndex(of: "--rules-test"), i + 2 < args.count {
    guard let url = URL(string: args[i + 1]) else { print("invalid URL"); exit(2) }
    let source = args[i + 2] == "-" ? nil : args[i + 2], store = RuleStore(), clean = LinkHygiene.transform(url)
    if let rule = store.match(clean, source: source), store.browserURL(for: clean, source: source) != nil { print(appName(forBundleID: rule.browserID)) }
    else { print("picker") }
    exit(0)
}
if let id = argValue("--private-test") {
    let url = URL(string: "https://example.com/a?q=%22x%22&y='1'")!
    let cmd: (String, [String])
    switch privateMode(for: id) {
    case .safariScript?: cmd = ("/usr/bin/osascript", safariPrivateArguments(for: [url]))
    case .flag(let flag)?:
        let exec = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).flatMap { Bundle(url: $0)?.executableURL?.path } ?? "(\(id) not installed)"
        cmd = (exec, [flag, url.absoluteString])
    case nil: print("unsupported"); exit(1)
    }
    print("executable\t\(cmd.0)"); cmd.1.forEach { print("arg\t\($0)") }; exit(0)
}
if args.contains("--private-flag-test") {
    let delegate = AppDelegate(scansSynchronously: true)
    delegate.application(app, open: [URL(string: "about:blank")!])
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    guard let panel = delegate.picker, let sheet = delegate.sheet, panel.isVisible else { print("FAIL: picker did not appear"); exit(2) }
    func post(_ flags: NSEvent.ModifierFlags) {
        panel.sendEvent(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)!)
    }
    let frame = panel.frame
    post(.command)
    let held = sheet.isPrivate && !sheet.privateCapsule.isHidden && sheet.privateCapsule.frame.width > 0
        && sheet.openHint.stringValue.contains("Private") && sheet.rows.allSatisfy(\.privateMode)
    post([])
    let released = !sheet.isPrivate && sheet.privateCapsule.isHidden && !sheet.openHint.stringValue.contains("Private") && !sheet.rows.contains(where: \.privateMode)
    let stable = panel.frame == frame
    print("⌘ down: capsule, hint, keycaps \(held ? "on" : "WRONG"); ⌘ up: \(released ? "off" : "WRONG"); panel frame \(stable ? "unchanged" : "CHANGED"); \(sheet.rows.count) rows")
    exit(held && released && stable ? 0 : 1)
}
if let path = argValue("--settings-snapshot") ?? argValue("--rules-snapshot") {
    applySnapshotAppearance()
    let prefs = BrowserPreferences(); prefs.reconcile(with: AppDelegate.installedBrowserModels())
    let isRules = argValue("--rules-snapshot") != nil
    let win = isRules ? makeRulesWindow(rules: RuleStore(), preferences: prefs, rememberFrame: false) : makeSettingsWindow(preferences: prefs, rememberFrame: false)
    savePNG(win.contentView, to: path, label: isRules ? "rules snapshot" : "settings snapshot")
}
if let path = argValue("--snapshot") {
    renderWithoutGlass = true; applySnapshotAppearance()
    let delegate = AppDelegate(scansSynchronously: true)
    let sample = args.contains("--batch")
        ? [URL(string: "https://developer.apple.com/documentation/appkit")!, URL(string: "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/")!]
        : [URL(string: "https://developer.apple.com/documentation/appkit/nswindow?language=objc")!]
    delegate.application(app, open: sample); RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    if let sheet = delegate.sheet {
        if args.contains("--private") { sheet.setModifiers(privateOn: true, alwaysOpenOn: false) }
        if args.contains("--always-open") { sheet.setModifiers(privateOn: false, alwaysOpenOn: true) }
        savePNG(sheet.contentHost, to: path, label: "snapshot")
    }
    print("snapshot failed"); exit(2)
}
if args.contains("--bench-present") {
    let delegate = AppDelegate(), urls = [URL(string: "about:blank")!]
    print("Cache warm at start: \(delegate.cacheWasWarmAtStart)")
    app.delegate = delegate; app.finishLaunching()
    func waitFor(_ ok: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(5)
        while !ok() && Date() < end { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.001)) }
        return ok()
    }
    var times: [Double] = []
    for _ in 0..<20 {
        let t0 = ProcessInfo.processInfo.systemUptime
        delegate.application(app, open: urls)
        guard waitFor({ delegate.picker?.isVisible == true }), let panel = delegate.picker else { print("Picker did not appear"); exit(2) }
        times.append((ProcessInfo.processInfo.systemUptime - t0) * 1000); delegate.cancelPicker(from: panel)
        guard waitFor({ !panel.isVisible && delegate.picker == nil }) else { print("Picker did not dismiss"); exit(2) }
    }
    print(String(format: "Cold %.2f ms (1); warm mean %.2f ms (19); overall mean %.2f ms (20)", times[0], times.dropFirst().reduce(0, +) / 19, times.reduce(0, +) / 20))
    exit(0)
}

let delegate = AppDelegate(); app.delegate = delegate; app.run()
