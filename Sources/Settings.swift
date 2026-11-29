import AppKit
import SwiftUI

final class BrowserPreferences: ObservableObject {
    @Published private(set) var browsers: [Browser] = []
    @Published private(set) var disabledBrowsers: Set<String> = []
    private var defaultOrder: [Browser] = []
    private let defaults = UserDefaults.standard
    private static let icons = LockedCache<URL, NSImage>()
    static func icon(for url: URL) -> NSImage { icons.value(for: url) { NSWorkspace.shared.icon(forFile: url.path) } }
    var enabledBrowsers: [Browser] { browsers.filter { !disabledBrowsers.contains($0.id) } }
    func browser(for id: String) -> Browser? { browsers.first { $0.id == id } }

    func loadCached() -> Bool {
        guard let data = defaults.data(forKey: "cachedBrowsers"), let cached = try? JSONDecoder().decode([Browser].self, from: data) else { return false }
        let valid = cached.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        guard !valid.isEmpty else { return false }
        reconcile(with: valid, persistCache: false); return true
    }
    func reconcile(with installed: [Browser]) { reconcile(with: installed, persistCache: true) }
    private func reconcile(with installed: [Browser], persistCache: Bool) {
        if persistCache, let data = try? JSONEncoder().encode(installed), defaults.data(forKey: "cachedBrowsers") != data { defaults.set(data, forKey: "cachedBrowsers") }
        let byID = Dictionary(installed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let preferred = ["com.apple.Safari", "com.microsoft.edgemac", "com.brave.Browser", "com.google.Chrome", "com.operasoftware.Opera"]
        func rank(_ b: Browser, _ i: Int) -> (Int, Int, Int, Int) { let p = preferred.firstIndex(of: b.bundleID); return (b.isNonBrowser ? 1 : 0, p ?? preferred.count, p != nil && b.profile != nil ? 1 : 0, i) }
        defaultOrder = installed.enumerated().sorted { rank($0.element, $0.offset) < rank($1.element, $1.offset) }.map(\.element)
        var seen = Set<String>()
        let discovered = ((defaults.stringArray(forKey: "browserOrder") ?? []) + defaultOrder.map(\.id)).compactMap { id in byID[id].flatMap { seen.insert(id).inserted ? $0 : nil } }
        saveOrder(discovered.filter { !$0.isNonBrowser } + discovered.filter(\.isNonBrowser))
        let explicit = Set(defaults.stringArray(forKey: "explicitlyEnabledBrowsers") ?? [])
        let disabled = Set((defaults.stringArray(forKey: "disabledBrowsers") ?? []).filter { byID[$0] != nil })
        saveDisabled(disabled.union(installed.filter { $0.isNonBrowser && !explicit.contains($0.id) }.map(\.id)))
    }
    func move(from offsets: IndexSet, to destination: Int) { var o = browsers; o.move(fromOffsets: offsets, toOffset: destination); saveOrder(o) }
    func resetOrder() { saveOrder(defaultOrder) }
    func setEnabled(_ enabled: Bool, for id: String) {
        if browser(for: id)?.isNonBrowser == true {
            let cur = Set(defaults.stringArray(forKey: "explicitlyEnabledBrowsers") ?? [])
            defaults.set((enabled ? cur.union([id]) : cur.subtracting([id])).sorted(), forKey: "explicitlyEnabledBrowsers")
        }
        saveDisabled(enabled ? disabledBrowsers.subtracting([id]) : disabledBrowsers.union([id]))
    }
    private func saveOrder(_ order: [Browser]) {
        let ids = order.map(\.id); if defaults.stringArray(forKey: "browserOrder") != ids { defaults.set(ids, forKey: "browserOrder") }
        if browsers != order { browsers = order }
    }
    private func saveDisabled(_ disabled: Set<String>) {
        let ids = disabled.sorted(); if defaults.stringArray(forKey: "disabledBrowsers") != ids { defaults.set(ids, forKey: "disabledBrowsers") }
        if disabledBrowsers != disabled { disabledBrowsers = disabled }
    }
}

func makeSettingsWindow(preferences: BrowserPreferences, rememberFrame: Bool = true, openRules: @escaping () -> Void = {}, openClipboard: @escaping () -> Void = {}) -> NSWindow {
    makeHostedWindow("Picky Settings", size: PickySettingsView.size, rememberFrame: rememberFrame, rootView: PickySettingsView(preferences: preferences, openRules: openRules, openClipboard: openClipboard))
}

private struct DefaultBrowserStatus: Equatable {
    let httpHandler: URL?, httpsHandler: URL?
    static func current() -> Self {
        func h(_ s: String) -> URL? { URL(string: "\(s)://example.com").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } }
        return Self(httpHandler: h("http"), httpsHandler: h("https"))
    }
    var isDefault: Bool { [httpHandler, httpsHandler].allSatisfy { u in
        guard let u else { return false }
        return u.resolvingSymlinksInPath() == Bundle.main.bundleURL.resolvingSymlinksInPath() || (Bundle.main.bundleIdentifier.map { Bundle(url: u)?.bundleIdentifier == $0 } ?? false)
    } }
    var detail: String {
        if isDefault { return "Picky handles http and https links." }
        let http = httpHandler.map { bundleDisplayName($0) }, https = httpsHandler.map { bundleDisplayName($0) }
        return http == https ? (http.map { "Current handler: \($0)" } ?? "No default browser set.") : "http: \(http ?? "None") · https: \(https ?? "None")"
    }
}

private struct PickySettingsView: View {
    static let size = NSSize(width: 440, height: 650)
    static var appIcon: NSImage { Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage }
    @ObservedObject var preferences: BrowserPreferences
    let openRules: () -> Void, openClipboard: () -> Void
    @AppStorage("unwrapRedirects") private var unwrapRedirects = true
    @AppStorage("stripTracking") private var stripTracking = true
    @AppStorage("forceHTTPS") private var forceHTTPS = false
    @State private var defaultStatus = DefaultBrowserStatus.current()
    @State private var isSettingDefault = false
    @State private var registrationError: String?

    var body: some View {
        let shortcuts = Dictionary(uniqueKeysWithValues: preferences.enabledBrowsers.prefix(9).enumerated().map { ($1.id, $0 + 1) })
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: Self.appIcon).resizable().frame(width: 40, height: 40).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Picky").font(.title2.weight(.semibold)).tracking(-0.35)
                    Text("Choose the browsers the picker offers, in order.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default browser").font(.headline)
                        Text(defaultStatus.detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if defaultStatus.isDefault {
                        Label("Active", systemImage: "checkmark.circle.fill").labelStyle(.titleAndIcon).font(.caption.weight(.semibold)).foregroundStyle(.green).fixedSize()
                    } else {
                        Button("Set as default browser", action: setAsDefaultBrowser).buttonStyle(TactileButtonStyle(.prominent)).disabled(isSettingDefault).fixedSize()
                    }
                }
                if let registrationError { Text(registrationError).font(.caption).foregroundStyle(.red).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
            }.surfaceCard()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Browsers").font(.headline); Spacer()
                    Button("Rescan") { preferences.reconcile(with: AppDelegate.installedBrowserModels()) }
                    Button("Reset order", action: preferences.resetOrder).disabled(preferences.browsers.isEmpty)
                }.buttonStyle(TactileButtonStyle()).controlSize(.small)
                List { ForEach(preferences.browsers) { browserRow($0, number: shortcuts[$0.id]) }.onMove(perform: preferences.move) }
                    .listStyle(.inset).accessibilityLabel("Browsers").overlay {
                        if preferences.browsers.isEmpty {
                            VStack(spacing: 4) {
                                Text("No browsers found").font(.subheadline.weight(.medium))
                                Text("Install a browser in /Applications and click Rescan.").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }.padding()
                        }
                    }
                HStack(alignment: .center, spacing: 8) {
                    Text("Drag to reorder or toggle off.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(); Button("Open clipboard", action: openClipboard); Button("Rules…", action: openRules)
                }.buttonStyle(TactileButtonStyle()).controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Links").font(.headline)
                linkSwitch("Unwrap redirect links", detail: "Extracts target URLs from Google, SafeLinks, Facebook and similar wrappers.", isOn: $unwrapRedirects)
                linkSwitch("Strip tracking parameters", detail: "Removes utm_*, fbclid, gclid and similar before opening.", isOn: $stripTracking)
                linkSwitch("Force HTTPS", detail: "Opens http:// links as https://.", isOn: $forceHTTPS)
            }.surfaceCard()
        }.padding(20).frame(width: Self.size.width, height: Self.size.height).background(Color(nsColor: .windowBackgroundColor))
            .onAppear(perform: refreshDefaultStatus)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshDefaultStatus() }
    }

    private func browserRow(_ browser: Browser, number: Int?) -> some View {
        let enabled = !preferences.disabledBrowsers.contains(browser.id), keycap = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return Toggle(isOn: Binding(get: { enabled }, set: { preferences.setEnabled($0, for: browser.id) })) {
            HStack(spacing: 10) {
                Image(nsImage: BrowserPreferences.icon(for: browser.url)).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
                Text(browser.baseDisplayName).lineLimit(1).truncationMode(.tail)
                if let badge = browser.badgeLabel {
                    Text(badge).font(.caption2.weight(.medium)).foregroundStyle(Color.accentColor).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: keycap).lineLimit(1)
                }
                Spacer(minLength: 6)
                if let number {
                    Text("\(number)").font(.caption2.monospacedDigit().weight(.semibold)).foregroundStyle(.secondary).frame(width: 20, height: 20)
                        .background(keycap.fill(Color.primary.opacity(0.06))).overlay(keycap.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)).accessibilityHidden(true)
                }
            }.opacity(enabled ? 1 : 0.45)
        }.toggleStyle(.switch).tint(.accentColor).help(browser.name).padding(.vertical, 3)
    }

    private func refreshDefaultStatus() { defaultStatus = .current(); if defaultStatus.isDefault { registrationError = nil } }
    private func setAsDefaultBrowser() {
        guard !isSettingDefault else { return }; isSettingDefault = true; registrationError = nil
        let appURL = Bundle.main.bundleURL
        NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: "http") { e1 in
            NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: "https") { e2 in
                DispatchQueue.main.async {
                    isSettingDefault = false; refreshDefaultStatus()
                    var seen = Set<String>()
                    let msgs = [e1, e2].compactMap { $0?.localizedDescription }.filter { seen.insert($0).inserted }
                    registrationError = msgs.isEmpty ? nil : msgs.joined(separator: " ")
                }
            }
        }
    }
    private func linkSwitch(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) { Text(title); Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Spacer(); Toggle(title, isOn: isOn).toggleStyle(.switch).tint(.accentColor).labelsHidden()
        }
    }
}
