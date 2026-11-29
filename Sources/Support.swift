import AppKit
import SwiftUI

var renderWithoutGlass = false
let sheetCornerRadius: CGFloat = 24

extension URL { var isWeb: Bool { ["http", "https"].contains(scheme?.lowercased() ?? "") && !(host ?? "").isEmpty } }
extension NSView { var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua } }
class FlippedView: NSView { override var isFlipped: Bool { true } }

final class LockedCache<Key: Hashable, Value> {
    private let lock = NSLock()
    private var storage: [Key: Value] = [:]
    func value(for key: Key, compute: () -> Value) -> Value {
        lock.lock(); if let v = storage[key] { lock.unlock(); return v }; lock.unlock()
        let v = compute()
        lock.lock(); defer { lock.unlock() }
        return storage[key] ?? { storage[key] = v; return v }()
    }
    func optionalValue(for key: Key, compute: () -> Value?) -> Value? {
        lock.lock(); defer { lock.unlock() }
        if let v = storage[key] { return v }
        guard let v = compute() else { return nil }
        storage[key] = v; return v
    }
}

func label(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor = .labelColor) -> NSTextField {
    let f = NSTextField(labelWithString: text)
    f.font = .systemFont(ofSize: size, weight: weight); f.textColor = color
    f.lineBreakMode = .byTruncatingTail; f.isSelectable = false; return f
}
func symbol(_ name: String, _ size: CGFloat, _ color: NSColor) -> NSImageView {
    let v = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil)!
        .withSymbolConfiguration(.init(pointSize: size, weight: .medium))!)
    v.contentTintColor = color; return v
}
func fittingWidth(_ field: NSTextField, height: CGFloat) -> CGFloat {
    ceil(field.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude, height: height)).width)
}
func pillView(radius: CGFloat = 10, hidden: Bool = true, _ subviews: NSView...) -> NSView {
    let v = NSView(); v.wantsLayer = true; v.isHidden = hidden
    v.layer?.cornerRadius = radius; v.layer?.cornerCurve = .continuous; v.layer?.masksToBounds = true
    subviews.forEach { v.addSubview($0) }; return v
}
func bundleDisplayName(_ url: URL, bundle: Bundle? = nil) -> String {
    let b = bundle ?? Bundle(url: url)
    return b?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? b?.object(forInfoDictionaryKey: "CFBundleName") as? String ?? url.deletingPathExtension().lastPathComponent
}
func makeHostedWindow<Content: View>(_ title: String, size: NSSize, rememberFrame: Bool = true, rootView: Content) -> NSWindow {
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.title = title; w.isReleasedWhenClosed = false; w.contentView = NSHostingView(rootView: rootView)
    if rememberFrame { if !w.setFrameUsingName(title) { w.center() }; w.setFrameAutosaveName(title) }
    w.setContentSize(size); return w
}

struct PickerSpring {
    static let appear = Self(response: 0.18, fraction: 1.0), dismiss = Self(response: 0.13, fraction: 1.0)
    static let press = Self(response: 0.14, fraction: 1.0), badge = Self(response: 0.16, fraction: 0.95)
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let easeOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    let response: Double, fraction: Double
    func animation(_ keyPath: String, from: CGFloat, to: CGFloat) -> CASpringAnimation {
        let freq = 2 * Double.pi / response, a = CASpringAnimation(keyPath: keyPath)
        a.mass = 1; a.stiffness = freq * freq; a.damping = 2 * fraction * freq
        a.fromValue = from; a.toValue = to; a.duration = a.settlingDuration; return a
    }
}

extension CALayer {
    var visibleScale: CGFloat { presentation()?.value(forKeyPath: "transform.scale") as? CGFloat ?? 1 }
    func animateScale(_ animations: [CAAnimation], duration: TimeInterval, anchor: CGPoint = CGPoint(x: 0.5, y: 0.5), hold: Bool = false) {
        let pos = CGPoint(x: position.x + (anchor.x - anchorPoint.x) * bounds.width, y: position.y + (anchor.y - anchorPoint.y) * bounds.height)
        CATransaction.begin(); CATransaction.setDisableActions(true); anchorPoint = anchor; position = pos; CATransaction.commit()
        let holdKeys = [("anchorPoint", anchor), ("position", pos)].map { k, v -> CABasicAnimation in
            let a = CABasicAnimation(keyPath: k); a.fromValue = v; a.toValue = v; a.duration = duration; return a
        }
        let g = CAAnimationGroup(); g.animations = animations + holdKeys; g.duration = duration
        if hold { g.fillMode = .forwards; g.isRemovedOnCompletion = false }
        add(g, forKey: "pickerScale")
    }
}

extension NSTextField {
    func setAttributedText(_ text: String, kern: CGFloat) {
        let style = NSMutableParagraphStyle(); style.alignment = alignment; style.lineBreakMode = lineBreakMode
        var attrs: [NSAttributedString.Key: Any] = [.kern: kern, .paragraphStyle: style]
        if let font { attrs[.font] = font }
        attributedStringValue = NSAttributedString(string: text, attributes: attrs)
    }
}

struct PickerDisplayOptions: Equatable {
    let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    func borderAlpha(dark: Bool) -> Double { increaseContrast ? 0.28 : (dark ? 0.14 : 0.10) }
    static func selectionAlpha(dark: Bool, increaseContrast: Bool) -> Double { increaseContrast ? (dark ? 0.18 : 0.12) : (dark ? 0.11 : 0.065) }
}

struct TactileButtonStyle: ButtonStyle {
    enum Kind { case standard, prominent, icon }
    var kind: Kind = .standard
    init(_ kind: Kind = .standard) { self.kind = kind }
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled, anim: Animation? = reduceMotion ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
        if kind == .icon {
            configuration.label.foregroundStyle(pressed ? Color.primary : Color.secondary).padding(4).contentShape(Rectangle())
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.92 : 1)).opacity(pressed ? 0.85 : 1).animation(anim, value: pressed)
        } else {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous), prominent = kind == .prominent
            configuration.label.font(controlSize == .small ? .callout : .body).foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, controlSize == .small ? 10 : 12).padding(.vertical, controlSize == .small ? 4 : 5.5)
                .background(shape.fill(prominent ? Color.accentColor : Color.primary.opacity(0.06)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)).contentShape(shape)
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.97 : 1)).opacity(isEnabled ? (pressed ? 0.90 : 1) : 0.45)
                .animation(anim, value: pressed)
        }
    }
}

extension View {
    func surfaceCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return padding(12).background(shape.fill(Color.primary.opacity(0.035))).overlay(shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
    }
}
