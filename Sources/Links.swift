import AppKit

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

    static func transform(_ url: URL, stripTracking: Bool = stripTracking, forceHTTPS: Bool = forceHTTPS, unwrapRedirects: Bool = unwrapRedirects) -> URL {
        var current = url
        if unwrapRedirects { for _ in 0..<3 { guard let next = unwrapOnce(current) else { break }; current = next } }
        guard current.isWeb, var comp = URLComponents(url: current, resolvingAgainstBaseURL: false) else { return url }
        var changed = false
        if stripTracking, let query = comp.percentEncodedQuery {
            let items = query.split(separator: "&", omittingEmptySubsequences: false)
            let kept = items.filter {
                let raw = String($0.split(separator: "=", maxSplits: 1).first ?? "")
                let name = (raw.removingPercentEncoding ?? raw).lowercased()
                return !trackingNames.contains(name) && !trackingPrefixes.contains { name.hasPrefix($0) }
            }
            if kept.count != items.count { comp.percentEncodedQuery = kept.contains { !$0.isEmpty } ? kept.joined(separator: "&") : nil; changed = true }
        }
        if forceHTTPS, comp.scheme?.lowercased() == "http" { comp.scheme = "https"; if comp.port == 80 { comp.port = nil }; changed = true }
        let result = changed ? comp.url ?? current : current
        return result == url ? url : result
    }

    private static func redirectParams(host: String, path: String) -> [String]? {
        if host == "safelinks.protection.outlook.com" || host.hasSuffix(".safelinks.protection.outlook.com")
            || (host == "slack-redir.net" && path == "/link") || host == "out.reddit.com"
            || (host == "weixin110.qq.com" && path.contains("newredirectconfirmcgi")) { return ["url"] }
        if ["l.facebook.com", "lm.facebook.com", "l.messenger.com", "l.instagram.com"].contains(host) { return ["u"] }
        if (host.hasPrefix("google.") || host.hasPrefix("www.google.")) && path == "/url" { return ["q", "url"] }
        if ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host) && path == "/redirect" { return ["q"] }
        return host == "steamcommunity.com" && path.hasPrefix("/linkfilter") ? ["u", "url"] : nil
    }

    private static func unwrapOnce(_ current: URL) -> URL? {
        guard let comp = URLComponents(url: current, resolvingAgainstBaseURL: false), let host = comp.host?.lowercased(),
              let params = redirectParams(host: host, path: comp.path.lowercased()) else { return nil }
        for name in params {
            for item in comp.queryItems ?? [] where item.name == name {
                if let value = item.value, let target = URL(string: value), target.isWeb, target != current { return target }
            }
        }
        return nil
    }
}

struct Rule: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable { case hostSuffix, regex }
    var id = UUID(), kind: Kind, pattern: String, sourceBundleID: String?, browserID: String, enabled = true
    private static let regexCache = LockedCache<String, NSRegularExpression>()

    static func baseBundleID(for targetID: String) -> String { targetID.components(separatedBy: "#").first ?? targetID }
    static func normalizeHostSuffix(_ raw: String) -> String {
        var v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.lowercased().hasPrefix("http://") || v.lowercased().hasPrefix("https://"), let h = URLComponents(string: v)?.host { v = h }
        if v.hasPrefix("*.") { v.removeFirst(2) } else if v.hasPrefix(".") { v.removeFirst() }
        if v.hasSuffix(".") { v.removeLast() }
        return v.lowercased()
    }
    static func validate(kind: Kind, pattern: String) -> String? {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Enter a pattern." }
        if kind == .regex { return (try? compileAnchoredRegex(trimmed)) == nil ? "Invalid regular expression." : nil }
        let host = normalizeHostSuffix(trimmed)
        let bad = host.isEmpty || host.contains(where: { $0.isWhitespace || "/:?#".contains($0) }) || host.contains("..") || host.hasPrefix(".") || host.hasSuffix(".")
        return bad ? "Enter a host such as example.com." : nil
    }
    private static func compileAnchoredRegex(_ pattern: String) throws -> NSRegularExpression {
        _ = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        return try NSRegularExpression(pattern: "^(?:\(pattern))$", options: .caseInsensitive)
    }
    func matches(host: String, source: String?) -> Bool {
        guard enabled, sourceBundleID == nil || sourceBundleID == source else { return false }
        let host = host.lowercased()
        if kind == .hostSuffix { let s = pattern.lowercased(); return !s.isEmpty && (host == s || host.hasSuffix("." + s)) }
        guard let regex = Self.regexCache.optionalValue(for: pattern, compute: { try? Self.compileAnchoredRegex(pattern) }) else { return false }
        return regex.firstMatch(in: host, range: NSRange(host.startIndex..., in: host)) != nil
    }
}

final class RuleStore: ObservableObject {
    @Published var rules: [Rule] { didSet { if let d = try? JSONEncoder().encode(rules) { UserDefaults.standard.set(d, forKey: "rules") } } }
    init() { rules = UserDefaults.standard.data(forKey: "rules").flatMap { try? JSONDecoder().decode([Rule].self, from: $0) } ?? [] }
    func match(_ url: URL, source: String?) -> Rule? { url.host.flatMap { h in h.isEmpty ? nil : rules.first { $0.matches(host: h, source: source) } } }
    func browserURL(for url: URL, source: String?) -> URL? { match(url, source: source).flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Rule.baseBundleID(for: $0.browserID)) } }
    func upsertHostRule(host: String, browserID: String) {
        let normalized = Rule.normalizeHostSuffix(host)
        guard !normalized.isEmpty, Rule.validate(kind: .hostSuffix, pattern: normalized) == nil else { return }
        var updated = rules
        if let i = updated.firstIndex(where: { $0.kind == .hostSuffix && $0.pattern.lowercased() == normalized && $0.sourceBundleID == nil }) {
            var rule = updated.remove(at: i); rule.browserID = browserID; rule.enabled = true; updated.insert(rule, at: 0)
        } else { updated.insert(Rule(kind: .hostSuffix, pattern: normalized, sourceBundleID: nil, browserID: browserID), at: 0) }
        rules = updated
    }
}

private let appNames = LockedCache<String, String>()
func appName(forBundleID id: String) -> String {
    appNames.value(for: id) {
        if let sep = id.firstIndex(of: "#") { return "\(appName(forBundleID: Rule.baseBundleID(for: id))) · \(id[id.index(after: sep)...])" }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { bundleDisplayName($0) } ?? id
    }
}
