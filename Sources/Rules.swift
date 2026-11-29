import AppKit
import SwiftUI

func makeRulesWindow(rules: RuleStore, preferences: BrowserPreferences, rememberFrame: Bool = true) -> NSWindow {
    makeHostedWindow("Picky Rules", size: PickyRulesView.size, rememberFrame: rememberFrame, rootView: PickyRulesView(store: rules, preferences: preferences))
}

private struct PickyRulesView: View {
    struct Draft { var kind = Rule.Kind.hostSuffix, pattern = "", source = "", browserID = ""; var editingID: UUID?; var error: String? }
    static let size = NSSize(width: 460, height: 610)
    @ObservedObject var store: RuleStore
    @ObservedObject var preferences: BrowserPreferences
    @State private var draft = Draft()
    @State private var testURLInput = ""
    @State private var runningApps = Self.currentRunningApps()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Rules").font(.title2.weight(.semibold)).tracking(-0.35)
                Text("The first matching rule opens the link without the picker. Hold ⌘ to always pick.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            urlTester
            List { ForEach($store.rules) { ruleRow($0) }.onMove { store.rules.move(fromOffsets: $0, toOffset: $1) } }
                .listStyle(.inset).accessibilityLabel("Rules").overlay {
                    if store.rules.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.branch").font(.title3).foregroundStyle(.tertiary)
                            Text("No routing rules").font(.subheadline.weight(.medium))
                            Text("Every link opens the picker until you add a rule.").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }.padding()
                    }
                }
            editorCard
            Text("Drag to reorder. Rules are checked top to bottom against the link's host.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(width: Self.size.width, height: Self.size.height).background(Color(nsColor: .windowBackgroundColor))
        .onAppear { syncBrowserSelection(); runningApps = Self.currentRunningApps() }
        .onChange(of: preferences.browsers) { _ in syncBrowserSelection() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in runningApps = Self.currentRunningApps() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in runningApps = Self.currentRunningApps() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in runningApps = Self.currentRunningApps() }
    }

    private func ruleRow(_ ruleBinding: Binding<Rule>) -> some View {
        let rule = ruleBinding.wrappedValue
        let iconURL = preferences.browsers.first { $0.id == rule.browserID }?.url ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: Rule.baseBundleID(for: rule.browserID))
        return HStack(spacing: 10) {
            Toggle("", isOn: ruleBinding.enabled).toggleStyle(.switch).labelsHidden()
            HStack(spacing: 8) {
                if let iconURL { Image(nsImage: BrowserPreferences.icon(for: iconURL)).resizable().frame(width: 20, height: 20).accessibilityHidden(true) }
                else { Image(systemName: "globe").frame(width: 20, height: 20).foregroundStyle(.secondary).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(patternLabel(rule)).lineLimit(1).truncationMode(.middle)
                        Text("→ \(browserName(for: rule.browserID))").foregroundStyle(.secondary).lineLimit(1).layoutPriority(1).fixedSize(horizontal: true, vertical: false)
                    }
                    if let detail = detail(rule) { Text(detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
            }.opacity(rule.enabled ? 1 : 0.5).help(summary(rule)).contentShape(Rectangle()).onTapGesture(count: 2) { edit(rule) }
            Spacer()
            Button { edit(rule) } label: { Image(systemName: "pencil") }.buttonStyle(TactileButtonStyle(.icon)).help("Edit rule").accessibilityLabel("Edit rule \(summary(rule))")
            Button { if draft.editingID == rule.id { cancelEdit() }; store.rules.removeAll { $0.id == rule.id } } label: { Image(systemName: "trash") }
                .buttonStyle(TactileButtonStyle(.icon)).help("Delete rule").accessibilityLabel("Delete rule \(summary(rule))")
        }.padding(.vertical, 3).listRowBackground(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.accentColor.opacity(rule.id == draft.editingID ? 0.16 : (rule.id == testResult?.matched?.id ? 0.08 : 0))))
    }

    private var editorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(draft.editingID == nil ? "New rule" : "Edit rule").font(.headline)
            Picker("Match", selection: $draft.kind) { Text("Host suffix").tag(Rule.Kind.hostSuffix); Text("Regex").tag(Rule.Kind.regex) }.pickerStyle(.segmented)
            TextField(draft.kind == .hostSuffix ? "example.com" : #"^(.+\.)?example\.(com|org)$"#, text: $draft.pattern)
            HStack(spacing: 6) {
                TextField("Source app bundle ID (blank = any app)", text: $draft.source)
                Menu {
                    Button("Any app") { draft.source = "" }
                    if !runningApps.isEmpty { Divider(); ForEach(runningApps, id: \.id) { app in Button(app.label) { draft.source = app.id } } }
                } label: { Label("Apps", systemImage: "app.badge") }.fixedSize().help("Choose from running apps")
            }
            Picker("Browser", selection: $draft.browserID) { ForEach(preferences.browsers) { Text($0.name).tag($0.id) } }
            HStack {
                if let error = draft.error { Text(error).font(.caption).foregroundStyle(.red).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
                Spacer()
                if draft.editingID != nil { Button("Cancel", action: cancelEdit).buttonStyle(TactileButtonStyle()) }
                Button(draft.editingID == nil ? "Add rule" : "Save", action: saveRule).buttonStyle(TactileButtonStyle(.prominent)).keyboardShortcut(.defaultAction).disabled(preferences.browsers.isEmpty)
            }
        }.surfaceCard().onChange(of: draft.pattern) { _ in draft.error = nil }.onChange(of: draft.kind) { _ in draft.error = nil }
    }

    private var testResult: (parsed: URL, cleaned: URL, matched: Rule?)? {
        let input = testURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !input.contains(where: \.isWhitespace), let parsed = URL(string: input.contains("://") ? input : "https://" + input), parsed.isWeb else { return nil }
        let cleaned = LinkHygiene.transform(parsed)
        return (parsed, cleaned, store.match(cleaned, source: nil))
    }
    private var urlTester: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Test a URL (e.g. docs.example.com)…", text: $testURLInput).textFieldStyle(.plain)
                if !testURLInput.isEmpty { Button { testURLInput = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(TactileButtonStyle(.icon)).help("Clear test URL") }
            }
            if !testURLInput.isEmpty {
                HStack(spacing: 4) {
                    if let r = testResult {
                        let note = r.cleaned.host != r.parsed.host ? r.cleaned.host.map { " (unwrapped to \($0))" } ?? "" : ""
                        if let m = r.matched { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green); Text("Matches \(patternLabel(m)) → \(browserName(for: m.browserID))\(note)") }
                        else { Text("No rule matched → Opens picker\(note)") }
                    } else { Text("Enter a valid URL to test.") }
                }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }.surfaceCard()
    }

    private func syncBrowserSelection() { if draft.browserID.isEmpty || !preferences.browsers.contains(where: { $0.id == draft.browserID }) { draft.browserID = preferences.browsers.first?.id ?? "" } }
    private static func currentRunningApps() -> [(id: String, label: String)] {
        var seen = Set<String>()
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { app -> (id: String, name: String)? in
            guard let id = app.bundleIdentifier, seen.insert(id).inserted else { return nil }; return (id, app.localizedName ?? id)
        }
        let counts = Dictionary(apps.map { ($0.name, 1) }, uniquingKeysWith: +)
        return apps.sorted { let c = $0.name.localizedCaseInsensitiveCompare($1.name); return c == .orderedSame ? $0.id < $1.id : c == .orderedAscending }
            .map { ($0.id, (counts[$0.name] ?? 0) > 1 ? "\($0.name) (\($0.id))" : $0.name) }
    }
    private func saveRule() {
        if let message = Rule.validate(kind: draft.kind, pattern: draft.pattern) { draft.error = message; return }
        let normalized = draft.kind == .hostSuffix ? Rule.normalizeHostSuffix(draft.pattern) : draft.pattern.trimmingCharacters(in: .whitespaces)
        guard !normalized.isEmpty else { draft.error = "Enter a pattern."; return }
        let app = draft.source.trimmingCharacters(in: .whitespaces), browser = draft.browserID.isEmpty ? preferences.browsers.first?.id ?? "" : draft.browserID
        if let id = draft.editingID {
            guard let i = store.rules.firstIndex(where: { $0.id == id }) else { cancelEdit(); return }
            store.rules[i].kind = draft.kind; store.rules[i].pattern = normalized; store.rules[i].sourceBundleID = app.isEmpty ? nil : app; store.rules[i].browserID = browser
        } else { store.rules.append(Rule(kind: draft.kind, pattern: normalized, sourceBundleID: app.isEmpty ? nil : app, browserID: browser)) }
        cancelEdit()
    }
    private func edit(_ rule: Rule) { draft = Draft(kind: rule.kind, pattern: rule.pattern, source: rule.sourceBundleID ?? "", browserID: rule.browserID, editingID: rule.id) }
    private func cancelEdit() { draft = Draft(kind: draft.kind, browserID: draft.browserID); syncBrowserSelection() }
    private func patternLabel(_ r: Rule) -> String { (r.sourceBundleID.map { appName(forBundleID: $0) + " + " } ?? "") + (r.kind == .hostSuffix ? r.pattern : "regex") }
    private func browserName(for id: String) -> String { preferences.browsers.first { $0.id == id }?.name ?? appName(forBundleID: id) }
    private func summary(_ r: Rule) -> String { "\(patternLabel(r)) → \(browserName(for: r.browserID))" }
    private func detail(_ r: Rule) -> String? { let parts = [r.kind == .regex ? r.pattern : nil, r.sourceBundleID].compactMap { $0 }; return parts.isEmpty ? nil : parts.joined(separator: "  ·  ") }
}
