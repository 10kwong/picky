import AppKit

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private struct PendingLink {
        let url: URL
        let modifierFlags: NSEvent.ModifierFlags
        let mouseLocation: NSPoint
    }

    var picker: PickerPanel?
    private var reusablePicker: PickerPanel?
    private var settingsWindow: NSWindow?
    private var rulesWindow: NSWindow?
    let preferences = BrowserPreferences()
    let rules = RuleStore()
    private var pendingLinks: [PendingLink] = []
    private var receivedLinks = false  // A directly routed link must not open Settings on launch.
    var browsers: [Browser] = []
    var openingBrowser = false
    var selectedIndex = 0
    private var hoverMouseLocation = NSPoint.zero
    var hoverEnabled = false
    private let scansSynchronously: Bool
    private var isScanning = false
    private var hasScanned = false
    private(set) var cacheWasWarmAtStart = false
    var sheet: CommandSheet? { picker?.contentView as? CommandSheet }

    init(scansSynchronously: Bool = false) {
        self.scansSynchronously = scansSynchronously
        super.init()
        if !scansSynchronously && preferences.loadCached() {
            cacheWasWarmAtStart = true
            refreshEnabledBrowsers()
            hasScanned = true
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        let mainMenu = NSMenu()
        let appItem = mainMenu.addItem(withTitle: "Picky", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Picky")
        appItem.submenu = menu
        let settingsItem = menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        let clipboardItem = menu.addItem(withTitle: "Open Clipboard Link", action: #selector(openFromClipboard), keyEquivalent: "v")
        clipboardItem.keyEquivalentModifierMask = [.command, .shift]
        clipboardItem.target = self
        menu.addItem(.separator())
        let quitItem = menu.addItem(withTitle: "Quit Picky", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp
        NSApp.mainMenu = mainMenu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if reusablePicker == nil {
            reusablePicker = makePicker()
            if !browsers.isEmpty {
                (reusablePicker?.contentView as? CommandSheet)?.updateBrowsers(browsers)
            }
        }
        if !scansSynchronously { refreshInstalledBrowsersInBackground() }
    }

    private func refreshInstalledBrowsersInBackground() {
        guard !isScanning else { return }
        isScanning = true
        DispatchQueue.global(qos: .utility).async {
            let models = Self.installedBrowserModels()
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.isScanning = false
                self.preferences.reconcile(with: models)
                self.hasScanned = true
                // Keep the visible rows and their indices stable until this presentation finishes.
                if self.picker == nil {
                    self.refreshEnabledBrowsers()
                    (self.reusablePicker?.contentView as? CommandSheet)?.updateBrowsers(self.browsers)
                }
                self.presentPendingPicker()
            }
        }
    }

    // AppKit asks for an untitled window on a plain launch. URL opens have their own callback.
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.pendingLinks.isEmpty, !self.receivedLinks else { return }
            self.showSettings()
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    @objc private func showSettings() {
        preferences.reconcile(with: Self.installedBrowserModels())
        refreshEnabledBrowsers()
        hasScanned = true
        if picker == nil {
            (reusablePicker?.contentView as? CommandSheet)?.updateBrowsers(browsers)
        }
        let window = settingsWindow ?? makeSettingsWindow(preferences: preferences,
            openRules: { [weak self] in self?.showRules() },
            openClipboard: { [weak self] in self?.openFromClipboard() })
        settingsWindow = window
        activate()
        window.makeKeyAndOrderFront(nil)
        if !NSApp.isActive { window.orderFrontRegardless() }
    }

    private func showRules() {
        let window = rulesWindow ?? makeRulesWindow(rules: rules, preferences: preferences)
        rulesWindow = window
        activate()
        window.makeKeyAndOrderFront(nil)
    }

    func applicationDidBecomeActive(_ notification: Notification) {}

    private nonisolated static func applicationURLs(in root: URL,
                                                     visited: inout Set<String>) -> [URL] {
        func isInAppBundle(_ directory: URL) -> Bool {
            directory.pathComponents.contains { $0.lowercased().hasSuffix(".app") }
        }

        var applications: [URL] = []
        var directories = [root]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        while let directory = directories.popLast() {
            let target = directory.resolvingSymlinksInPath()
            // A link can point directly into a bundle, bypassing the enumerator's package check.
            guard !isInAppBundle(target),
                  let values = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
                  values.isDirectory == true, values.isPackage != true,
                  visited.insert(target.path).inserted,
                  let entries = FileManager.default.enumerator(
                    at: target, includingPropertiesForKeys: Array(keys),
                    options: [.skipsPackageDescendants]) else { continue }
            for case let url as URL in entries {
                if url.pathExtension.lowercased() == "app" {
                    if url.hasDirectoryPath { entries.skipDescendants() }
                    if !isInAppBundle(url.resolvingSymlinksInPath().deletingLastPathComponent()) {
                        applications.append(url)
                    }
                } else if let values = try? url.resourceValues(forKeys: keys) {
                    if values.isSymbolicLink == true {
                        directories.append(url)
                    } else if values.isDirectory == true,
                              !visited.insert(url.resolvingSymlinksInPath().path).inserted {
                        entries.skipDescendants()
                    }
                }
            }
        }
        return applications
    }

    nonisolated static func installedBrowserModels() -> [Browser] {
        discoverBrowsers()
    }

    nonisolated static func installedBrowsers() -> [(url: URL, name: String)] {
        discoverBrowsers().filter { !$0.isNonBrowser && $0.profile == nil }.map { (url: $0.url, name: $0.name) }
    }

    private nonisolated static func discoverBrowsers() -> [Browser] {
        var found: [Browser] = []
        var seen = Set<String>()
        var visited = Set<String>()
        let userApplications = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications").path
        for root in ["/Applications", "/System/Applications", userApplications] {
            for url in applicationURLs(in: URL(fileURLWithPath: root), visited: &visited) {
                guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                      id != Bundle.main.bundleIdentifier, !seen.contains(id),
                      let types = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes")
                        as? [[String: Any]] else { continue }
                let handlesWebLinks = types.contains { type in
                    // Safari, Chrome, and Edge omit this optional role for web URLs.
                    let role = type["CFBundleTypeRole"] as? String ?? "Viewer"
                    guard role.caseInsensitiveCompare("Viewer") == .orderedSame,
                          let schemes = type["CFBundleURLSchemes"] as? [String] else {
                        return false
                    }
                    return schemes.contains { ["http", "https"].contains($0.lowercased()) }
                }
                let documents = bundle.object(forInfoDictionaryKey: "CFBundleDocumentTypes")
                    as? [[String: Any]] ?? []
                let htmlDocuments = documents.filter { type in
                    (type["LSItemContentTypes"] as? [String] ?? []).contains("public.html")
                        || (type["CFBundleTypeExtensions"] as? [String] ?? []).contains("html")
                        || (type["CFBundleTypeMIMETypes"] as? [String] ?? []).contains("text/html")
                }
                let handlesHTML = !htmlDocuments.isEmpty
                let category = (bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String)?.lowercased() ?? ""
                let nonBrowserCategory = ["public.app-category.developer-tools", "public.app-category.graphics-design",
                    "public.app-category.video", "public.app-category.music", "public.app-category.games",
                    "public.app-category.photography"].contains(category)
                let isAlternateEditorApp = handlesHTML && htmlDocuments.allSatisfy {
                    ($0["LSHandlerRank"] as? String)?.caseInsensitiveCompare("Alternate") == .orderedSame
                } && types.contains { type in
                    (type["CFBundleTypeRole"] as? String)?.caseInsensitiveCompare("Editor") == .orderedSame
                        && (type["CFBundleURLSchemes"] as? [String] ?? []).contains {
                            !["http", "https"].contains($0.lowercased())
                        }
                }
                let isNonBrowser = nonBrowserCategory || isAlternateEditorApp
                guard handlesWebLinks, handlesHTML,
                      let executable = bundle.infoDictionary?["CFBundleExecutable"] as? String,
                      !executable.isEmpty, !executable.contains("/") else { continue }
                let executablePath = url.appendingPathComponent("Contents/MacOS")
                    .appendingPathComponent(executable).path
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: executablePath, isDirectory: &isDirectory),
                      !isDirectory.boolValue, FileManager.default.isExecutableFile(atPath: executablePath) else { continue }
                seen.insert(id)
                let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                    ?? url.deletingPathExtension().lastPathComponent
                found.append(Browser(id: id, bundleID: id, url: url, name: name, profile: nil, isNonBrowser: isNonBrowser))
                if !isNonBrowser { found.append(contentsOf: discoverProfiles(for: id, appURL: url, appName: name)) }
            }
        }
        return found.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        receivedLinks = true
        let flags = NSEvent.modifierFlags
        let mouse = NSEvent.mouseLocation
        let source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        // Clean each link once; the cleaned URL is what the header shows and the browser gets.
        var forPicker: [URL] = []
        var routed: [(browser: Browser, urls: [URL])] = []
        for url in urls.map(LinkHygiene.transform) {
            // Holding the private modifier ignores rules so the picker is always reachable.
            if !flags.contains(.command), let matched = rules.match(url, source: source),
               let browser = preferences.browser(for: matched.browserID)
                ?? rules.browserURL(for: url, source: source).map({
                    Browser(id: matched.browserID, url: $0, name: appName(forBundleID: matched.browserID))
                }) {
                if let i = routed.firstIndex(where: { $0.browser.id == browser.id }) { routed[i].urls.append(url) }
                else { routed.append((browser, [url])) }
            } else {
                forPicker.append(url)
            }
        }
        for route in routed { openDirectly(route.urls, in: route.browser, flags: flags, mouse: mouse) }
        enqueueForPicker(forPicker, flags: flags, mouse: mouse)
    }

    private func openDirectly(_ urls: [URL], in browser: Browser, flags: NSEvent.ModifierFlags, mouse: NSPoint) {
        launchBrowser(browser, urls: urls, privately: false) { error in
            guard error != nil else { return }
            // Never lose a link: if the rule's browser fails, fall back to the picker.
            DispatchQueue.main.async { [weak self] in self?.enqueueForPicker(urls, flags: flags, mouse: mouse) }
        }
    }

    private static func extractWebURLs(from pasteboard: NSPasteboard) -> [URL] {
        func valid(_ url: URL) -> Bool {
            ["http", "https"].contains(url.scheme?.lowercased() ?? "") && !(url.host ?? "").isEmpty
        }
        var seen = Set<URL>()
        if let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            let urls = objects.filter { valid($0) && seen.insert($0).inserted }
            if !urls.isEmpty { return urls }
        }
        guard let text = pasteboard.string(forType: .string) else { return [] }
        let surrounding = CharacterSet(charactersIn: "<>\"'()[]")
        return text.split(whereSeparator: { $0.isWhitespace }).compactMap { token in
            guard let url = URL(string: String(token).trimmingCharacters(in: surrounding)),
                  valid(url), seen.insert(url).inserted else { return nil }
            return url
        }
    }

    @objc func openFromClipboard() {
        let urls = Self.extractWebURLs(from: .general)
        guard !urls.isEmpty else { NSSound.beep(); return }
        application(NSApp, open: urls)
    }

    @objc func openWithPicky(_ pboard: NSPasteboard, userData: String?,
                             error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = Self.extractWebURLs(from: pboard)
        guard !urls.isEmpty else {
            error.pointee = "No http or https URL found." as NSString
            return
        }
        DispatchQueue.main.async { [weak self] in self?.application(NSApp, open: urls) }
    }

    private func enqueueForPicker(_ urls: [URL], flags: NSEvent.ModifierFlags, mouse: NSPoint) {
        guard !urls.isEmpty else { return }
        pendingLinks.append(contentsOf: urls.map { PendingLink(url: $0, modifierFlags: flags, mouseLocation: mouse) })
        settingsWindow?.orderOut(nil)
        rulesWindow?.orderOut(nil)
        if let picker = picker {
            guard !picker.isDismissing, !openingBrowser else { return }
            if picker.discoveryErrorURLs == nil {
                sheet?.update(urls: urlsForPicker(picker))
            }
            activate()
            picker.makeKeyAndOrderFront(nil)
            return
        }
        presentPendingPicker()
    }

    private func urlsForPicker(_ panel: PickerPanel) -> [URL] {
        pendingLinks.prefix {
            $0.modifierFlags.contains(panel.privateModifierMask) == panel.opensPrivately
        }.map(\.url)
    }

    private func refreshEnabledBrowsers() {
        browsers = preferences.enabledBrowsers
    }

    private func presentPendingPicker() {
        guard picker == nil, !openingBrowser, !pendingLinks.isEmpty else { return }
        if hasScanned {
            showPendingPicker()
            return
        }
        guard !isScanning else { return }
        if scansSynchronously {
            preferences.reconcile(with: Self.installedBrowserModels())
            refreshEnabledBrowsers()
            hasScanned = true
            showPendingPicker()
            return
        }
        isScanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let models = Self.installedBrowserModels()
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.isScanning = false
                self.preferences.reconcile(with: models)
                self.refreshEnabledBrowsers()
                self.hasScanned = true
                self.showPendingPicker()
            }
        }
    }

    private func makePicker() -> PickerPanel {
        let panel = PickerPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        panel.owner = self
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.contentView = CommandSheet()
        return panel
    }

    private func showPendingPicker() {
        guard let first = pendingLinks.first else { return }
        refreshEnabledBrowsers()
        let panel = reusablePicker ?? makePicker()
        reusablePicker = panel
        picker = panel
        panel.opensPrivately = first.modifierFlags.contains(.command)
        panel.discoveryErrorURLs = browsers.isEmpty ? urlsForPicker(panel) : nil
        sheet?.updateBrowsers(browsers)
        sheet?.setDiscoveryError(browsers.isEmpty, for: panel)
        presentPicker()
    }

    private func layoutPicker(_ panel: PickerPanel, sheet: CommandSheet, presenting: Bool = false) {
        let openMouseLocation = pendingLinks.first?.mouseLocation ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(openMouseLocation, $0.frame, false) } ?? NSScreen.main
        panel.cursorAnchor = CGPoint(x: 0, y: 1)
        if let visible = screen?.visibleFrame {
            let bounds = visible.insetBy(dx: 12, dy: 12)
            let width = min(340, bounds.width)
            // Preserve the existing height limit by reducing the extra margin on short screens.
            let verticalMargin = min(12, max(0, (bounds.height - sheet.chromeHeight - 42) / 2))
            sheet.heightLimit = bounds.height - 2 * verticalMargin
            let height = sheet.sheetHeight
            var x = openMouseLocation.x + 14
            var y = openMouseLocation.y - height - 14
            if x + width > visible.maxX {
                x = openMouseLocation.x - width - 14
                panel.cursorAnchor.x = 1
            }
            if y < visible.minY {
                y = openMouseLocation.y + 14
                panel.cursorAnchor.y = 0
            }
            x = min(max(x, bounds.minX), bounds.maxX - width)
            y = min(max(y, bounds.minY), bounds.maxY - height)
            let frame = NSRect(x: x, y: y, width: width, height: height)
            if panel.frame != frame { panel.setFrame(frame, display: false) }
        } else {
            sheet.heightLimit = .greatestFiniteMagnitude
            panel.setContentSize(NSSize(width: 340, height: sheet.sheetHeight))
        }
        sheet.update(urls: panel.discoveryErrorURLs ?? urlsForPicker(panel), presenting: presenting)
        sheet.layoutSubtreeIfNeeded()
    }

    func presentPicker() {
        guard let panel = picker, let sheet = sheet else { return }
        sheet.applyAppearance()
        sheet.refreshDisplayOptions()
        hoverMouseLocation = NSEvent.mouseLocation
        hoverEnabled = false
        selectedIndex = 0
        sheet.rows.forEach { $0.resetPress(); $0.selected = $0.index == 0 }
        // Private mode is live: it mirrors ⌘, so a ⌘ held since arrival keeps it on until released.
        layoutPicker(panel, sheet: sheet, presenting: true)
        sheet.setModifiers(privateOn: NSEvent.modifierFlags.contains(.command),
                           alwaysOpenOn: NSEvent.modifierFlags.contains(.option), presenting: true)
        if let row = sheet.rows.first { row.scrollToVisible(row.bounds) }
        activate()
        panel.alphaValue = PickerSpring.reduceMotion ? 1 : 0
        panel.isDismissing = false
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panel)
        panel.animate(show: true)
    }

    func acceptsInput(from panel: PickerPanel) -> Bool {
        picker === panel && !panel.isDismissing && !openingBrowser
    }

    func select(_ index: Int, from panel: PickerPanel) {
        guard acceptsInput(from: panel), browsers.indices.contains(index) else { return }
        selectedIndex = index
        sheet?.rows.forEach { $0.selected = $0.index == index }
        if let row = sheet?.rows[index] { row.scrollToVisible(row.bounds) }
    }
    func moveSelection(_ delta: Int, from panel: PickerPanel) {
        guard !browsers.isEmpty else { return }
        select((selectedIndex + delta + browsers.count) % browsers.count, from: panel)
    }
    func hover(_ index: Int, from panel: PickerPanel) {
        guard acceptsInput(from: panel) else { return }
        let mouse = NSEvent.mouseLocation
        if hypot(mouse.x - hoverMouseLocation.x, mouse.y - hoverMouseLocation.y) >= 4 { hoverEnabled = true }
        if hoverEnabled { select(index, from: panel) }
    }

    func dismiss(_ panel: PickerPanel, completion: @escaping () -> Void) {
        panel.isDismissing = true
        sheet?.animateError(show: false)
        panel.animate(show: false) {
            panel.orderOut(nil)
            panel.contentView?.layer?.removeAnimation(forKey: "pickerScale")
            completion()
        }
    }
    func cancelPicker(from panel: PickerPanel) {
        guard acceptsInput(from: panel) else { return }
        pendingLinks.removeFirst((panel.discoveryErrorURLs ?? urlsForPicker(panel)).count)
        dismissPicker(panel)
    }

    func copyURLs(from panel: PickerPanel) {
        guard acceptsInput(from: panel) else { return }
        let urls = panel.discoveryErrorURLs ?? urlsForPicker(panel)
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(urls.map(\.absoluteString).joined(separator: "\n"), forType: .string)
        pendingLinks.removeFirst(urls.count)
        dismissPicker(panel)
    }

    func retryDiscovery(from panel: PickerPanel) {
        guard acceptsInput(from: panel), panel.discoveryErrorURLs != nil else { return }
        hasScanned = false
        dismissPicker(panel)
    }

    private func dismissPicker(_ panel: PickerPanel) {
        dismiss(panel) { [weak self] in
            guard let self = self else { return }
            self.picker = nil
            self.presentPendingPicker()
        }
    }

    func chooseBrowser(_ index: Int, from panel: PickerPanel, privately: Bool = false, alwaysOpen: Bool = false) {
        guard acceptsInput(from: panel), browsers.indices.contains(index), let sheet = sheet else { return }
        let urls = urlsForPicker(panel)
        guard !urls.isEmpty else { return }
        select(index, from: panel)
        let browser = browsers[index]
        let usePrivate = privately || sheet.isPrivate
        if usePrivate {
            if privateMode(for: browser.bundleID) == nil {
                let message = "\(browser.name) has no private mode — choose another browser."
                sheet.setError(message, toolTip: message)
                layoutPicker(panel, sheet: sheet)
                select(index, from: panel)
                return
            }
        }
        if alwaysOpen && !usePrivate, let first = urls.first,
           ["http", "https"].contains(first.scheme?.lowercased() ?? ""),
           let host = first.host, !host.isEmpty {
            rules.upsertHostRule(host: host, browserID: browser.id)
        }
        openingBrowser = true
        // Start launch now; coordinate its completion with the concurrent dismiss animation.
        let dismissal = DispatchGroup()
        dismissal.enter()
        let complete: (Int, Error?) -> Void = { [weak self] opened, error in
            dismissal.notify(queue: .main) {
                guard let self = self else { return }
                self.openingBrowser = false
                guard self.picker === panel else {
                    self.presentPendingPicker()
                    return
                }
                self.pendingLinks.removeFirst(opened)
                if let error = error as? SafariPrivateError {
                    self.sheet?.setError(SafariPrivateError.message,
                                         toolTip: SafariPrivateError.message + "\n\n" + error.detail)
                    self.presentPicker()
                } else if let error = error {
                    self.sheet?.setError("Choose another browser", toolTip: error.localizedDescription)
                    self.presentPicker()
                } else {
                    self.picker = nil
                    self.presentPendingPicker()
                }
            }
        }
        launchBrowser(browser, urls: urls, privately: usePrivate) { error in
            complete(error == nil ? urls.count : 0, error)
        }
        dismiss(panel) { dismissal.leave() }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel = notification.object as? PickerPanel, panel.discoveryErrorURLs == nil else { return }
        cancelPicker(from: panel)
    }
    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? PickerPanel, picker === panel, !panel.isDismissing else { return }
        picker = nil
        if panel.discoveryErrorURLs == nil { pendingLinks.removeFirst(urlsForPicker(panel).count) }
        DispatchQueue.main.async { [weak self] in self?.presentPendingPicker() }
    }
    func activate() {
        // `activate()` alone does not raise a background LSUIElement app; the panel would
        // immediately resign key and be cancelled. Keep the explicit form.
        NSApp.activate(ignoringOtherApps: true)
    }
}
