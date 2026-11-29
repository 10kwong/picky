import AppKit

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private struct PendingLink { let url: URL; let modifierFlags: NSEvent.ModifierFlags; let mouseLocation: NSPoint }

    var picker: PickerPanel?
    private var reusablePicker: PickerPanel?, settingsWindow: NSWindow?, rulesWindow: NSWindow?
    let preferences = BrowserPreferences(), rules = RuleStore()
    var browsers: [Browser] = [], openingBrowser = false, selectedIndex = 0, hoverEnabled = false
    private var pendingLinks: [PendingLink] = [], receivedLinks = false, isScanning = false, hasScanned = false
    private var hoverMouseLocation = NSPoint.zero
    private let scansSynchronously: Bool
    private(set) var cacheWasWarmAtStart = false
    var sheet: CommandSheet? { picker?.contentView as? CommandSheet }

    init(scansSynchronously: Bool = false) {
        self.scansSynchronously = scansSynchronously; super.init()
        cacheWasWarmAtStart = !scansSynchronously && preferences.loadCached()
        hasScanned = cacheWasWarmAtStart; browsers = preferences.enabledBrowsers
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        let menu = NSMenu(title: "Picky"), main = NSMenu()
        main.addItem(withTitle: "Picky", action: nil, keyEquivalent: "").submenu = menu
        for (title, action, key) in [("Settings…", #selector(showSettings), ","), ("Open Clipboard Link", #selector(openFromClipboard), "v")] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self; item.keyEquivalentModifierMask = key == "v" ? [.command, .shift] : .command
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Picky", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        reusablePicker = reusablePicker ?? makePicker()
        (reusablePicker?.contentView as? CommandSheet)?.updateBrowsers(browsers)
        if !scansSynchronously { scanBrowsers(qos: .utility) }
    }

    private func scanBrowsers(qos: DispatchQoS.QoSClass) {
        guard !isScanning else { return }; isScanning = true
        let finish: ([Browser]) -> Void = { [weak self] models in
            guard let self else { return }
            self.isScanning = false; self.preferences.reconcile(with: models); self.hasScanned = true
            if self.picker == nil {
                self.browsers = self.preferences.enabledBrowsers
                (self.reusablePicker?.contentView as? CommandSheet)?.updateBrowsers(self.browsers)
            }
            self.presentPendingPicker()
        }
        if scansSynchronously { finish(Self.installedBrowserModels()) }
        else { DispatchQueue.global(qos: qos).async { let m = Self.installedBrowserModels(); DispatchQueue.main.async { finish(m) } } }
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        DispatchQueue.main.async { [weak self] in if let self, self.pendingLinks.isEmpty, !self.receivedLinks { self.showSettings() } }
        return true
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showSettings(); return false }

    @objc private func showSettings() {
        preferences.reconcile(with: Self.installedBrowserModels()); browsers = preferences.enabledBrowsers; hasScanned = true
        if picker == nil { (reusablePicker?.contentView as? CommandSheet)?.updateBrowsers(browsers) }
        settingsWindow = settingsWindow ?? makeSettingsWindow(preferences: preferences, openRules: { [weak self] in self?.showRules() }, openClipboard: { [weak self] in self?.openFromClipboard() })
        activate(); settingsWindow?.makeKeyAndOrderFront(nil)
        if !NSApp.isActive { settingsWindow?.orderFrontRegardless() }
    }
    private func showRules() { rulesWindow = rulesWindow ?? makeRulesWindow(rules: rules, preferences: preferences); activate(); rulesWindow?.makeKeyAndOrderFront(nil) }

    private nonisolated static func applicationURLs(in root: URL, visited: inout Set<String>) -> [URL] {
        func inBundle(_ u: URL) -> Bool { u.pathComponents.contains { $0.lowercased().hasSuffix(".app") } }
        var apps: [URL] = [], dirs = [root]
        while let dir = dirs.popLast() {
            let target = dir.resolvingSymlinksInPath()
            guard !inBundle(target), visited.insert(target.path).inserted,
                  let v = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]), v.isDirectory == true, v.isPackage != true,
                  let entries = FileManager.default.enumerator(at: target, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsPackageDescendants]) else { continue }
            for case let url as URL in entries {
                if url.pathExtension.lowercased() == "app" {
                    entries.skipDescendants()
                    if !inBundle(url.resolvingSymlinksInPath().deletingLastPathComponent()) { apps.append(url) }
                } else if let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                    if rv.isSymbolicLink == true { dirs.append(url) }
                    else if rv.isDirectory == true, !visited.insert(url.resolvingSymlinksInPath().path).inserted { entries.skipDescendants() }
                }
            }
        }
        return apps
    }

    nonisolated static func installedBrowserModels() -> [Browser] {
        var seen = Set<String>(), visited = Set<String>(), found: [Browser] = []
        let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        func list(_ d: [String: Any], _ k: String) -> [String] { d[k] as? [String] ?? [] }
        func isWeb(_ s: String) -> Bool { ["http", "https"].contains(s.lowercased()) }
        for url in roots.flatMap({ applicationURLs(in: URL(fileURLWithPath: $0), visited: &visited) }) {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, id != Bundle.main.bundleIdentifier, !seen.contains(id),
                  let types = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] else { continue }
            let web = types.contains { ($0["CFBundleTypeRole"] as? String ?? "Viewer").lowercased() == "viewer" && list($0, "CFBundleURLSchemes").contains(where: isWeb) }
            let docs = bundle.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
            let html = docs.filter { list($0, "LSItemContentTypes").contains("public.html") || list($0, "CFBundleTypeExtensions").contains("html") || list($0, "CFBundleTypeMIMETypes").contains("text/html") }
            guard web, !html.isEmpty, let exec = bundle.infoDictionary?["CFBundleExecutable"] as? String, !exec.isEmpty, !exec.contains("/") else { continue }
            let execPath = url.appendingPathComponent("Contents/MacOS/" + exec).path
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: execPath, isDirectory: &isDir), !isDir.boolValue, FileManager.default.isExecutableFile(atPath: execPath) else { continue }
            let cat = (bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String ?? "").lowercased()
            let editor = html.allSatisfy { ($0["LSHandlerRank"] as? String)?.lowercased() == "alternate" }
                && types.contains { ($0["CFBundleTypeRole"] as? String)?.lowercased() == "editor" && list($0, "CFBundleURLSchemes").contains { !isWeb($0) } }
            let nonBrowser = editor || ["developer-tools", "graphics-design", "video", "music", "games", "photography"].contains { cat == "public.app-category." + $0 }
            seen.insert(id)
            let name = bundleDisplayName(url, bundle: bundle)
            found.append(Browser(id: id, bundleID: id, url: url, name: name, isNonBrowser: nonBrowser))
            if !nonBrowser { found += discoverProfiles(for: id, appURL: url, appName: name) }
        }
        return found.sorted { let c = $0.name.localizedCaseInsensitiveCompare($1.name); return c == .orderedSame ? $0.url.path < $1.url.path : c == .orderedAscending }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }; receivedLinks = true
        let flags = NSEvent.modifierFlags, mouse = NSEvent.mouseLocation, source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        var forPicker: [URL] = [], routed: [(browser: Browser, urls: [URL])] = []
        for url in urls.map({ LinkHygiene.transform($0) }) {
            if !flags.contains(.command), let matched = rules.match(url, source: source),
               let browser = preferences.browser(for: matched.browserID)
                ?? rules.browserURL(for: url, source: source).map({ Browser(id: matched.browserID, url: $0, name: appName(forBundleID: matched.browserID)) }) {
                if let i = routed.firstIndex(where: { $0.browser.id == browser.id }) { routed[i].urls.append(url) } else { routed.append((browser, [url])) }
            } else { forPicker.append(url) }
        }
        for route in routed {
            launchBrowser(route.browser, urls: route.urls, privately: false) { error in
                if error != nil { DispatchQueue.main.async { [weak self] in self?.enqueueForPicker(route.urls, flags: flags, mouse: mouse) } }
            }
        }
        enqueueForPicker(forPicker, flags: flags, mouse: mouse)
    }

    private static func extractWebURLs(from pasteboard: NSPasteboard) -> [URL] {
        var seen = Set<URL>()
        if let objs = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] {
            let urls = objs.filter { $0.isWeb && seen.insert($0).inserted }; if !urls.isEmpty { return urls }
        }
        guard let text = pasteboard.string(forType: .string) else { return [] }
        let trim = CharacterSet(charactersIn: "<>\"'()[]")
        return text.split(whereSeparator: \.isWhitespace).compactMap { URL(string: String($0).trimmingCharacters(in: trim)).flatMap { $0.isWeb && seen.insert($0).inserted ? $0 : nil } }
    }
    @objc func openFromClipboard() {
        let urls = Self.extractWebURLs(from: .general); guard !urls.isEmpty else { NSSound.beep(); return }; application(NSApp, open: urls)
    }
    @objc func openWithPicky(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = Self.extractWebURLs(from: pboard)
        guard !urls.isEmpty else { error.pointee = "No http or https URL found." as NSString; return }
        DispatchQueue.main.async { [weak self] in self?.application(NSApp, open: urls) }
    }

    private func enqueueForPicker(_ urls: [URL], flags: NSEvent.ModifierFlags, mouse: NSPoint) {
        guard !urls.isEmpty else { return }
        pendingLinks += urls.map { PendingLink(url: $0, modifierFlags: flags, mouseLocation: mouse) }
        settingsWindow?.orderOut(nil); rulesWindow?.orderOut(nil)
        if let picker {
            guard !picker.isDismissing, !openingBrowser else { return }
            if picker.discoveryErrorURLs == nil { sheet?.update(urls: urlsForPicker(picker)) }
            activate(); picker.makeKeyAndOrderFront(nil); return
        }
        presentPendingPicker()
    }
    private func urlsForPicker(_ panel: PickerPanel) -> [URL] { pendingLinks.prefix { $0.modifierFlags.contains(panel.privateModifierMask) == panel.opensPrivately }.map(\.url) }
    private func presentPendingPicker() { guard picker == nil, !openingBrowser, !pendingLinks.isEmpty else { return }; if hasScanned { showPendingPicker() } else { scanBrowsers(qos: .userInitiated) } }

    private func makePicker() -> PickerPanel {
        let p = PickerPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        p.owner = self; p.delegate = self; p.isReleasedWhenClosed = false; p.animationBehavior = .none
        p.level = .floating; p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.isMovableByWindowBackground = true; p.hidesOnDeactivate = false; p.acceptsMouseMovedEvents = true
        p.contentView = CommandSheet(); return p
    }
    private func showPendingPicker() {
        guard let first = pendingLinks.first else { return }
        browsers = preferences.enabledBrowsers
        let panel = reusablePicker ?? makePicker(); reusablePicker = panel; picker = panel
        panel.opensPrivately = first.modifierFlags.contains(.command)
        panel.discoveryErrorURLs = browsers.isEmpty ? urlsForPicker(panel) : nil
        sheet?.updateBrowsers(browsers); sheet?.setDiscoveryError(browsers.isEmpty, for: panel); presentPicker()
    }
    private func layoutPicker(_ panel: PickerPanel, sheet: CommandSheet, presenting: Bool = false) {
        let mouse = pendingLinks.first?.mouseLocation ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        panel.cursorAnchor = CGPoint(x: 0, y: 1)
        if let visible = screen?.visibleFrame {
            let b = visible.insetBy(dx: 12, dy: 12), width = min(340, b.width)
            sheet.heightLimit = b.height - 2 * min(12, max(0, (b.height - sheet.chromeHeight - 42) / 2))
            let height = sheet.sheetHeight
            var x = mouse.x + 14, y = mouse.y - height - 14
            if x + width > visible.maxX { x = mouse.x - width - 14; panel.cursorAnchor.x = 1 }
            if y < visible.minY { y = mouse.y + 14; panel.cursorAnchor.y = 0 }
            let frame = NSRect(x: min(max(x, b.minX), b.maxX - width), y: min(max(y, b.minY), b.maxY - height), width: width, height: height)
            if panel.frame != frame { panel.setFrame(frame, display: false) }
        } else { sheet.heightLimit = .greatestFiniteMagnitude; panel.setContentSize(NSSize(width: 340, height: sheet.sheetHeight)) }
        sheet.update(urls: panel.discoveryErrorURLs ?? urlsForPicker(panel), presenting: presenting); sheet.layoutSubtreeIfNeeded()
    }
    func presentPicker() {
        guard let panel = picker, let sheet = sheet else { return }
        sheet.refreshDisplayOptions(); hoverMouseLocation = NSEvent.mouseLocation; hoverEnabled = false; selectedIndex = 0
        sheet.rows.forEach { $0.resetPress(); $0.selected = $0.index == 0 }
        layoutPicker(panel, sheet: sheet, presenting: true)
        sheet.setModifiers(privateOn: NSEvent.modifierFlags.contains(.command), alwaysOpenOn: NSEvent.modifierFlags.contains(.option), presenting: true)
        if let first = sheet.rows.first { first.scrollToVisible(first.bounds) }
        activate(); panel.alphaValue = PickerSpring.reduceMotion ? 1 : 0; panel.isDismissing = false
        panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(panel); panel.animate(show: true)
    }

    func acceptsInput(from panel: PickerPanel) -> Bool { picker === panel && !panel.isDismissing && !openingBrowser }
    func select(_ index: Int, from panel: PickerPanel) {
        guard acceptsInput(from: panel), browsers.indices.contains(index) else { return }
        selectedIndex = index; sheet?.rows.forEach { $0.selected = $0.index == index }
        if let row = sheet?.rows[index] { row.scrollToVisible(row.bounds) }
    }
    func moveSelection(_ delta: Int, from panel: PickerPanel) { if !browsers.isEmpty { select((selectedIndex + delta + browsers.count) % browsers.count, from: panel) } }
    func hover(_ index: Int, from panel: PickerPanel) {
        guard acceptsInput(from: panel) else { return }
        let m = NSEvent.mouseLocation
        if hypot(m.x - hoverMouseLocation.x, m.y - hoverMouseLocation.y) >= 4 { hoverEnabled = true }
        if hoverEnabled { select(index, from: panel) }
    }
    func dismiss(_ panel: PickerPanel, completion: @escaping () -> Void) {
        panel.isDismissing = true; sheet?.animateError(show: false)
        panel.animate(show: false) { panel.orderOut(nil); panel.contentView?.layer?.removeAnimation(forKey: "pickerScale"); completion() }
    }
    private func dismissPicker(_ panel: PickerPanel) { dismiss(panel) { [weak self] in self?.picker = nil; self?.presentPendingPicker() } }
    func cancelPicker(from panel: PickerPanel) { guard acceptsInput(from: panel) else { return }; pendingLinks.removeFirst((panel.discoveryErrorURLs ?? urlsForPicker(panel)).count); dismissPicker(panel) }
    func retryDiscovery(from panel: PickerPanel) { guard acceptsInput(from: panel), panel.discoveryErrorURLs != nil else { return }; hasScanned = false; dismissPicker(panel) }
    func copyURLs(from panel: PickerPanel) {
        guard acceptsInput(from: panel) else { return }
        let urls = panel.discoveryErrorURLs ?? urlsForPicker(panel); guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(urls.map(\.absoluteString).joined(separator: "\n"), forType: .string)
        pendingLinks.removeFirst(urls.count); dismissPicker(panel)
    }

    func chooseBrowser(_ index: Int, from panel: PickerPanel, privately: Bool = false, alwaysOpen: Bool = false) {
        guard acceptsInput(from: panel), browsers.indices.contains(index), let sheet = sheet else { return }
        let urls = urlsForPicker(panel); guard !urls.isEmpty else { return }
        select(index, from: panel)
        let browser = browsers[index], usePrivate = privately || sheet.isPrivate
        if usePrivate && privateMode(for: browser.bundleID) == nil {
            let msg = "\(browser.name) has no private mode — choose another browser."
            sheet.setError(msg, toolTip: msg); layoutPicker(panel, sheet: sheet); select(index, from: panel); return
        }
        if alwaysOpen && !usePrivate, let first = urls.first, first.isWeb, let host = first.host { rules.upsertHostRule(host: host, browserID: browser.id) }
        openingBrowser = true; let dismissal = DispatchGroup(); dismissal.enter()
        launchBrowser(browser, urls: urls, privately: usePrivate) { [weak self] error in
            dismissal.notify(queue: .main) {
                guard let self else { return }; self.openingBrowser = false
                guard self.picker === panel else { self.presentPendingPicker(); return }
                self.pendingLinks.removeFirst(error == nil ? urls.count : 0)
                if let e = error as? SafariPrivateError { self.sheet?.setError(SafariPrivateError.message, toolTip: SafariPrivateError.message + "\n\n" + e.detail); self.presentPicker() }
                else if let error { self.sheet?.setError("Choose another browser", toolTip: error.localizedDescription); self.presentPicker() }
                else { self.picker = nil; self.presentPendingPicker() }
            }
        }
        dismiss(panel) { dismissal.leave() }
    }

    func windowDidResignKey(_ notification: Notification) { if let p = notification.object as? PickerPanel, p.discoveryErrorURLs == nil { cancelPicker(from: p) } }
    func windowWillClose(_ notification: Notification) {
        guard let p = notification.object as? PickerPanel, picker === p, !p.isDismissing else { return }
        picker = nil; if p.discoveryErrorURLs == nil { pendingLinks.removeFirst(urlsForPicker(p).count) }
        DispatchQueue.main.async { [weak self] in self?.presentPendingPicker() }
    }
    func activate() { NSApp.activate(ignoringOtherApps: true) }
}
