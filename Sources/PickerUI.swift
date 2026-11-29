import AppKit

class PickerPanel: NSPanel {
    weak var owner: AppDelegate?
    var isDismissing = false, opensPrivately = false, discoveryErrorURLs: [URL]?
    var privateModifierMask: NSEvent.ModifierFlags = .command, cursorAnchor = CGPoint(x: 0, y: 1)
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    @objc func retryDiscovery() { owner?.retryDiscovery(from: self) }
    @objc func cancel() { owner?.cancelPicker(from: self) }

    private static let digitByKeyCode: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]
    private func digit(for event: NSEvent, key: String, allowShifted: Bool) -> Int? {
        let shifted = allowShifted ? event.characters(byApplyingModifiers: .shift).flatMap(Int.init) : nil
        return (Self.digitByKeyCode[event.keyCode] ?? Int(allowShifted ? event.characters ?? "" : key) ?? shifted).flatMap { (1...9).contains($0) ? $0 : nil }
    }

    override func sendEvent(_ event: NSEvent) {
        guard let owner, owner.acceptsInput(from: self) else { return }
        if event.type == .flagsChanged {
            owner.sheet?.setModifiers(privateOn: event.modifierFlags.contains(.command), alwaysOpenOn: event.modifierFlags.contains(.option))
        }
        guard event.type == .keyDown else { super.sendEvent(event); return }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? "", code = event.keyCode
        func once(_ body: () -> Void) { if !event.isARepeat { body() } }
        if flags == .command && (key == "v" || key == "c") { once { key == "v" ? owner.openFromClipboard() : owner.copyURLs(from: self) }; return }
        if discoveryErrorURLs != nil {
            guard !event.isARepeat, flags.isEmpty else { if !event.isARepeat { super.sendEvent(event) }; return }
            if code == 53 { cancel() } else if [36, 76].contains(code) { retryDiscovery() } else { super.sendEvent(event) }; return
        }
        let numberRow = [18, 19, 20, 21, 22, 23, 25, 26, 28, 29].contains(code)
        if flags == .command {
            if code == 126 { owner.select(0, from: self) }
            else if code == 125 { owner.select(owner.browsers.count - 1, from: self) }
            else if [36, 76].contains(code) { once { owner.chooseBrowser(owner.selectedIndex, from: self, privately: true) } }
            else if key == "." || key == "w" { once { owner.cancelPicker(from: self) } }
            else if let n = digit(for: event, key: key, allowShifted: numberRow) { once { owner.chooseBrowser(n - 1, from: self, privately: true) } }
            else { super.sendEvent(event) }
        } else if flags == .option {
            if [36, 76, 49].contains(code) { once { owner.chooseBrowser(owner.selectedIndex, from: self, alwaysOpen: true) } }
            else if let n = digit(for: event, key: key, allowShifted: false) { once { owner.chooseBrowser(n - 1, from: self, alwaysOpen: true) } }
            else { super.sendEvent(event) }
        } else if flags == .control, ["n", "j", "p", "k"].contains(key) {
            owner.moveSelection(["n", "j"].contains(key) ? 1 : -1, from: self)
        } else if flags.isEmpty || (flags == .shift && (numberRow || code == 48)) {
            switch code {
            case 53: once { owner.cancelPicker(from: self) }
            case 125: owner.moveSelection(1, from: self)
            case 126: owner.moveSelection(-1, from: self)
            case 48: owner.moveSelection(flags == .shift ? -1 : 1, from: self)
            case 115: owner.select(0, from: self)
            case 119: owner.select(owner.browsers.count - 1, from: self)
            case 36, 76, 49: once { owner.chooseBrowser(owner.selectedIndex, from: self) }
            default:
                if let n = Int(flags == .shift && numberRow ? (event.characters ?? "") : key), (1...9).contains(n) { once { owner.chooseBrowser(n - 1, from: self) } }
                else { super.sendEvent(event) }
            }
        } else { super.sendEvent(event) }
    }

    func animate(show: Bool, completion: @escaping () -> Void = {}) {
        let layer = contentView?.layer
        if PickerSpring.reduceMotion { layer?.removeAnimation(forKey: "pickerScale"); alphaValue = show ? 1 : 0; completion(); return }
        let scale = (show ? PickerSpring.appear : .dismiss).animation("transform.scale", from: show ? 0.96 : layer?.visibleScale ?? 1, to: show ? 1 : 0.97)
        layer?.animateScale([scale], duration: scale.duration, anchor: cursorAnchor)
        NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = show ? 0.13 : 0.08; ctx.timingFunction = PickerSpring.easeOut; self.animator().alphaValue = show ? 1 : 0 }, completionHandler: completion)
    }
}

class BrowserRowView: NSView {
    let index: Int, browser: Browser
    let icon = NSImageView(), name = label("", 13.5, .medium), returnHint = label("↵", 11, .medium, .secondaryLabelColor)
    let profileLabel = label("", 10.5, .medium, .controlAccentColor), digit: NSTextField, profilePill: NSView, badge: NSView
    var selected = false { didSet { if selected != oldValue { applyColors() } } }
    var privateMode = false { didSet { if privateMode != oldValue { applyColors() } } }
    var increaseContrast = false
    private var pressed = false, tracking: NSTrackingArea?
    override var mouseDownCanMoveWindow: Bool { false }

    init(browser: Browser, icon image: NSImage, index: Int) {
        self.index = index; self.browser = browser
        digit = label(index < 9 ? "\(index + 1)" : "↵", 11, .semibold, .secondaryLabelColor)
        profilePill = pillView(radius: 5, hidden: browser.badgeLabel == nil, profileLabel); badge = pillView(radius: 5, hidden: false, digit)
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: 42))
        wantsLayer = true; layer?.cornerRadius = 10; layer?.cornerCurve = .continuous
        icon.image = image; icon.imageScaling = .scaleProportionallyDown
        name.stringValue = browser.baseDisplayName; profileLabel.stringValue = browser.badgeLabel ?? ""; toolTip = browser.name
        digit.frame = NSRect(x: 0, y: 3, width: 20, height: 14); digit.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold); digit.alignment = .center
        [icon, name, profilePill, returnHint, badge].forEach { addSubview($0) }
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(browser.name)
        setAccessibilityHelp(index < 9 ? "Press \(index + 1) to open" : nil); applyColors()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var inputPanel: PickerPanel? { (window as? PickerPanel).flatMap { $0.owner?.acceptsInput(from: $0) == true ? $0 : nil } }
    override func accessibilityPerformPress() -> Bool { guard let p = inputPanel else { return false }; p.owner?.chooseBrowser(index, from: p); return true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    override func layout() {
        super.layout()
        let w = bounds.width, inset = min(8, w * 0.1), badgeW: CGFloat = w >= 48 ? 20 : 0
        let badgeX = w - inset - badgeW, full = w >= 156, nameX = inset + (full ? 38 : 0), hintX = badgeX - (full ? 18 : 0)
        icon.frame = full ? NSRect(x: inset, y: 7, width: 28, height: 28) : .zero
        badge.frame = badgeW > 0 ? NSRect(x: badgeX, y: 11, width: badgeW, height: 20) : .zero
        returnHint.frame = full ? NSRect(x: hintX, y: 13, width: 12, height: 16) : .zero
        let avail = max(0, hintX - nameX - min(14, inset + 6))
        let pillW = profilePill.isHidden ? 0 : min(fittingWidth(profileLabel, height: 15) + 12, avail * 0.55)
        let gap: CGFloat = pillW > 0 ? min(6, max(0, avail - pillW)) : 0
        let nameW = profilePill.isHidden ? avail : min(fittingWidth(name, height: 18), max(0, avail - pillW - gap)), pi = min(6, pillW / 2)
        name.frame = NSRect(x: nameX, y: 12, width: nameW, height: 18)
        profilePill.frame = NSRect(x: name.frame.maxX + gap, y: 12, width: pillW, height: 18)
        profileLabel.frame = NSRect(x: pi, y: 1.5, width: max(0, pillW - 2 * pi), height: 15)
    }

    func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = isDark, fill = PickerDisplayOptions.selectionAlpha(dark: dark, increaseContrast: increaseContrast), accent = NSColor.controlAccentColor
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(pressed ? fill + (dark ? 0.06 : 0.045) : selected ? fill : 0).cgColor
            layer?.borderWidth = selected ? 0.5 : 0; layer?.borderColor = NSColor.labelColor.withAlphaComponent(increaseContrast ? 0.28 : (dark ? 0.12 : 0.07)).cgColor
            profilePill.layer?.backgroundColor = accent.withAlphaComponent(dark ? 0.22 : 0.12).cgColor; profileLabel.textColor = accent
            badge.layer?.backgroundColor = (selected ? accent : privateMode ? accent.withAlphaComponent(dark ? 0.22 : 0.14) : NSColor.labelColor.withAlphaComponent(dark ? 0.07 : 0.045)).cgColor
            badge.layer?.borderWidth = selected ? 0 : 0.5
            badge.layer?.borderColor = (privateMode ? accent.withAlphaComponent(dark ? 0.55 : 0.45) : NSColor.labelColor.withAlphaComponent(dark ? 0.13 : 0.10)).cgColor
            digit.textColor = selected ? .alternateSelectedControlTextColor : privateMode ? accent : .secondaryLabelColor
            badge.isHidden = index >= 9 && !selected; returnHint.isHidden = !selected || index >= 9
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas(); if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self); addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { if let p = inputPanel { p.owner?.hover(index, from: p) } }
    override func mouseMoved(with event: NSEvent) { if let p = inputPanel { p.owner?.hover(index, from: p) } }
    override func mouseDown(with event: NSEvent) { if let p = inputPanel { p.owner?.select(index, from: p); setPressed(true) } }
    override func mouseDragged(with event: NSEvent) { if inputPanel != nil { setPressed(bounds.contains(convert(event.locationInWindow, from: nil))) } }
    override func mouseUp(with event: NSEvent) {
        guard let p = inputPanel else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil)); setPressed(false)
        if inside { p.owner?.chooseBrowser(index, from: p, privately: event.modifierFlags.contains(.command), alwaysOpen: event.modifierFlags.contains(.option)) }
    }
    private func setPressed(_ value: Bool) {
        guard pressed != value else { return }; pressed = value; applyColors(); guard let layer else { return }
        if PickerSpring.reduceMotion { layer.removeAnimation(forKey: "pickerScale"); return }
        let scale = PickerSpring.press.animation("transform.scale", from: layer.visibleScale, to: value ? 0.97 : 1)
        layer.animateScale([scale], duration: scale.duration, hold: value)
    }
    func resetPress() { if pressed { pressed = false; applyColors() }; layer?.removeAnimation(forKey: "pickerScale") }
}

class CommandSheet: NSView {
    let header = NSView(), footer = NSView(), contentHost = FlippedView(), document = FlippedView()
    let topDivider = NSView(), bottomDivider = NSView(), topHighlight = NSView(), scroll = NSScrollView()
    let link = symbol("link", 13, .secondaryLabelColor), host = label("", 13, .semibold), suffix = label("", 11, .regular, .secondaryLabelColor)
    let rulePin = symbol("pin.fill", 9, .systemOrange), ruleText = label("Always", 11, .semibold, .systemOrange)
    let privateLock = symbol("lock.fill", 9, .controlAccentColor), privateText = label("Private", 11, .semibold, .controlAccentColor)
    let batchText = label("", 11, .semibold, .controlAccentColor), warning = symbol("exclamationmark.triangle.fill", 11, .systemRed), errorText = label("", 11.5, .medium, .systemRed)
    let ruleCapsule: NSView, privateCapsule: NSView, batch: NSView, errorBanner: NSView
    private static let defaultOpenHint = "↑↓  ↵ Open · ⌘C Copy", privateOpenHint = "⌘ Private · ↵ Open · ⌘C Copy"
    let openHint = label(defaultOpenHint, 10.5, .medium, .tertiaryLabelColor), cancelHint = label("esc Cancel", 10.5, .medium, .tertiaryLabelColor)
    private var discoveryButtons: [NSButton] = [], glassBackdrop: NSView?, displayOptions = PickerDisplayOptions()
    private var displayedURLs: [URL] = [], batchPopOpacity: CGFloat?, alwaysOpenModifier = false
    private(set) var rows: [BrowserRowView] = [], hasError = false, isPrivate = false, isAlwaysOpen = false
    var heightLimit = CGFloat.greatestFiniteMagnitude { didSet { if heightLimit != oldValue { needsLayout = true } } }
    override var isFlipped: Bool { true }
    var chromeHeight: CGFloat { hasError ? 120 : 92 }
    private var chromeScale: CGFloat { min(1, heightLimit / (chromeHeight + 42)) }
    private var listHeight: CGFloat { max(0, CGFloat(rows.count * 44 - 2)) }
    private var viewportHeight: CGFloat { min(rows.count > 9 ? 373 : listHeight, heightLimit - chromeHeight * chromeScale) }
    var sheetHeight: CGFloat { chromeHeight * chromeScale + viewportHeight }
    private var textInset: CGFloat { min(14, bounds.width * 0.1) }

    init() {
        ruleCapsule = pillView(rulePin, ruleText); privateCapsule = pillView(privateLock, privateText)
        batch = pillView(batchText); errorBanner = pillView(radius: 0, warning, errorText)
        super.init(frame: .zero)
        wantsLayer = true; layer?.cornerRadius = sheetCornerRadius; layer?.cornerCurve = .continuous; layer?.masksToBounds = true; layer?.borderWidth = 0.5
        updateBackdrop()
        [header, topDivider, errorBanner, scroll, bottomDivider, footer, topHighlight].forEach { contentHost.addSubview($0) }
        [topDivider, bottomDivider, topHighlight].forEach { $0.wantsLayer = true }
        [link, host, suffix, privateCapsule, ruleCapsule, batch].forEach { header.addSubview($0) }
        host.lineBreakMode = .byTruncatingMiddle; suffix.lineBreakMode = .byTruncatingMiddle
        privateText.setAttributedText("Private", kern: 0.12); batchText.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold); errorBanner.alphaValue = 0
        scroll.drawsBackground = false; scroll.scrollerStyle = .overlay; scroll.autohidesScrollers = true
        scroll.focusRingType = .none; scroll.contentView.drawsBackground = false; scroll.documentView = document
        [openHint, cancelHint].forEach { footer.addSubview($0) }
        openHint.setAttributedText(Self.defaultOpenHint, kern: 0.12); cancelHint.alignment = .right; cancelHint.setAttributedText("esc Cancel", kern: 0.12)
        applyColors()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsDidChange(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func updateBackdrop() {
        if #available(macOS 26.0, *), let g = glassBackdrop as? NSGlassEffectView { g.contentView = nil }
        contentHost.removeFromSuperview(); glassBackdrop?.removeFromSuperview(); glassBackdrop = nil
        func pin(_ v: NSView, in c: NSView) {
            v.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: c.leadingAnchor), v.trailingAnchor.constraint(equalTo: c.trailingAnchor), v.topAnchor.constraint(equalTo: c.topAnchor), v.bottomAnchor.constraint(equalTo: c.bottomAnchor)])
        }
        if !displayOptions.reduceTransparency && !renderWithoutGlass {
            if #available(macOS 26.0, *) {
                let g = NSGlassEffectView(); addSubview(g); pin(g, in: self); glassBackdrop = g; configureGlass()
                g.contentView = contentHost; pin(contentHost, in: g); return
            }
            let e = NSVisualEffectView(); e.material = .popover; e.blendingMode = .behindWindow; e.state = .active
            addSubview(e); pin(e, in: self); glassBackdrop = e
        }
        addSubview(contentHost); pin(contentHost, in: self)
    }
    private func configureGlass() {
        if #available(macOS 26.0, *), let g = glassBackdrop as? NSGlassEffectView {
            g.style = .regular; g.cornerRadius = sheetCornerRadius
            effectiveAppearance.performAsCurrentDrawingAppearance { g.tintColor = NSColor.windowBackgroundColor.withAlphaComponent(isDark ? 0.24 : 0.30) }
        }
    }
    @objc private func displayOptionsDidChange(_ n: Notification) { DispatchQueue.main.async { [weak self] in if self?.window?.isVisible == true { self?.refreshDisplayOptions() } } }
    func refreshDisplayOptions() {
        let opt = PickerDisplayOptions(), changed = displayOptions.reduceTransparency != opt.reduceTransparency
        displayOptions = opt; if changed { updateBackdrop() }; applyColors()
        rows.forEach { $0.increaseContrast = opt.increaseContrast; $0.applyColors() }
    }
    func updateBrowsers(_ browsers: [Browser]) {
        guard !rows.elementsEqual(browsers, by: { $0.browser == $1 }) else { return }
        rows.forEach { $0.removeFromSuperview() }
        rows = browsers.enumerated().map { i, b in
            let row = BrowserRowView(browser: b, icon: BrowserPreferences.icon(for: b.url), index: i)
            row.frame.origin.y = CGFloat(i * 44); row.increaseContrast = displayOptions.increaseContrast; row.privateMode = isPrivate
            document.addSubview(row); return row
        }
        needsLayout = true
    }
    func setDiscoveryError(_ visible: Bool, for panel: PickerPanel) {
        if visible && discoveryButtons.isEmpty {
            discoveryButtons = [NSButton(title: "Cancel", target: panel, action: #selector(PickerPanel.cancel)), NSButton(title: "Retry", target: panel, action: #selector(PickerPanel.retryDiscovery))]
            discoveryButtons.forEach { $0.bezelStyle = .rounded; $0.controlSize = .small; footer.addSubview($0) }
        }
        if openHint.isHidden != visible { openHint.isHidden = visible; cancelHint.isHidden = visible; discoveryButtons.forEach { $0.isHidden = !visible } }
        setError(visible ? "No browsers found. Install one, then retry." : nil, toolTip: visible ? "Install a browser in /Applications or ~/Applications, then retry." : nil)
    }
    func setError(_ message: String?, toolTip: String? = nil) {
        let show = message != nil; guard show || hasError else { return }
        if hasError != show { hasError = show; needsLayout = true }
        if let message { errorText.stringValue = message; errorBanner.toolTip = toolTip; animateError(show: true) }
        else { errorBanner.layer?.removeAnimation(forKey: "errorTransition"); errorBanner.alphaValue = 0; errorBanner.isHidden = true; errorBanner.toolTip = nil }
    }
    func animateError(show: Bool) {
        guard hasError, let layer = errorBanner.layer else { return }
        let target: CGFloat = show ? 1 : 0, opacity = errorBanner.alphaValue
        if PickerSpring.reduceMotion { layer.removeAnimation(forKey: "errorTransition"); errorBanner.alphaValue = target; errorBanner.isHidden = !show; return }
        if show { errorBanner.isHidden = false }; guard opacity != target else { return }
        let live = layer.animation(forKey: "errorTransition") != nil
        let start = live ? CGFloat(layer.presentation()?.opacity ?? Float(opacity)) : opacity
        let startY = live ? (layer.presentation()?.position.y ?? layer.position.y) - layer.position.y : (show ? 4 : 0)
        errorBanner.alphaValue = target
        let fade = PickerSpring.appear.animation("opacity", from: start, to: target)
        let offset = PickerSpring.appear.animation("position.y", from: startY, to: show ? 0 : 4); offset.isAdditive = true
        let g = CAAnimationGroup(); g.animations = [fade, offset]; g.duration = fade.duration; layer.add(g, forKey: "errorTransition")
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }
    func applyColors() {
        configureGlass()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = isDark, border = NSColor.labelColor.withAlphaComponent(displayOptions.borderAlpha(dark: dark)).cgColor
            let accentFill = NSColor.controlAccentColor.withAlphaComponent(dark ? 0.22 : 0.14).cgColor
            layer?.backgroundColor = (displayOptions.reduceTransparency || renderWithoutGlass) ? NSColor.windowBackgroundColor.cgColor : nil; layer?.borderColor = border
            contentHost.wantsLayer = renderWithoutGlass; contentHost.layer?.backgroundColor = renderWithoutGlass ? NSColor.windowBackgroundColor.cgColor : nil
            contentHost.layer?.cornerRadius = sheetCornerRadius; contentHost.layer?.cornerCurve = .continuous
            contentHost.layer?.masksToBounds = renderWithoutGlass; contentHost.layer?.borderWidth = renderWithoutGlass ? 0.5 : 0; contentHost.layer?.borderColor = border
            [topDivider, bottomDivider].forEach { $0.layer?.backgroundColor = NSColor.separatorColor.cgColor }
            topHighlight.layer?.backgroundColor = NSColor.white.withAlphaComponent(dark ? 0.16 : 0.45).cgColor
            [batch, privateCapsule].forEach { $0.layer?.backgroundColor = accentFill }
            ruleCapsule.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(dark ? 0.22 : 0.14).cgColor
            errorBanner.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(dark ? 0.20 : 0.13).cgColor
        }
    }

    func update(urls: [URL], presenting: Bool = false) {
        let changed = displayedURLs != urls; guard changed || presenting else { return }
        if urls.count >= 2, presenting || displayedURLs.count != urls.count { batchPopOpacity = presenting || batch.isHidden ? 0 : 0.75 }
        batch.isHidden = urls.count < 2
        if changed { displayedURLs = urls; updateURLLabels(urls); setModifiers(privateOn: isPrivate, alwaysOpenOn: alwaysOpenModifier, presenting: presenting) }
        if !needsLayout { layoutHeader() }
    }
    func setModifiers(privateOn: Bool, alwaysOpenOn: Bool, presenting: Bool = false) {
        alwaysOpenModifier = alwaysOpenOn
        let effectiveAlways = !privateOn && alwaysOpenOn && (displayedURLs.first?.isWeb ?? false)
        guard privateOn != isPrivate || effectiveAlways != isAlwaysOpen || presenting else { return }
        isPrivate = privateOn; isAlwaysOpen = effectiveAlways; privateCapsule.isHidden = !privateOn; ruleCapsule.isHidden = !effectiveAlways
        openHint.setAttributedText(privateOn ? Self.privateOpenHint : effectiveAlways ? "⌥ Always open host · ↵ Open" : Self.defaultOpenHint, kern: 0.12)
        openHint.textColor = privateOn ? .controlAccentColor : effectiveAlways ? .systemOrange : .tertiaryLabelColor
        rows.forEach { $0.privateMode = privateOn }; if !needsLayout { layoutHeader() }
    }
    private func updateURLLabels(_ urls: [URL]) {
        guard let first = urls.first else { return }
        host.stringValue = first.isWeb ? first.host! + (first.port.map { ":\($0)" } ?? "") : first.absoluteString
        host.font = .systemFont(ofSize: 13, weight: first.isWeb ? .semibold : .medium)
        let path = (first.path == "/" ? "" : first.path) + (first.query.map { "?" + $0 } ?? "") + (first.fragment.map { "#" + $0 } ?? "")
        var seen = Set<String>()
        let other = urls.dropFirst().compactMap(\.host).filter { $0 != first.host && seen.insert($0).inserted }
        suffix.stringValue = other.isEmpty ? (first.isWeb ? path : "") : "+ " + other.joined(separator: ", ")
        suffix.lineBreakMode = other.isEmpty ? .byTruncatingMiddle : .byTruncatingTail; suffix.isHidden = suffix.stringValue.isEmpty
        header.toolTip = urls.map(\.absoluteString).joined(separator: "\n"); batchText.setAttributedText("\(urls.count) links", kern: 0.12)
    }
    private func pop(_ badge: NSView, fromOpacity opacity: CGFloat) {
        guard !badge.isHidden, let layer = badge.layer else { return }
        layer.removeAnimation(forKey: "badgeOpacity"); if PickerSpring.reduceMotion { layer.removeAnimation(forKey: "pickerScale"); return }
        let scale = PickerSpring.badge.animation("transform.scale", from: 0.95, to: 1); layer.animateScale([scale], duration: scale.duration)
        let fade = CABasicAnimation(keyPath: "opacity"); fade.fromValue = opacity; fade.toValue = 1; fade.duration = 0.12; fade.timingFunction = PickerSpring.easeOut
        layer.add(fade, forKey: "badgeOpacity")
    }

    func layoutHeader() {
        let right = bounds.width - textInset, h = header.bounds.height, showsLink = bounds.width >= 96 && h >= 16
        let textX = textInset + (showsLink ? 24 : 0), pillH = min(20, h), pillTextH = min(14, pillH)
        link.frame = showsLink ? NSRect(x: textInset, y: (h - 16) / 2, width: 16, height: 16) : .zero
        let bw = batch.isHidden ? 0 : min(fittingWidth(batchText, height: pillTextH) + 14, (right - textX) / 2), bInset = min(7, bw / 2)
        batch.frame = NSRect(x: right - bw, y: (h - pillH) / 2, width: bw, height: pillH)
        batchText.frame = NSRect(x: bInset, y: (pillH - pillTextH) / 2, width: bw - 2 * bInset, height: pillTextH)
        let textW = max(0, (batch.isHidden ? right : batch.frame.minX - 8) - textX)
        let cap = isPrivate ? privateCapsule : ruleCapsule, capIcon = isPrivate ? privateLock : rulePin, capText = isPrivate ? privateText : ruleText
        let capW = cap.isHidden ? 0 : min(fittingWidth(capText, height: pillTextH) + 27, max(0, textW - min(40, textW * 0.4) - 6))
        let capGap: CGFloat = capW > 0 ? min(6, max(0, textW - capW)) : 0, hostH = min(17, h), showsSuffix = !suffix.isHidden && h >= 34
        let hostW = capW == 0 ? textW : min(fittingWidth(host, height: hostH), max(0, textW - capW - capGap))
        host.frame = NSRect(x: textX, y: showsSuffix ? (h - 34) / 2 + 18 : (h - hostH) / 2, width: hostW, height: hostH)
        privateCapsule.frame = .zero; ruleCapsule.frame = .zero
        cap.frame = NSRect(x: host.frame.maxX + capGap, y: host.frame.midY - pillH / 2, width: capW, height: pillH)
        let cInset = min(7, capW / 2), iconH = min(12, pillH)
        capIcon.frame = NSRect(x: cInset, y: (pillH - iconH) / 2, width: max(0, min(10, capW - 2 * cInset)), height: iconH)
        capText.frame = NSRect(x: capIcon.frame.maxX + 3, y: (pillH - pillTextH) / 2, width: max(0, capW - cInset - capIcon.frame.maxX - 3), height: pillTextH)
        suffix.frame = showsSuffix ? NSRect(x: textX, y: (h - 34) / 2 + 2, width: textW, height: 14) : .zero
        if let opacity = batchPopOpacity { batchPopOpacity = nil; pop(batch, fromOpacity: opacity) }
    }
    override func layout() {
        super.layout()
        let w = bounds.width, headerH = 54 * chromeScale, errH = hasError ? 28 * chromeScale : 0, pad = 6 * chromeScale, footH = 26 * chromeScale, divH = 0.5 * chromeScale
        topHighlight.frame = NSRect(x: 0, y: 0, width: w, height: 0.5); header.frame = NSRect(x: 0, y: 0, width: w, height: headerH)
        topDivider.frame = NSRect(x: 0, y: headerH - divH, width: w, height: divH); errorBanner.frame = NSRect(x: 0, y: headerH, width: w, height: errH)
        let warn = w >= 96 && errH >= 14, errX = textInset + (warn ? 20 : 0), errTextH = min(16, errH)
        warning.frame = warn ? NSRect(x: textInset, y: (errH - 14) / 2, width: 14, height: 14) : .zero
        errorText.frame = NSRect(x: errX, y: (errH - errTextH) / 2, width: w - textInset - errX, height: errTextH)
        let listInset = min(6, w * 0.1), listW = w - 2 * listInset, listTop = headerH + errH + pad
        scroll.hasVerticalScroller = viewportHeight < listHeight; scroll.frame = NSRect(x: listInset, y: listTop, width: listW, height: viewportHeight)
        document.frame.size = NSSize(width: listW, height: listHeight)
        for row in rows where row.frame.width != listW { row.frame.size.width = listW; row.needsLayout = true }
        let footY = listTop + viewportHeight + pad, hintH = min(14, footH), hintY = (footH - hintH) / 2
        bottomDivider.frame = NSRect(x: 0, y: footY, width: w, height: divH); footer.frame = NSRect(x: 0, y: footY, width: w, height: footH)
        let cancelW = min(90, w / 2 - textInset), openW = min(220, max(0, w - cancelW - 2 * textInset - 8))
        openHint.frame = NSRect(x: textInset, y: hintY, width: openW, height: hintH); cancelHint.frame = NSRect(x: w - textInset - cancelW, y: hintY, width: cancelW, height: hintH)
        let btnW = min(72, w / 2 - textInset), btnH = min(22, footH)
        for (i, b) in discoveryButtons.enumerated() { b.frame = NSRect(x: w - textInset - CGFloat(discoveryButtons.count - i) * btnW, y: (footH - btnH) / 2, width: btnW, height: btnH) }
        layoutHeader()
    }
}
