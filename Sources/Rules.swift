import AppKit
import SwiftUI

func makeRulesWindow(rules: RuleStore, preferences: BrowserPreferences, rememberFrame: Bool = true) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: PickyRulesView.size),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "Picky Rules"
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: PickyRulesView(store: rules, preferences: preferences))
    if rememberFrame {
        let frameName = "Picky Rules"
        if !window.setFrameUsingName(frameName) { window.center() }
        window.setFrameAutosaveName(frameName)
    }
    window.setContentSize(PickyRulesView.size)
    return window
}

private struct RunningApp: Identifiable, Equatable {
    let id: String
    let label: String
}

private struct TactileIconButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? Color.primary : Color.secondary)
            .padding(4)
            .contentShape(Rectangle())
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.92 : 1.0))
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(
                reduceMotion ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.14),
                value: configuration.isPressed
            )
    }
}

private struct PickyRulesView: View {
    static let size = NSSize(width: 460, height: 610)

    @ObservedObject var store: RuleStore
    @ObservedObject var preferences: BrowserPreferences
    @State private var kind = Rule.Kind.hostSuffix
    @State private var pattern = ""
    @State private var source = ""
    @State private var browserID = ""
    @State private var testURLInput = ""
    @State private var editingRuleID: UUID? = nil
    @State private var error: String?
    @State private var runningApps = Self.currentRunningApps()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Rules")
                    .font(.title2.weight(.semibold))
                    .tracking(-0.35)
                Text("The first matching rule opens the link without the picker. Hold ⌘ to always pick.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            urlTester

            List {
                ForEach($store.rules) { $rule in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $rule.enabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                        HStack(spacing: 8) {
                            if let url = browserURL(for: rule.browserID) {
                                Image(nsImage: BrowserPreferences.icon(for: url))
                                    .resizable()
                                    .frame(width: 20, height: 20)
                                    .accessibilityHidden(true)
                            } else {
                                Image(systemName: "globe")
                                    .frame(width: 20, height: 20)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(patternLabel(rule))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text("→ \(browserName(for: rule.browserID))")
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .layoutPriority(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                if let detail = detail(rule) {
                                    Text(detail)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                        }
                        .opacity(rule.enabled ? 1 : 0.5)
                        .help(summary(rule))
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { edit(rule) }
                        Spacer()
                        Button {
                            edit(rule)
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(TactileIconButtonStyle())
                        .help("Edit rule")
                        .accessibilityLabel("Edit rule \(summary(rule))")
                        Button {
                            if editingRuleID == rule.id { cancelEdit() }
                            store.rules.removeAll { $0.id == rule.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(TactileIconButtonStyle())
                        .help("Delete rule")
                        .accessibilityLabel("Delete rule \(summary(rule))")
                    }
                    .padding(.vertical, 3)
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.accentColor.opacity(rule.id == editingRuleID ? 0.16 : (rule.id == matchedRuleID ? 0.08 : 0)))
                    )
                }
                .onMove { store.rules.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.inset)
            .accessibilityLabel("Rules")
            .overlay {
                if store.rules.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.title3)
                            .foregroundStyle(.tertiary)
                        Text("No routing rules")
                            .font(.subheadline.weight(.medium))
                        Text("Every link opens the picker until you add a rule.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(editingRuleID == nil ? "New rule" : "Edit rule").font(.headline)
                Picker("Match", selection: $kind) {
                    Text("Host suffix").tag(Rule.Kind.hostSuffix)
                    Text("Regex").tag(Rule.Kind.regex)
                }
                .pickerStyle(.segmented)
                TextField(kind == .hostSuffix ? "example.com" : #"^(.+\.)?example\.(com|org)$"#,
                          text: $pattern)
                HStack(spacing: 6) {
                    TextField("Source app bundle ID (blank = any app)", text: $source)
                    Menu {
                        Button("Any app") { source = "" }
                        if !runningApps.isEmpty {
                            Divider()
                            ForEach(runningApps) { app in
                                Button(app.label) { source = app.id }
                            }
                        }
                    } label: {
                        Label("Apps", systemImage: "app.badge")
                    }
                    .fixedSize()
                    .help("Choose from running apps")
                }
                Picker("Browser", selection: $browserID) {
                    ForEach(preferences.browsers) { Text($0.name).tag($0.id) }
                }
                HStack {
                    if let error = error {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if editingRuleID != nil {
                        Button("Cancel", action: cancelEdit)
                            .buttonStyle(TactileButtonStyle())
                    }
                    Button(editingRuleID == nil ? "Add rule" : "Save", action: saveRule)
                        .buttonStyle(TactileButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(preferences.browsers.isEmpty)
                }
            }
            .surfaceCard()
            .onChange(of: pattern) { _ in error = nil }
            .onChange(of: kind) { _ in error = nil }

            Text("Drag to reorder. Rules are checked top to bottom against the link's host.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            syncBrowserSelection()
            refreshRunningApps()
        }
        .onChange(of: preferences.browsers) { _ in syncBrowserSelection() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshRunningApps()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            refreshRunningApps()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            refreshRunningApps()
        }
    }

    private var testResult: (parsed: URL, cleaned: URL, matched: Rule?)? {
        let input = testURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !input.contains(where: { $0.isWhitespace }),
              let parsed = URL(string: input.contains("://") ? input : "https://" + input),
              let host = parsed.host, !host.isEmpty,
              let scheme = parsed.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        let cleaned = LinkHygiene.transform(parsed)
        return (parsed, cleaned, store.match(cleaned, source: nil))
    }

    private var matchedRuleID: UUID? { testResult?.matched?.id }

    private var urlTester: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Test a URL (e.g. docs.example.com)…", text: $testURLInput)
                    .textFieldStyle(.plain)
                if !testURLInput.isEmpty {
                    Button { testURLInput = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(TactileIconButtonStyle())
                    .help("Clear test URL")
                }
            }
            if !testURLInput.isEmpty {
                HStack(spacing: 4) {
                    if let result = testResult {
                        if let matched = result.matched {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text("Matches \(patternLabel(matched)) → \(browserName(for: matched.browserID))" + unwrappedHostNote(result))
                        } else {
                            Text("No rule matched → Opens picker" + unwrappedHostNote(result))
                        }
                    } else {
                        Text("Enter a valid URL to test.")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .surfaceCard()
    }

    private func unwrappedHostNote(_ result: (parsed: URL, cleaned: URL, matched: Rule?)) -> String {
        guard result.cleaned.host != result.parsed.host, let host = result.cleaned.host else { return "" }
        return " (unwrapped to \(host))"
    }

    private func syncBrowserSelection() {
        if browserID.isEmpty || !preferences.browsers.contains(where: { $0.id == browserID }) {
            browserID = preferences.browsers.first?.id ?? ""
        }
    }

    private func refreshRunningApps() {
        runningApps = Self.currentRunningApps()
    }

    private static func currentRunningApps() -> [RunningApp] {
        var seen = Set<String>()
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (id: String, name: String)? in
                guard let id = app.bundleIdentifier, seen.insert(id).inserted else { return nil }
                return (id: id, name: app.localizedName ?? id)
            }
        let nameCounts = Dictionary(apps.map { ($0.name, 1) }, uniquingKeysWith: +)
        return apps
            .sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
            .map { app in
                let label = (nameCounts[app.name] ?? 0) > 1 ? "\(app.name) (\(app.id))" : app.name
                return RunningApp(id: app.id, label: label)
            }
    }

    private func browserURL(for bundleID: String) -> URL? {
        preferences.browsers.first { $0.id == bundleID }?.url
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: Rule.baseBundleID(for: bundleID))
    }

    private func saveRule() {
        if let message = Rule.validate(kind: kind, pattern: pattern) {
            error = message
            return
        }
        let normalized = kind == .hostSuffix
            ? Rule.normalizeHostSuffix(pattern)
            : pattern.trimmingCharacters(in: .whitespaces)
        guard !normalized.isEmpty else {
            error = "Enter a pattern."
            return
        }
        let app = source.trimmingCharacters(in: .whitespaces)
        let browser = browserID.isEmpty ? preferences.browsers.first?.id ?? "" : browserID
        if let editingRuleID = editingRuleID {
            guard let index = store.rules.firstIndex(where: { $0.id == editingRuleID }) else {
                cancelEdit()
                return
            }
            var updated = store.rules[index]
            updated.kind = kind
            updated.pattern = normalized
            updated.sourceBundleID = app.isEmpty ? nil : app
            updated.browserID = browser
            store.rules[index] = updated
        } else {
            store.rules.append(Rule(kind: kind, pattern: normalized,
                                    sourceBundleID: app.isEmpty ? nil : app, browserID: browser))
        }
        cancelEdit()
    }

    private func edit(_ rule: Rule) {
        kind = rule.kind
        pattern = rule.pattern
        source = rule.sourceBundleID ?? ""
        browserID = rule.browserID
        editingRuleID = rule.id
        error = nil
    }

    private func cancelEdit() {
        editingRuleID = nil
        pattern = ""
        source = ""
        error = nil
        syncBrowserSelection()
    }

    private func patternLabel(_ rule: Rule) -> String {
        let match = rule.kind == .hostSuffix ? rule.pattern : "regex"
        let app = rule.sourceBundleID.map { appName(forBundleID: $0) + " + " } ?? ""
        return "\(app)\(match)"
    }

    private func browserName(for bundleID: String) -> String {
        preferences.browsers.first { $0.id == bundleID }?.name ?? appName(forBundleID: bundleID)
    }

    private func summary(_ rule: Rule) -> String {
        "\(patternLabel(rule)) → \(browserName(for: rule.browserID))"
    }

    private func detail(_ rule: Rule) -> String? {
        let parts = [rule.kind == .regex ? rule.pattern : nil, rule.sourceBundleID].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }
}
