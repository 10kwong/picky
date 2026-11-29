import AppKit

// MARK: - URL hygiene

enum LinkHygiene {
    static let trackingNames: Set<String> = [
        "fbclid", "gclid", "gbraid", "wbraid", "msclkid", "dclid", "twclid", "yclid", "igshid",
        "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok", "vero_id", "s_cid", "ef_id", "_trksid",
        "s_kwcid", "pk_campaign", "pk_kwd", "_ga", "_gl", "ttclid", "li_fat_id", "oly_enc_id",
        "oly_anon_id", "rb_clickid", "wickedid", "vero_conv", "spm", "scm"
    ]
    static let trackingPrefixes = ["utm_", "mtm_", "piwik_"]

    static var stripTracking: Bool { UserDefaults.standard.object(forKey: "stripTracking") as? Bool ?? true }
    static var unwrapRedirects: Bool { UserDefaults.standard.object(forKey: "unwrapRedirects") as? Bool ?? true }
    static var forceHTTPS: Bool { UserDefaults.standard.object(forKey: "forceHTTPS") as? Bool ?? false }

    /// Applies the saved Links settings. Called once per link, when it arrives.
    static func transform(_ url: URL) -> URL {
        transform(url, stripTracking: stripTracking, forceHTTPS: forceHTTPS, unwrapRedirects: unwrapRedirects)
    }

    static func transform(_ url: URL, stripTracking: Bool, forceHTTPS: Bool, unwrapRedirects: Bool = true) -> URL {
        var current = url
        if unwrapRedirects {
            for _ in 0..<3 {
                guard let next = unwrapOnce(current) else { break }
                current = next
            }
        }
        let scheme = current.scheme?.lowercased()
        guard scheme == "http" || scheme == "https",
              var components = URLComponents(url: current, resolvingAgainstBaseURL: false) else { return url }
        var changed = false
        if stripTracking, let query = components.percentEncodedQuery {
            // Work on the encoded query so the parameters we keep stay byte-for-byte identical.
            let items = query.split(separator: "&", omittingEmptySubsequences: false)
            let kept = items.filter { !isTracking(String($0.split(separator: "=", maxSplits: 1).first ?? "")) }
            if kept.count != items.count {
                components.percentEncodedQuery = kept.contains { !$0.isEmpty } ? kept.joined(separator: "&") : nil
                changed = true
            }
        }
        if forceHTTPS, scheme == "http" {
            components.scheme = "https"
            if components.port == 80 { components.port = nil }
            changed = true
        }
        let result = changed ? components.url ?? current : current
        return result == url ? url : result
    }

    private static func unwrapOnce(_ current: URL) -> URL? {
        guard let components = URLComponents(url: current, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased() else { return nil }
        let path = components.path.lowercased()
        let parameters: [String]
        if host == "safelinks.protection.outlook.com" || host.hasSuffix(".safelinks.protection.outlook.com") {
            parameters = ["url"]
        } else if ["l.facebook.com", "lm.facebook.com", "l.messenger.com", "l.instagram.com"].contains(host) {
            parameters = ["u"]
        } else if (host == "google.com" || host == "www.google.com" || host.hasPrefix("www.google.")
                    || host.hasPrefix("google.")) && path == "/url" {
            parameters = ["q", "url"]
        } else if ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host) && path == "/redirect" {
            parameters = ["q"]
        } else if host == "slack-redir.net" && path == "/link" {
            parameters = ["url"]
        } else if host == "out.reddit.com" {
            parameters = ["url"]
        } else if host == "steamcommunity.com" && path.hasPrefix("/linkfilter") {
            parameters = ["u", "url"]
        } else if host == "weixin110.qq.com" && path.contains("newredirectconfirmcgi") {
            parameters = ["url"]
        } else {
            return nil
        }
        let items = components.queryItems ?? []
        for parameter in parameters {
            for item in items where item.name == parameter {
                guard let value = item.value, let target = URL(string: value),
                      let targetComponents = URLComponents(url: target, resolvingAgainstBaseURL: false),
                      let scheme = targetComponents.scheme?.lowercased(),
                      scheme == "http" || scheme == "https",
                      let targetHost = targetComponents.host, !targetHost.isEmpty,
                      target != current else { continue }
                return target
            }
        }
        return nil
    }

    private static func isTracking(_ encodedName: String) -> Bool {
        let name = (encodedName.removingPercentEncoding ?? encodedName).lowercased()
        return trackingNames.contains(name) || trackingPrefixes.contains { name.hasPrefix($0) }
    }
}

// MARK: - Routing rules

struct Rule: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable { case hostSuffix, regex }

    var id = UUID()
    var kind: Kind
    var pattern: String
    var sourceBundleID: String?
    var browserID: String
    var enabled = true

    private static let regexCacheLock = NSLock()
    private static var regexCache: [String: NSRegularExpression] = [:]

    static func baseBundleID(for targetID: String) -> String {
        targetID.components(separatedBy: "#").first ?? targetID
    }

    /// Normalizes user-entered or pasted host suffix patterns (including pasted HTTP/HTTPS URLs).
    static func normalizeHostSuffix(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = value.lowercased()
        var hadHTTPPrefix = false
        if lower.hasPrefix("https://") {
            value.removeFirst(8)
            hadHTTPPrefix = true
        } else if lower.hasPrefix("http://") {
            value.removeFirst(7)
            hadHTTPPrefix = true
        }
        if hadHTTPPrefix {
            if let cut = value.firstIndex(where: { "/?#".contains($0) }) {
                value = String(value[..<cut])
            }
            if let colon = value.lastIndex(of: ":") {
                let port = value[value.index(after: colon)...]
                if !port.isEmpty && port.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
                    value = String(value[..<colon])
                }
            }
        }
        if value.hasPrefix("*.") {
            value.removeFirst(2)
        } else if value.hasPrefix(".") {
            value.removeFirst()
        }
        if value.hasSuffix(".") {
            value.removeLast()
        }
        return value.lowercased()
    }

    /// Returns an error message for an invalid pattern, or nil when the rule can be saved.
    static func validate(kind: Kind, pattern: String) -> String? {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Enter a pattern." }
        switch kind {
        case .hostSuffix:
            let normalized = normalizeHostSuffix(trimmed)
            if normalized.isEmpty
                || normalized.contains(where: { $0.isWhitespace || "/:?#".contains($0) })
                || normalized.contains("..")
                || normalized.hasPrefix(".")
                || normalized.hasSuffix(".") {
                return "Enter a host such as example.com."
            }
        case .regex:
            do { _ = try compileAnchoredRegex(trimmed) }
            catch { return "Invalid regular expression." }
        }
        return nil
    }

    private static func compileAnchoredRegex(_ pattern: String) throws -> NSRegularExpression {
        _ = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        return try NSRegularExpression(pattern: "^(?:\(pattern))$", options: .caseInsensitive)
    }

    private static func compiledRegex(for pattern: String) -> NSRegularExpression? {
        regexCacheLock.lock()
        defer { regexCacheLock.unlock() }
        if let cached = regexCache[pattern] { return cached }
        guard let compiled = try? compileAnchoredRegex(pattern) else { return nil }
        regexCache[pattern] = compiled
        return compiled
    }

    func matches(host: String, source: String?) -> Bool {
        guard enabled, sourceBundleID == nil || sourceBundleID == source else { return false }
        let host = host.lowercased()
        switch kind {
        case .hostSuffix:
            let suffix = pattern.lowercased()
            guard !suffix.isEmpty else { return false }
            return host == suffix || host.hasSuffix("." + suffix)
        case .regex:
            // Anchor the whole pattern so alternations must match the full host.
            guard let regex = Self.compiledRegex(for: pattern) else { return false }
            return regex.firstMatch(in: host, range: NSRange(host.startIndex..., in: host)) != nil
        }
    }
}

final class RuleStore: ObservableObject {
    @Published var rules: [Rule] { didSet { save() } }

    init() {
        let data = UserDefaults.standard.data(forKey: "rules")
        rules = data.flatMap { try? JSONDecoder().decode([Rule].self, from: $0) } ?? []
    }

    /// First enabled rule, top to bottom, that matches the link's host and source app.
    func match(_ url: URL, source: String?) -> Rule? {
        guard let host = url.host, !host.isEmpty else { return nil }
        return rules.first { $0.matches(host: host, source: source) }
    }

    /// The installed browser a link should open in without the picker, or nil for the picker.
    func browserURL(for url: URL, source: String?) -> URL? {
        match(url, source: source).flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Rule.baseBundleID(for: $0.browserID)) }
    }

    func upsertHostRule(host: String, browserID: String) {
        let normalized = Rule.normalizeHostSuffix(host)
        guard !normalized.isEmpty, Rule.validate(kind: .hostSuffix, pattern: normalized) == nil else { return }
        var updated = rules
        if let index = updated.firstIndex(where: {
            $0.kind == .hostSuffix && $0.pattern.lowercased() == normalized && $0.sourceBundleID == nil
        }) {
            var rule = updated.remove(at: index)
            rule.browserID = browserID
            rule.enabled = true
            updated.insert(rule, at: 0)
        } else {
            updated.insert(Rule(kind: .hostSuffix, pattern: normalized, sourceBundleID: nil,
                                browserID: browserID, enabled: true), at: 0)
        }
        rules = updated
    }

    private func save() {
        if let data = try? JSONEncoder().encode(rules) { UserDefaults.standard.set(data, forKey: "rules") }
    }
}

private enum AppNameCache {
    static let lock = NSLock()
    static var names: [String: String] = [:]
}

func appName(forBundleID id: String) -> String {
    AppNameCache.lock.lock()
    if let cached = AppNameCache.names[id] {
        AppNameCache.lock.unlock()
        return cached
    }
    AppNameCache.lock.unlock()

    let resolved: String
    if let separator = id.firstIndex(of: "#") {
        let baseID = Rule.baseBundleID(for: id)
        let suffix = String(id[id.index(after: separator)...])
        resolved = "\(appName(forBundleID: baseID)) · \(suffix)"
    } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
        let bundle = Bundle(url: url)
        resolved = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
    } else {
        resolved = id
    }

    AppNameCache.lock.lock()
    if let existing = AppNameCache.names[id] {
        AppNameCache.lock.unlock()
        return existing
    }
    AppNameCache.names[id] = resolved
    AppNameCache.lock.unlock()
    return resolved
}
