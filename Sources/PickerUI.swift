import AppKit

class PickerPanel: NSPanel {
    weak var owner: AppDelegate?
    var isDismissing = false
    var discoveryErrorURLs: [URL]?
    var privateModifierMask: NSEvent.ModifierFlags = .command
    var opensPrivately = false  // ⌘ at arrival; groups links. The live private state is CommandSheet.isPrivate.
    var cursorAnchor = CGPoint(x: 0, y: 1)
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    @objc func retryDiscovery() { owner?.retryDiscovery(from: self) }
    @objc func cancel() { owner?.cancelPicker(from: self) }

    private let digitByKeyCode: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    override func sendEvent(_ event: NSEvent) {
        guard let owner = owner, owner.acceptsInput(from: self) else { return }
        if event.type == .flagsChanged {
            owner.sheet?.setModifiers(privateOn: event.modifierFlags.contains(.command),
                                      alwaysOpenOn: event.modifierFlags.contains(.option))
        }
        guard event.type == .keyDown else { super.sendEvent(event); return }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command && key == "v" {
            if !event.isARepeat { owner.openFromClipboard() }
            return
        }
        if flags == .command && key == "c" {
            if !event.isARepeat { owner.copyURLs(from: self) }
            return
        }
        if discoveryErrorURLs != nil {
            guard !event.isARepeat else { return }
            switch (flags.isEmpty, event.keyCode) {
            case (true, 53): cancel()
            case (true, 36), (true, 76): retryDiscovery()
            default: super.sendEvent(event)
            }
            return
        }
        // On layouts such as AZERTY, Shift produces the digit on these number-row keys.
        let numberRow = [18, 19, 20, 21, 22, 23, 25, 26, 28, 29].contains(event.keyCode)
        let shiftedNumberRow = flags == .shift && numberRow
        if flags == .command {
            switch event.keyCode {
            case 126: owner.select(0, from: self)
            case 125: owner.select(owner.browsers.count - 1, from: self)
            case 36, 76:
                if !event.isARepeat { owner.chooseBrowser(owner.selectedIndex, from: self, privately: true) }
            default:
                if key == "." || key == "w" {
                    if !event.isARepeat { owner.cancelPicker(from: self) }
                } else if let number = digitByKeyCode[event.keyCode] ?? Int(key) ?? (numberRow ? event.characters(byApplyingModifiers: .shift).flatMap(Int.init) : nil),
                          (1...9).contains(number) {
                    if !event.isARepeat { owner.chooseBrowser(number - 1, from: self, privately: true) }
                } else { super.sendEvent(event) }
            }
        } else if flags == .option {
            switch event.keyCode {
            case 36, 76, 49:
                if !event.isARepeat { owner.chooseBrowser(owner.selectedIndex, from: self, alwaysOpen: true) }
            default:
                if let number = digitByKeyCode[event.keyCode] ?? Int(key), (1...9).contains(number) {
                    if !event.isARepeat { owner.chooseBrowser(number - 1, from: self, alwaysOpen: true) }
                } else { super.sendEvent(event) }
            }
        } else if flags == .control, ["n", "j", "p", "k"].contains(key) {
            owner.moveSelection(["n", "j"].contains(key) ? 1 : -1, from: self)
        } else if flags.isEmpty || shiftedNumberRow || (flags == .shift && event.keyCode == 48) {
            switch event.keyCode {
            case 53:
                if !event.isARepeat { owner.cancelPicker(from: self) }
            case 125: owner.moveSelection(1, from: self)
            case 126: owner.moveSelection(-1, from: self)
            case 48: owner.moveSelection(flags == .shift ? -1 : 1, from: self)
            case 115: owner.select(0, from: self)
            case 119: owner.select(owner.browsers.count - 1, from: self)
            case 36, 76, 49:
                if !event.isARepeat { owner.chooseBrowser(owner.selectedIndex, from: self) }
            default:
                let digit = shiftedNumberRow ? event.characters ?? "" : key
                if let number = Int(digit), (1...9).contains(number) {
                    if !event.isARepeat { owner.chooseBrowser(number - 1, from: self) }
                } else { super.sendEvent(event) }
            }
        } else { super.sendEvent(event) }
    }

    func animate(show: Bool, completion: @escaping () -> Void = {}) {
        let layer = contentView?.layer
        if PickerSpring.reduceMotion {
            layer?.removeAnimation(forKey: "pickerScale")
            alphaValue = show ? 1 : 0
            completion()
            return
        }
        let spring = show ? PickerSpring.appear : .dismiss
        let scale = spring.animation("transform.scale", from: show ? 0.96 : layer?.visibleScale ?? 1,
                                     to: show ? 1 : 0.97)
        layer?.animateScale([scale], duration: scale.duration, anchor: cursorAnchor)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = show ? 0.13 : 0.08
            context.timingFunction = PickerSpring.easeOut
            self.animator().alphaValue = show ? 1 : 0
        }, completionHandler: completion)
    }
}

class BrowserRowView: NSView {
    let index: Int
    let browser: Browser
    let icon = NSImageView()
    let name = label("", 13.5, .medium)
    let profilePill = NSView()
    let profileLabel = label("", 10.5, .medium, .controlAccentColor)
    let badge = NSView()
    let digit: NSTextField
    let returnHint = label("↵", 11, .medium, .secondaryLabelColor)
    var selected = false { didSet { if selected != oldValue { applyColors() } } }
    var privateMode = false { didSet { if privateMode != oldValue { applyColors() } } }
    var increaseContrast = false
    private var pressed = false { didSet { if pressed != oldValue { applyColors() } } }
    private var tracking: NSTrackingArea?
    override var mouseDownCanMoveWindow: Bool { false }

    init(browser: Browser, icon image: NSImage, index: Int) {
        self.index = index
        self.browser = browser
        digit = label(index < 9 ? "\(index + 1)" : "↵", 11, .semibold, .secondaryLabelColor)
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: 42))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        icon.image = image
        icon.imageScaling = .scaleProportionallyDown
        name.stringValue = browser.baseDisplayName
        name.lineBreakMode = .byTruncatingTail
        profilePill.wantsLayer = true
        profilePill.layer?.cornerRadius = 5
        profilePill.layer?.cornerCurve = .continuous
        profilePill.layer?.masksToBounds = true
        profilePill.isHidden = browser.badgeLabel == nil
        profileLabel.stringValue = browser.badgeLabel ?? ""
        profileLabel.lineBreakMode = .byTruncatingTail
        profilePill.addSubview(profileLabel)
        toolTip = browser.name
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 5
        badge.layer?.cornerCurve = .continuous
        badge.layer?.masksToBounds = true
        digit.frame = NSRect(x: 0, y: 3, width: 20, height: 14)
        digit.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        digit.alignment = .center
        badge.addSubview(digit)
        [icon, name, profilePill, returnHint, badge].forEach { addSubview($0) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(browser.name)
        setAccessibilityHelp(index < 9 ? "Press \(index + 1) to open" : nil)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private var inputPanel: PickerPanel? {
        guard let panel = window as? PickerPanel, panel.owner?.acceptsInput(from: panel) == true else { return nil }
        return panel
    }
    override func accessibilityPerformPress() -> Bool {
        guard let panel = inputPanel, let owner = panel.owner else { return false }
        owner.chooseBrowser(index, from: panel)
        return true
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    override func layout() {
        super.layout()
        let width = bounds.width
        let inset = min(8, width * 0.1)
        let badgeWidth: CGFloat = width >= 48 ? 20 : 0
        let badgeX = width - inset - badgeWidth
        let showsIconAndHint = width >= 156
        let nameX = inset + (showsIconAndHint ? 38 : 0)
        icon.frame = showsIconAndHint ? NSRect(x: inset, y: 7, width: 28, height: 28) : .zero
        badge.frame = badgeWidth > 0 ? NSRect(x: badgeX, y: 11, width: badgeWidth, height: 20) : .zero
        let hintX = badgeX - (showsIconAndHint ? 18 : 0)
        returnHint.frame = showsIconAndHint ? NSRect(x: hintX, y: 13, width: 12, height: 16) : .zero
        let available = max(0, hintX - nameX - min(14, inset + 6))
        func fittingWidth(_ field: NSTextField, height: CGFloat) -> CGFloat {
            ceil(field.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude, height: height)).width)
        }
        let pillWidth = profilePill.isHidden ? 0 : min(fittingWidth(profileLabel, height: 15) + 12, available * 0.55)
        let gap: CGFloat = pillWidth > 0 ? min(6, max(0, available - pillWidth)) : 0
        let nameWidth = profilePill.isHidden ? available
            : min(fittingWidth(name, height: 18), max(0, available - pillWidth - gap))
        name.frame = NSRect(x: nameX, y: 12, width: nameWidth, height: 18)
        profilePill.frame = NSRect(x: name.frame.maxX + gap, y: 12, width: pillWidth, height: 18)
        let pillInset = min(6, pillWidth / 2)
        profileLabel.frame = NSRect(x: pillInset, y: 1.5, width: max(0, pillWidth - 2 * pillInset), height: 15)
    }

    func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let fill = PickerDisplayOptions.selectionAlpha(dark: dark, increaseContrast: increaseContrast)
            let pressedFill = fill + (dark ? 0.06 : 0.045)
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(
                pressed ? pressedFill : selected ? fill : 0).cgColor
            layer?.borderWidth = selected ? 0.5 : 0
            layer?.borderColor = NSColor.labelColor.withAlphaComponent(
                increaseContrast ? 0.28 : (dark ? 0.12 : 0.07)).cgColor
            // Private mode tints the unselected keycaps with the accent; selected ones are already accent-filled.
            let accent = NSColor.controlAccentColor
            profilePill.layer?.backgroundColor = accent.withAlphaComponent(dark ? 0.22 : 0.12).cgColor
            profileLabel.textColor = accent
            badge.layer?.backgroundColor = selected ? accent.cgColor : privateMode
                ? accent.withAlphaComponent(dark ? 0.22 : 0.14).cgColor
                : NSColor.labelColor.withAlphaComponent(dark ? 0.07 : 0.045).cgColor
            badge.layer?.borderWidth = selected ? 0 : 0.5
            badge.layer?.borderColor = (privateMode ? accent.withAlphaComponent(dark ? 0.55 : 0.45)
                : NSColor.labelColor.withAlphaComponent(dark ? 0.13 : 0.10)).cgColor
            digit.textColor = selected ? .alternateSelectedControlTextColor : privateMode ? accent : .secondaryLabelColor
            badge.isHidden = index >= 9 && !selected
            returnHint.isHidden = !selected || index >= 9
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking = tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
            .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) {
        if let panel = inputPanel { panel.owner?.hover(index, from: panel) }
    }
    override func mouseMoved(with event: NSEvent) {
        if let panel = inputPanel { panel.owner?.hover(index, from: panel) }
    }
    override func mouseDown(with event: NSEvent) {
        guard let panel = inputPanel else { return }
        panel.owner?.select(index, from: panel)
        setPressed(true)
    }
    override func mouseDragged(with event: NSEvent) {
        guard inputPanel != nil else { return }
        setPressed(bounds.contains(convert(event.locationInWindow, from: nil)))
    }
    override func mouseUp(with event: NSEvent) {
        guard let panel = inputPanel else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        setPressed(false)
        if inside { panel.owner?.chooseBrowser(index, from: panel, privately: event.modifierFlags.contains(.command),
                                             alwaysOpen: event.modifierFlags.contains(.option)) }
    }

    private func setPressed(_ value: Bool) {
        guard pressed != value else { return }
        pressed = value
        guard let layer = layer else { return }
        if PickerSpring.reduceMotion {
            layer.removeAnimation(forKey: "pickerScale")
            return
        }
        let scale = PickerSpring.press.animation("transform.scale", from: layer.visibleScale,
                                                 to: value ? 0.97 : 1)
        layer.animateScale([scale], duration: scale.duration, hold: value)
    }

    func resetPress() {
        pressed = false
        layer?.removeAnimation(forKey: "pickerScale")
    }
}

class FlippedView: NSView { override var isFlipped: Bool { true } }

class CommandSheet: NSView {
    let header = NSView()
    let link = symbol("link", 13, .secondaryLabelColor)
    let host = label("", 13, .semibold)
    let suffix = label("", 11, .regular, .secondaryLabelColor)
    let ruleCapsule = NSView()
    let rulePin = symbol("pin.fill", 9, .systemOrange)
    let ruleText = label("Always", 11, .semibold, .systemOrange)
    let privateCapsule = NSView()
    let privateLock = symbol("lock.fill", 9, .controlAccentColor)
    let privateText = label("Private", 11, .semibold, .controlAccentColor)
    let batch = NSView()
    let batchText = label("", 11, .semibold, .controlAccentColor)
    let errorBanner = NSView()
    let warning = symbol("exclamationmark.triangle.fill", 11, .systemRed)
    let errorText = label("", 11.5, .medium, .systemRed)
    let topDivider = NSView(), bottomDivider = NSView(), topHighlight = NSView()
    let scroll = NSScrollView()
    let document = FlippedView()
    let footer = NSView()
    let contentHost = FlippedView()
    private static let defaultOpenHint = "↑↓  ↵ Open · ⌘C Copy"
    private static let privateOpenHint = "⌘ Private · ↵ Open · ⌘C Copy"
    let openHint = label(defaultOpenHint, 10.5, .medium, .tertiaryLabelColor)
    let cancelHint = label("esc Cancel", 10.5, .medium, .tertiaryLabelColor)
    private var discoveryButtons: [NSButton] = []
    private var glassBackdrop: NSView?
    private var displayOptions = PickerDisplayOptions()
    private var icons: [URL: NSImage] = [:]
    private var displayedURLs: [URL] = []
    private var batchPopOpacity: CGFloat?
    private(set) var rows: [BrowserRowView] = []
    private(set) var hasError = false
    private(set) var isPrivate = false
    private(set) var isAlwaysOpen = false
    private var alwaysOpenModifier = false
    private var hasWebHost: Bool {
        guard let first = displayedURLs.first else { return false }
        return ["http", "https"].contains(first.scheme?.lowercased() ?? "") && !(first.host ?? "").isEmpty
    }
    var heightLimit = CGFloat.greatestFiniteMagnitude {
        didSet { if heightLimit != oldValue { needsLayout = true } }
    }
    override var isFlipped: Bool { true }
    var chromeHeight: CGFloat { hasError ? 120 : 92 }
    // Compress the surrounding layout only when even one full row won't fit.
    private var chromeScale: CGFloat { min(1, heightLimit / (chromeHeight + 42)) }
    private var listHeight: CGFloat { max(0, CGFloat(rows.count * 44 - 2)) }
    private var viewportHeight: CGFloat {
        min(rows.count > 9 ? 373 : listHeight, heightLimit - chromeHeight * chromeScale)
    }
    var sheetHeight: CGFloat { chromeHeight * chromeScale + viewportHeight }
    private var textInset: CGFloat { min(14, bounds.width * 0.1) }

    private func updateBackdrop() {
        if #available(macOS 26.0, *), let glass = glassBackdrop as? NSGlassEffectView {
            glass.contentView = nil
        }
        contentHost.removeFromSuperview()
        glassBackdrop?.removeFromSuperview()
        glassBackdrop = nil

        func pin(_ view: NSView, inside container: NSView) {
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }

        if !displayOptions.reduceTransparency && !renderWithoutGlass {
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                addSubview(glass)
                pin(glass, inside: self)
                glassBackdrop = glass
                configureGlass()
                glass.contentView = contentHost
                pin(contentHost, inside: glass)
                return
            }

            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            addSubview(effect)
            pin(effect, inside: self)
            glassBackdrop = effect
        }

        addSubview(contentHost)
        pin(contentHost, inside: self)
    }

    private func configureGlass() {
        if #available(macOS 26.0, *), let glass = glassBackdrop as? NSGlassEffectView {
            glass.style = .regular
            glass.cornerRadius = Look.cornerRadius
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                glass.tintColor = NSColor.windowBackgroundColor.withAlphaComponent(dark ? 0.24 : 0.30)
            }
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        updateBackdrop()
        [header, topDivider, errorBanner, scroll, bottomDivider, footer, topHighlight].forEach { contentHost.addSubview($0) }
        [link, host, suffix, privateCapsule, ruleCapsule, batch].forEach { header.addSubview($0) }
        host.lineBreakMode = .byTruncatingMiddle
        suffix.lineBreakMode = .byTruncatingMiddle
        ruleCapsule.wantsLayer = true
        ruleCapsule.layer?.cornerRadius = 10
        ruleCapsule.layer?.cornerCurve = .continuous
        ruleCapsule.isHidden = true
        ruleCapsule.addSubview(rulePin)
        ruleCapsule.addSubview(ruleText)
        privateCapsule.wantsLayer = true
        privateCapsule.layer?.cornerRadius = 10
        privateCapsule.layer?.cornerCurve = .continuous
        privateCapsule.isHidden = true
        privateText.setAttributedText("Private", kern: 0.12)
        privateCapsule.addSubview(privateLock)
        privateCapsule.addSubview(privateText)
        batch.wantsLayer = true
        batch.layer?.cornerRadius = 10
        batch.layer?.cornerCurve = .continuous
        batch.isHidden = true
        batchText.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        batch.addSubview(batchText)
        errorBanner.wantsLayer = true
        errorBanner.layer?.cornerCurve = .continuous
        errorBanner.alphaValue = 0
        errorBanner.isHidden = true
        [warning, errorText].forEach { errorBanner.addSubview($0) }
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.focusRingType = .none
        scroll.contentView.drawsBackground = false
        scroll.documentView = document
        footer.addSubview(openHint)
        footer.addSubview(cancelHint)
        openHint.setAttributedText(Self.defaultOpenHint, kern: 0.12)
        cancelHint.alignment = .right
        cancelHint.setAttributedText("esc Cancel", kern: 0.12)
        applyColors()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsDidChange(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func displayOptionsDidChange(_ notification: Notification) {
        let refresh = { [weak self] in
            guard let self = self, self.window?.isVisible == true else { return }
            self.refreshDisplayOptions()
        }
        if Thread.isMainThread { refresh() }
        else { DispatchQueue.main.async(execute: refresh) }
    }

    func refreshDisplayOptions() {
        let options = PickerDisplayOptions()
        let backdropChanged = displayOptions.reduceTransparency != options.reduceTransparency
        displayOptions = options
        if backdropChanged { updateBackdrop() }
        applyColors()
        rows.forEach {
            $0.increaseContrast = options.increaseContrast
            $0.applyColors()
        }
    }

    func applyAppearance() { configureGlass() }

    func updateBrowsers(_ browsers: [Browser]) {
        guard !rows.elementsEqual(browsers, by: { $0.browser == $1 }) else { return }
        rows.forEach { $0.removeFromSuperview() }
        rows = browsers.enumerated().map { index, browser in
            let icon = icons[browser.url] ?? NSWorkspace.shared.icon(forFile: browser.url.path)
            icons[browser.url] = icon
            let row = BrowserRowView(browser: browser, icon: icon, index: index)
            row.frame.origin.y = CGFloat(index * 44)
            row.increaseContrast = displayOptions.increaseContrast
            row.privateMode = isPrivate
            document.addSubview(row)
            return row
        }
        needsLayout = true
    }

    func setDiscoveryError(_ visible: Bool, for panel: PickerPanel) {
        if visible && discoveryButtons.isEmpty {
            discoveryButtons = [
                NSButton(title: "Cancel", target: panel, action: #selector(PickerPanel.cancel)),
                NSButton(title: "Retry", target: panel, action: #selector(PickerPanel.retryDiscovery))
            ]
            for button in discoveryButtons {
                button.bezelStyle = .rounded
                button.controlSize = .small
                footer.addSubview(button)
            }
        }
        if openHint.isHidden != visible {
            openHint.isHidden = visible
            cancelHint.isHidden = visible
            discoveryButtons.forEach { $0.isHidden = !visible }
        }
        if visible {
            setError("No browsers found. Install one, then retry.",
                     toolTip: "Install a browser in /Applications or ~/Applications, then retry.")
        } else {
            setError(nil)
        }
    }

    func setError(_ message: String?, toolTip: String? = nil) {
        let show = message != nil
        guard show || hasError else { return }
        if hasError != show {
            hasError = show
            needsLayout = true
        }
        if let message = message {
            errorText.stringValue = message
            errorBanner.toolTip = toolTip
            animateError(show: true)
        } else {
            errorBanner.layer?.removeAnimation(forKey: "errorTransition")
            errorBanner.alphaValue = 0
            errorBanner.isHidden = true
            errorBanner.toolTip = nil
        }
    }

    func animateError(show: Bool) {
        guard hasError, let layer = errorBanner.layer else { return }
        let target: CGFloat = show ? 1 : 0
        let opacity = errorBanner.alphaValue
        if PickerSpring.reduceMotion {
            layer.removeAnimation(forKey: "errorTransition")
            errorBanner.alphaValue = target
            errorBanner.isHidden = !show
            return
        }
        if show { errorBanner.isHidden = false }
        guard opacity != target else { return }
        let start = layer.animation(forKey: "errorTransition") == nil
            ? opacity : CGFloat(layer.presentation()?.opacity ?? Float(opacity))
        errorBanner.alphaValue = target
        let fade = PickerSpring.appear.animation("opacity", from: start, to: target)
        // The content host is flipped, so a positive offset places the banner 4 pt lower.
        let startOffset = layer.animation(forKey: "errorTransition") == nil
            ? (show ? CGFloat(4) : 0) : (layer.presentation()?.position.y ?? layer.position.y) - layer.position.y
        let offset = PickerSpring.appear.animation("position.y", from: startOffset, to: show ? 0 : 4)
        offset.isAdditive = true
        let group = CAAnimationGroup()
        group.animations = [fade, offset]
        group.duration = fade.duration
        layer.add(group, forKey: "errorTransition")
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }
    func applyColors() {
        configureGlass()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let opaque = displayOptions.reduceTransparency || renderWithoutGlass
            let border = NSColor.labelColor.withAlphaComponent(displayOptions.borderAlpha(dark: dark)).cgColor
            layer?.backgroundColor = opaque ? NSColor.windowBackgroundColor.cgColor : nil
            layer?.borderColor = border
            if renderWithoutGlass {
                contentHost.wantsLayer = true
                contentHost.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                contentHost.layer?.cornerRadius = Look.cornerRadius
                contentHost.layer?.cornerCurve = .continuous
                contentHost.layer?.masksToBounds = true
                contentHost.layer?.borderWidth = 0.5
                contentHost.layer?.borderColor = border
            } else {
                contentHost.layer?.backgroundColor = nil
                contentHost.layer?.borderWidth = 0
            }
            [topDivider, bottomDivider].forEach {
                $0.wantsLayer = true; $0.layer?.backgroundColor = NSColor.separatorColor.cgColor
            }
            topHighlight.wantsLayer = true
            topHighlight.layer?.backgroundColor = NSColor.white.withAlphaComponent(dark ? 0.16 : 0.45).cgColor
            batch.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(dark ? 0.22 : 0.14).cgColor
            ruleCapsule.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(dark ? 0.22 : 0.14).cgColor
            privateCapsule.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(dark ? 0.22 : 0.14).cgColor
            errorBanner.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(dark ? 0.20 : 0.13).cgColor
        }
    }

    func update(urls: [URL], presenting: Bool = false) {
        let urlsChanged = displayedURLs != urls
        guard urlsChanged || presenting else { return }
        if urls.count >= 2, presenting || displayedURLs.count != urls.count {
            batchPopOpacity = presenting || batch.isHidden ? 0 : 0.75
        }
        batch.isHidden = urls.count < 2
        if urlsChanged {
            displayedURLs = urls
            updateURLLabels(urls)
            setModifiers(privateOn: isPrivate, alwaysOpenOn: alwaysOpenModifier, presenting: presenting)
        }
        if !needsLayout { layoutHeader() }
    }

    func setPrivate(_ on: Bool, presenting: Bool = false) {
        setModifiers(privateOn: on, alwaysOpenOn: isAlwaysOpen, presenting: presenting)
    }

    func setModifiers(privateOn: Bool, alwaysOpenOn: Bool, presenting: Bool = false) {
        alwaysOpenModifier = alwaysOpenOn
        let effectiveAlways = !privateOn && alwaysOpenOn && hasWebHost
        guard privateOn != isPrivate || effectiveAlways != isAlwaysOpen || presenting else { return }
        isPrivate = privateOn
        isAlwaysOpen = effectiveAlways
        privateCapsule.isHidden = !privateOn
        ruleCapsule.isHidden = !effectiveAlways
        let hint = privateOn ? Self.privateOpenHint
            : effectiveAlways ? "⌥ Always open host · ↵ Open" : Self.defaultOpenHint
        openHint.setAttributedText(hint, kern: 0.12)
        openHint.textColor = privateOn ? .controlAccentColor : effectiveAlways ? .systemOrange : .tertiaryLabelColor
        rows.forEach { $0.privateMode = privateOn }
        if !needsLayout { layoutHeader() }
    }

    private func updateURLLabels(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let web = ["http", "https"].contains(first.scheme?.lowercased() ?? "") && first.host != nil
        host.stringValue = web ? first.host! + (first.port.map { ":\($0)" } ?? "") : first.absoluteString
        host.font = .systemFont(ofSize: 13, weight: web ? .semibold : .medium)
        var path = first.path == "/" ? "" : first.path
        if let query = first.query { path += "?" + query }
        if let fragment = first.fragment { path += "#" + fragment }
        let otherHosts = urls.dropFirst().compactMap(\.host).filter { $0 != first.host }
        var seen = Set<String>()
        let unique = otherHosts.filter { seen.insert($0).inserted }
        suffix.stringValue = unique.isEmpty ? (web ? path : "") : "+ " + unique.joined(separator: ", ")
        suffix.lineBreakMode = unique.isEmpty ? .byTruncatingMiddle : .byTruncatingTail
        suffix.isHidden = suffix.stringValue.isEmpty
        header.toolTip = urls.map(\.absoluteString).joined(separator: "\n")
        batchText.setAttributedText("\(urls.count) links", kern: 0.12)
    }

    private func pop(_ badge: NSView, fromOpacity opacity: CGFloat) {
        guard !badge.isHidden, let layer = badge.layer else { return }
        layer.removeAnimation(forKey: "badgeOpacity")
        if PickerSpring.reduceMotion {
            layer.removeAnimation(forKey: "pickerScale")
            return
        }
        let scale = PickerSpring.badge.animation("transform.scale", from: 0.95, to: 1)
        layer.animateScale([scale], duration: scale.duration)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity
        fade.toValue = 1
        fade.duration = 0.12
        fade.timingFunction = PickerSpring.easeOut
        layer.add(fade, forKey: "badgeOpacity")
    }

    func layoutHeader() {
        let right = bounds.width - textInset
        let height = header.bounds.height
        let showsLink = bounds.width >= 96 && height >= 16
        let textX = textInset + (showsLink ? 24 : 0)
        link.frame = showsLink ? NSRect(x: textInset, y: (height - 16) / 2, width: 16, height: 16) : .zero
        let pillHeight = min(20, height)
        let pillTextHeight = min(14, pillHeight)
        func fittingWidth(_ field: NSTextField, height: CGFloat) -> CGFloat {
            ceil(field.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude, height: height)).width)
        }
        let width = batch.isHidden ? 0 : min(fittingWidth(batchText, height: pillTextHeight) + 14, (right - textX) / 2)
        batch.frame = NSRect(x: right - width, y: (height - pillHeight) / 2, width: width, height: pillHeight)
        let pillInset = min(7, width / 2)
        batchText.frame = NSRect(x: pillInset, y: (pillHeight - pillTextHeight) / 2,
                                width: width - 2 * pillInset, height: pillTextHeight)
        let textWidth = max(0, (batch.isHidden ? right : batch.frame.minX - 8) - textX)
        let activeCapsule = isPrivate ? privateCapsule : ruleCapsule
        let activeIcon = isPrivate ? privateLock : rulePin
        let activeText = isPrivate ? privateText : ruleText
        let lockWidth: CGFloat = 10
        let idealCapsuleWidth = fittingWidth(activeText, height: pillTextHeight) + lockWidth + 3 + 2 * 7
        let minHostWidth = min(40, textWidth * 0.4)
        let capsuleWidth = activeCapsule.isHidden ? 0
            : min(idealCapsuleWidth, max(0, textWidth - minHostWidth - 6))
        let capsuleGap: CGFloat = capsuleWidth > 0 ? min(6, max(0, textWidth - capsuleWidth)) : 0
        let hostHeight = min(17, height)
        let hostWidth = capsuleWidth == 0 ? textWidth
            : min(fittingWidth(host, height: hostHeight), max(0, textWidth - capsuleWidth - capsuleGap))
        let showsSuffix = !suffix.isHidden && height >= 34
        host.frame = NSRect(x: textX, y: showsSuffix ? (height - 34) / 2 + 18 : (height - hostHeight) / 2,
                            width: hostWidth, height: hostHeight)
        privateCapsule.frame = .zero
        ruleCapsule.frame = .zero
        activeCapsule.frame = NSRect(x: host.frame.maxX + capsuleGap, y: host.frame.midY - pillHeight / 2,
                                      width: capsuleWidth, height: pillHeight)
        let capsuleInset = min(7, capsuleWidth / 2)
        let lockHeight = min(12, pillHeight)
        activeIcon.frame = NSRect(x: capsuleInset, y: (pillHeight - lockHeight) / 2,
                                   width: max(0, min(lockWidth, capsuleWidth - 2 * capsuleInset)), height: lockHeight)
        let privateTextX = activeIcon.frame.maxX + 3
        activeText.frame = NSRect(x: privateTextX, y: (pillHeight - pillTextHeight) / 2,
                                   width: max(0, capsuleWidth - capsuleInset - privateTextX), height: pillTextHeight)
        suffix.frame = showsSuffix ? NSRect(x: textX, y: (height - 34) / 2 + 2, width: textWidth, height: 14) : .zero
        if let opacity = batchPopOpacity {
            batchPopOpacity = nil
            pop(batch, fromOpacity: opacity)
        }
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let headerHeight = 54 * chromeScale
        let errorHeight = hasError ? 28 * chromeScale : 0
        let listPadding = 6 * chromeScale
        let footerHeight = 26 * chromeScale
        let dividerHeight = 0.5 * chromeScale
        topHighlight.frame = NSRect(x: 0, y: 0, width: width, height: 0.5)
        header.frame = NSRect(x: 0, y: 0, width: width, height: headerHeight)
        topDivider.frame = NSRect(x: 0, y: headerHeight - dividerHeight, width: width, height: dividerHeight)
        errorBanner.frame = NSRect(x: 0, y: headerHeight, width: width, height: errorHeight)
        let showsWarning = width >= 96 && errorHeight >= 14
        warning.frame = showsWarning ? NSRect(x: textInset, y: (errorHeight - 14) / 2, width: 14, height: 14) : .zero
        let errorX = textInset + (showsWarning ? 20 : 0)
        let errorTextHeight = min(16, errorHeight)
        errorText.frame = NSRect(x: errorX, y: (errorHeight - errorTextHeight) / 2,
                                 width: width - textInset - errorX, height: errorTextHeight)
        let listInset = min(6, width * 0.1)
        let listWidth = width - 2 * listInset
        let listTop = headerHeight + errorHeight + listPadding
        scroll.hasVerticalScroller = viewportHeight < listHeight
        scroll.frame = NSRect(x: listInset, y: listTop, width: listWidth, height: viewportHeight)
        document.frame.size = NSSize(width: listWidth, height: listHeight)
        for row in rows where row.frame.width != listWidth {
            row.frame.size.width = listWidth
            row.needsLayout = true
        }
        let footerY = listTop + viewportHeight + listPadding
        bottomDivider.frame = NSRect(x: 0, y: footerY, width: width, height: dividerHeight)
        footer.frame = NSRect(x: 0, y: footerY, width: width, height: footerHeight)
        let hintHeight = min(14, footerHeight)
        let hintY = (footerHeight - hintHeight) / 2
        let cancelWidth = min(90, width / 2 - textInset)
        let openWidth = min(220, max(0, width - cancelWidth - 2 * textInset - 8))
        openHint.frame = NSRect(x: textInset, y: hintY, width: openWidth, height: hintHeight)
        cancelHint.frame = NSRect(x: width - textInset - cancelWidth, y: hintY, width: cancelWidth, height: hintHeight)
        let buttonWidth = min(72, width / 2 - textInset)
        let buttonHeight = min(22, footerHeight)
        for (index, button) in discoveryButtons.enumerated() {
            button.frame = NSRect(x: width - textInset - CGFloat(discoveryButtons.count - index) * buttonWidth,
                                  y: (footerHeight - buttonHeight) / 2, width: buttonWidth, height: buttonHeight)
        }
        layoutHeader()
    }
}

