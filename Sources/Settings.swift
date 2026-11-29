import AppKit
import SwiftUI

final class BrowserPreferences: ObservableObject {
    @Published private(set) var browsers: [Browser] = []
    @Published private(set) var disabledBrowsers: Set<String> = []
    private var defaultOrder: [Browser] = []
    private let defaults = UserDefaults.standard
    private static let iconLock = NSLock()
    private static var iconCache: [URL: NSImage] = [:]

    static func icon(for url: URL) -> NSImage {
        iconLock.lock()
        if let cached = iconCache[url] {
            iconLock.unlock()
            return cached
        }
        iconLock.unlock()

        let image = NSWorkspace.shared.icon(forFile: url.path)
        iconLock.lock()
        if let existing = iconCache[url] {
            iconLock.unlock()
            return existing
        }
        iconCache[url] = image
        iconLock.unlock()
        return image
    }

    var enabledBrowsers: [Browser] {
        browsers.filter { !disabledBrowsers.contains($0.id) }
    }

    func browser(for id: String) -> Browser? { browsers.first { $0.id == id } }

    func loadCached() -> Bool {
        guard let data = defaults.data(forKey: "cachedBrowsers"),
              let cached = try? JSONDecoder().decode([Browser].self, from: data) else { return false }
        let valid = cached.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        guard !valid.isEmpty else { return false }
        reconcile(with: valid, persistCache: false)
        return true
    }

    func reconcile(with installed: [Browser]) {
        reconcile(with: installed, persistCache: true)
    }

    private func reconcile(with installed: [Browser], persistCache: Bool) {
        if persistCache, let data = try? JSONEncoder().encode(installed),
           defaults.data(forKey: "cachedBrowsers") != data {
            defaults.set(data, forKey: "cachedBrowsers")
        }
        let byID = Dictionary(installed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let preferred = ["com.apple.Safari", "com.microsoft.edgemac",
                         "com.brave.Browser", "com.google.Chrome", "com.operasoftware.Opera"]
        var orderedDefaults: [Browser] = []
        for bundleID in preferred {
            let matches = installed.filter { !$0.isNonBrowser && $0.bundleID == bundleID }
            orderedDefaults.append(contentsOf: matches.filter { $0.profile == nil })
            orderedDefaults.append(contentsOf: matches.filter { $0.profile != nil })
        }
        orderedDefaults.append(contentsOf: installed.filter { !$0.isNonBrowser && !preferred.contains($0.bundleID) })
        orderedDefaults.append(contentsOf: installed.filter { $0.isNonBrowser })
        defaultOrder = orderedDefaults
        let explicitlyEnabled = Set(defaults.stringArray(forKey: "explicitlyEnabledBrowsers") ?? [])
        var seen = Set<String>()
        let savedOrder = defaults.stringArray(forKey: "browserOrder") ?? []
        let seeds = savedOrder + orderedDefaults.map(\.id)
        let discoveredOrder = seeds.compactMap { id in
            byID[id].flatMap { seen.insert(id).inserted ? $0 : nil }
        }
        let order = discoveredOrder.filter { !$0.isNonBrowser } + discoveredOrder.filter { $0.isNonBrowser }
        saveOrder(order)

        let savedDisabled = defaults.stringArray(forKey: "disabledBrowsers") ?? []
        var disabled = Set(savedDisabled.filter { byID[$0] != nil })
        for browser in installed where browser.isNonBrowser && !explicitlyEnabled.contains(browser.id) {
            disabled.insert(browser.id)
        }
        saveDisabled(disabled)
    }

    func move(from offsets: IndexSet, to destination: Int) {
        var order = browsers
        order.move(fromOffsets: offsets, toOffset: destination)
        saveOrder(order)
    }

    func resetOrder() { saveOrder(defaultOrder) }

    func setEnabled(_ enabled: Bool, for id: String) {
        if browser(for: id)?.isNonBrowser == true {
            var explicitlyEnabled = Set(defaults.stringArray(forKey: "explicitlyEnabledBrowsers") ?? [])
            if enabled { explicitlyEnabled.insert(id) }
            else { explicitlyEnabled.remove(id) }
            defaults.set(explicitlyEnabled.sorted(), forKey: "explicitlyEnabledBrowsers")
        }
        var disabled = disabledBrowsers
        if enabled { disabled.remove(id) }
        else { disabled.insert(id) }
        saveDisabled(disabled)
    }

    private func saveOrder(_ order: [Browser]) {
        let ids = order.map(\.id)
        if defaults.stringArray(forKey: "browserOrder") != ids {
            defaults.set(ids, forKey: "browserOrder")
        }
        if browsers != order { browsers = order }
    }

    private func saveDisabled(_ disabled: Set<String>) {
        let ids = disabled.sorted()
        if defaults.stringArray(forKey: "disabledBrowsers") != ids {
            defaults.set(ids, forKey: "disabledBrowsers")
        }
        if disabledBrowsers != disabled { disabledBrowsers = disabled }
    }
}

func makeSettingsWindow(preferences: BrowserPreferences, rememberFrame: Bool = true,
                        openRules: @escaping () -> Void = {},
                        openClipboard: @escaping () -> Void = {}) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: PickySettingsView.size),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "Picky Settings"
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: PickySettingsView(preferences: preferences, openRules: openRules,
                                                                openClipboard: openClipboard))
    if rememberFrame {
        let frameName = "Picky Settings"
        if !window.setFrameUsingName(frameName) { window.center() }
        window.setFrameAutosaveName(frameName)
    }
    window.setContentSize(PickySettingsView.size)
    return window
}

struct TactileButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let hPad: CGFloat = controlSize == .small ? 10 : 12
        let vPad: CGFloat = controlSize == .small ? 4 : 5.5
        let pressed = configuration.isPressed && isEnabled

        configuration.label
            .font(controlSize == .small ? .callout : .body)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .background(
                shape.fill(prominent ? Color.accentColor : Color.primary.opacity(0.06))
            )
            .overlay(
                shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
            .contentShape(shape)
            .scaleEffect(reduceMotion ? 1.0 : (pressed ? 0.97 : 1.0))
            .opacity(isEnabled ? (pressed ? 0.90 : 1.0) : 0.45)
            .animation(
                reduceMotion ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.14),
                value: pressed
            )
    }
}

extension View {
    func surfaceCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return padding(12)
            .background(shape.fill(Color.primary.opacity(0.035)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
    }
}

private struct DefaultBrowserStatus: Equatable {
    let httpHandler: URL?
    let httpsHandler: URL?

    static func current() -> Self {
        Self(
            httpHandler: URL(string: "http://example.com").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) },
            httpsHandler: URL(string: "https://example.com").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
        )
    }

    var isDefault: Bool {
        Self.isCurrentApp(httpHandler) && Self.isCurrentApp(httpsHandler)
    }

    var detail: String {
        if isDefault { return "Picky handles http and https links." }
        let httpName = Self.handlerName(for: httpHandler)
        let httpsName = Self.handlerName(for: httpsHandler)
        if httpName == httpsName {
            return httpName.map { "Current handler: \($0)" } ?? "No default browser set."
        }
        return "http: \(httpName ?? "None") · https: \(httpsName ?? "None")"
    }

    private static func isCurrentApp(_ url: URL?) -> Bool {
        guard let url = url else { return false }
        if url.resolvingSymlinksInPath().path == Bundle.main.bundleURL.resolvingSymlinksInPath().path {
            return true
        }
        if let appID = Bundle.main.bundleIdentifier,
           let handlerID = Bundle(url: url)?.bundleIdentifier {
            return handlerID == appID
        }
        return false
    }

    private static func handlerName(for url: URL?) -> String? {
        guard let url = url else { return nil }
        let bundle = Bundle(url: url)
        return bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
    }
}

private struct PickySettingsView: View {
    static let size = NSSize(width: 440, height: 650)
    static var appIcon: NSImage {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) { return image }
        return NSApp.applicationIconImage
    }

    @ObservedObject var preferences: BrowserPreferences
    let openRules: () -> Void
    let openClipboard: () -> Void
    @AppStorage("unwrapRedirects") private var unwrapRedirects = true
    @AppStorage("stripTracking") private var stripTracking = true
    @AppStorage("forceHTTPS") private var forceHTTPS = false
    @State private var defaultStatus = DefaultBrowserStatus.current()
    @State private var isSettingDefault = false
    @State private var registrationError: String?

    var body: some View {
        let shortcutNumbers = Dictionary(
            uniqueKeysWithValues: preferences.enabledBrowsers.prefix(9).enumerated().map { ($1.id, $0 + 1) }
        )

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: PickySettingsView.appIcon)
                    .resizable()
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Picky")
                        .font(.title2.weight(.semibold))
                        .tracking(-0.35)
                    Text("Choose the browsers the picker offers, in order.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default browser").font(.headline)
                        Text(defaultStatus.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if defaultStatus.isDefault {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                            Text("Active")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                        .fixedSize()
                    } else {
                        Button("Set as default browser", action: setAsDefaultBrowser)
                            .buttonStyle(TactileButtonStyle(prominent: true))
                            .disabled(isSettingDefault)
                            .fixedSize()
                    }
                }
                if let registrationError = registrationError {
                    Text(registrationError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .surfaceCard()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Browsers").font(.headline)
                    Spacer()
                    Button("Rescan") {
                        preferences.reconcile(with: AppDelegate.installedBrowserModels())
                    }
                    .buttonStyle(TactileButtonStyle())
                    Button("Reset order", action: preferences.resetOrder)
                        .buttonStyle(TactileButtonStyle())
                        .disabled(preferences.browsers.isEmpty)
                }
                .controlSize(.small)

                List {
                    ForEach(preferences.browsers) { browser in
                        let enabled = !preferences.disabledBrowsers.contains(browser.id)
                        Toggle(isOn: Binding(
                            get: { enabled },
                            set: { preferences.setEnabled($0, for: browser.id) }
                        )) {
                            HStack(spacing: 10) {
                                Image(nsImage: BrowserPreferences.icon(for: browser.url))
                                    .resizable()
                                    .frame(width: 20, height: 20)
                                    .accessibilityHidden(true)
                                Text(browser.baseDisplayName)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                if let badge = browser.badgeLabel {
                                    Text(badge)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 6)
                                if let number = shortcutNumbers[browser.id] {
                                    Text("\(number)")
                                        .font(.caption2.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 20, height: 20)
                                        .background(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(Color.primary.opacity(0.06))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                                        )
                                        .accessibilityHidden(true)
                                }
                            }
                            .opacity(enabled ? 1 : 0.45)
                        }
                        .toggleStyle(.switch)
                        .tint(.accentColor)
                        .help(browser.name)
                        .padding(.vertical, 3)
                    }
                    .onMove(perform: preferences.move)
                }
                .listStyle(.inset)
                .accessibilityLabel("Browsers")
                .overlay {
                    if preferences.browsers.isEmpty {
                        VStack(spacing: 4) {
                            Text("No browsers found")
                                .font(.subheadline.weight(.medium))
                            Text("Install a browser in /Applications and click Rescan.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding()
                    }
                }

                HStack(alignment: .center, spacing: 8) {
                    Text("Drag to reorder or toggle off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open clipboard", action: openClipboard)
                        .buttonStyle(TactileButtonStyle())
                        .controlSize(.small)
                    Button("Rules…", action: openRules)
                        .buttonStyle(TactileButtonStyle())
                        .controlSize(.small)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Links").font(.headline)
                linkSwitch("Unwrap redirect links",
                           detail: "Extracts target URLs from Google, SafeLinks, Facebook and similar wrappers.", isOn: $unwrapRedirects)
                linkSwitch("Strip tracking parameters",
                           detail: "Removes utm_*, fbclid, gclid and similar before opening.", isOn: $stripTracking)
                linkSwitch("Force HTTPS", detail: "Opens http:// links as https://.", isOn: $forceHTTPS)
            }
            .surfaceCard()
        }
        .padding(20)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear(perform: refreshDefaultStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshDefaultStatus()
        }
    }

    private func refreshDefaultStatus() {
        defaultStatus = DefaultBrowserStatus.current()
        if defaultStatus.isDefault { registrationError = nil }
    }

    private func setAsDefaultBrowser() {
        guard !isSettingDefault else { return }
        isSettingDefault = true
        registrationError = nil
        let appURL = Bundle.main.bundleURL
        NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: "http") { httpError in
            DispatchQueue.main.async {
                NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: "https") { httpsError in
                    DispatchQueue.main.async {
                        isSettingDefault = false
                        refreshDefaultStatus()
                        let messages = [httpError, httpsError].compactMap { $0?.localizedDescription }
                        var seen = Set<String>()
                        let unique = messages.filter { seen.insert($0).inserted }
                        registrationError = unique.isEmpty ? nil : unique.joined(separator: " ")
                    }
                }
            }
        }
    }

    private func linkSwitch(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .tint(.accentColor)
                .labelsHidden()
        }
    }
}

