import AppKit

var renderWithoutGlass = false
func label(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight,
                   _ color: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    field.isSelectable = false
    return field
}

func symbol(_ name: String, _ size: CGFloat, _ color: NSColor) -> NSImageView {
    let view = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil)!
        .withSymbolConfiguration(.init(pointSize: size, weight: .medium))!)
    view.contentTintColor = color
    return view
}

struct PickerSpring {
    // Mass is 1. For response R and damping fraction Z, k = (2π/R)² and c = 2Z√k.
    static let appear = Self(response: 0.18, fraction: 1.0)
    static let dismiss = Self(response: 0.13, fraction: 1.0)
    static let press = Self(response: 0.14, fraction: 1.0)
    static let badge = Self(response: 0.16, fraction: 0.95)
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let easeOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    static let easeInOut = CAMediaTimingFunction(controlPoints: 0.77, 0, 0.175, 1)

    let response: Double
    let fraction: Double

    func animation(_ keyPath: String, from: CGFloat, to: CGFloat) -> CASpringAnimation {
        let frequency = 2 * Double.pi / response
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = 1
        animation.stiffness = frequency * frequency
        animation.damping = 2 * fraction * frequency
        animation.fromValue = from
        animation.toValue = to
        animation.duration = animation.settlingDuration
        return animation
    }
}

extension CALayer {
    var visibleScale: CGFloat {
        presentation()?.value(forKeyPath: "transform.scale") as? CGFloat ?? 1
    }

    func animateScale(_ animations: [CAAnimation], duration: TimeInterval,
                      anchor: CGPoint = CGPoint(x: 0.5, y: 0.5), hold: Bool = false) {
        let position = CGPoint(x: position.x + (anchor.x - anchorPoint.x) * bounds.width,
                               y: position.y + (anchor.y - anchorPoint.y) * bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        anchorPoint = anchor
        self.position = position
        CATransaction.commit()

        // AppKit can reset the backing layer's geometry during layout. Keep the
        // compensated pivot in the presentation layer for the life of the spring.
        let pivot = CABasicAnimation(keyPath: "anchorPoint")
        pivot.fromValue = anchor
        pivot.toValue = anchor
        pivot.duration = duration
        let center = CABasicAnimation(keyPath: "position")
        center.fromValue = position
        center.toValue = position
        center.duration = duration
        let group = CAAnimationGroup()
        group.animations = animations + [pivot, center]
        group.duration = duration
        if hold {
            group.fillMode = .forwards
            group.isRemovedOnCompletion = false
        }
        add(group, forKey: "pickerScale")
    }
}

extension NSTextField {
    static func opticalKern(for size: CGFloat) -> CGFloat {
        size >= 15 ? -0.25 : (size <= 11 ? 0.12 : 0)
    }

    func setAttributedText(_ text: String, kern: CGFloat) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = lineBreakMode
        var attributes: [NSAttributedString.Key: Any] = [
            .kern: kern,
            .paragraphStyle: style
        ]
        if let font = font { attributes[.font] = font }
        attributedStringValue = NSAttributedString(string: text, attributes: attributes)
    }
}

enum Look {
    static let cornerRadius: CGFloat = 24
}

struct PickerDisplayOptions: Equatable {
    let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

    func borderAlpha(dark: Bool) -> Double {
        increaseContrast ? 0.28 : (dark ? 0.14 : 0.10)
    }

    static func selectionAlpha(dark: Bool, increaseContrast: Bool) -> Double {
        increaseContrast ? (dark ? 0.18 : 0.12) : (dark ? 0.11 : 0.065)
    }
}
