import AppKit
import QuartzCore

// Keep feedback in the launcher's own window and Space. A separate modal
// window can be hidden behind the launcher while it waits for input.
private class PanelGlass: NSVisualEffectView {
    override var isFlipped: Bool { true }

    init(radius: CGFloat) {
        super.init(frame: .zero)
        blendingMode = .withinWindow
        material = .hudWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderColor = NSColor.white.withAlphaComponent(0.19).cgColor
        layer?.borderWidth = 1
        // Provide contrast even above a bright icon or with reduced transparency.
        let tint = NSView(frame: bounds)
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor(white: 0.16, alpha: 0.78).cgColor
        tint.autoresizingMask = [.width, .height]
        addSubview(tint)
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class PanelConfirmation: TopView {
    static let dimColor = NSColor.black.withAlphaComponent(0.38).cgColor
    let cancelButton = NSButton(title: "取消", target: nil, action: nil)
    let confirmButton: NSButton
    private let card = PanelGlass(radius: 25)
    private var reply: ((Bool) -> Void)?

    init(frame: CGRect, icon: NSImage, title: String, detail: String, context: String?,
         action: String, destructive: Bool, reply: @escaping (Bool) -> Void) {
        self.reply = reply
        confirmButton = NSButton(title: action, target: nil, action: nil)
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Self.dimColor
        addSubview(card)
        let width = min(370, bounds.width - 32)
        let image = NSImageView(image: icon)
        image.frame = CGRect(x: (width - 80) / 2, y: 18, width: 80, height: 80)
        image.imageScaling = .scaleProportionallyUpOrDown
        card.addSubview(image)

        var y: CGFloat = 109
        func label(_ text: String, font: NSFont, color: NSColor, lines: Int) {
            let label = NSTextField(wrappingLabelWithString: text)
            label.font = font
            label.textColor = color
            label.alignment = .center
            label.maximumNumberOfLines = lines
            label.cell?.truncatesLastVisibleLine = true
            label.preferredMaxLayoutWidth = width - 40
            let height = ceil(label.fittingSize.height)
            label.frame = CGRect(x: 20, y: y, width: width - 40, height: height)
            card.addSubview(label)
            y += height + 9
        }
        label(title, font: .systemFont(ofSize: 17, weight: .semibold), color: .labelColor, lines: 3)
        if !detail.isEmpty {
            label(detail, font: .systemFont(ofSize: 13), color: .labelColor, lines: 3)
        }
        if let context {
            label(context, font: .systemFont(ofSize: 12), color: .secondaryLabelColor, lines: 3)
        }
        y += 11
        let buttonWidth = (width - 50) / 2
        for (index, button) in [cancelButton, confirmButton].enumerated() {
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.frame = CGRect(x: 20 + CGFloat(index) * (buttonWidth + 10), y: y,
                                  width: buttonWidth, height: 36)
            button.target = self
            button.action = #selector(choose(_:))
            card.addSubview(button)
        }
        if destructive {
            confirmButton.hasDestructiveAction = true
            confirmButton.bezelColor = .systemRed
        }
        let height = y + 54
        card.frame = CGRect(x: round((bounds.width - width) / 2), y: round((bounds.height - height) / 2),
                            width: width, height: height)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    @objc private func choose(_ sender: NSButton) {
        finish(sender === confirmButton && window?.isVisible == true && window?.ignoresMouseEvents == false)
    }

    func cancel() { finish(false) }

    private func finish(_ accepted: Bool) {
        let handler = reply
        reply = nil
        handler?(accepted)
    }

    override func mouseDown(with event: NSEvent) {
        if !card.frame.contains(convert(event.locationInWindow, from: nil)) { cancel() }
    }

    // The window routes keys here before the search field or a folder can
    // interpret Return as a request to launch the selected application.
    func handleKey(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        switch event.keyCode {
        case 53, 36, 76: cancel()
        case 48:
            window?.makeFirstResponder(window?.firstResponder === cancelButton ? confirmButton : cancelButton)
        case 49 where event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty:
            if window?.firstResponder === confirmButton { confirmButton.performClick(nil) }
            else { cancel() }
        case 12 where event.modifierFlags.contains(.command): NSApp.terminate(nil)
        default: break
        }
    }
}

enum NoticeKind {
    case success, info, warning, error

    @MainActor var symbol: (name: String, color: NSColor, description: String) {
        switch self {
        case .success: return ("checkmark.circle.fill", .systemGreen, "成功")
        case .info: return ("info.circle.fill", .systemBlue, "信息")
        case .warning: return ("exclamationmark.triangle.fill", .systemOrange, "警告")
        case .error: return ("xmark.circle.fill", .systemRed, "错误")
        }
    }
}

// A shared, noninteractive material behind the notice or the gesture controls.
// Keep it separate from the darker confirmation card.
class NoticeCapsule: NSView {
    static let inset: CGFloat = 14
    static let textX: CGFloat = 38
    static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private let backdrop: NSView
    private let icon = NSImageView()
    private(set) var kind: NoticeKind

    init(frame: CGRect, kind: NoticeKind) {
        self.kind = kind
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            // Keep labels and the accent-colored action legible over light wallpapers.
            let shade = NSView()
            shade.wantsLayer = true
            shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.30).cgColor
            glass.contentView = shade
            backdrop = glass
        } else {
            let effect = NSVisualEffectView()
            effect.blendingMode = .withinWindow
            effect.material = .hudWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            backdrop = effect
        }
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        layer?.shadowRadius = 5
        layer?.shadowOpacity = 0.15
        addSubview(backdrop)
        icon.imageScaling = .scaleProportionallyUpOrDown
        setKind(kind)
        addSubview(icon)
    }

    required init?(coder: NSCoder) { fatalError() }

    fileprivate func setKind(_ kind: NoticeKind) {
        self.kind = kind
        let symbol = kind.symbol
        icon.image = NSImage(systemSymbolName: symbol.name, accessibilityDescription: symbol.description)
        icon.contentTintColor = symbol.color
    }

    func layoutCapsule(iconY: CGFloat) {
        let radius = bounds.height <= 36 ? bounds.height / 2 : 16
        backdrop.frame = bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if #available(macOS 26, *), let glass = backdrop as? NSGlassEffectView {
            glass.cornerRadius = radius
        } else {
            backdrop.layer?.cornerRadius = radius
        }
        // SF Symbols include optical padding around the 16-point glyph.
        icon.frame = CGRect(x: Self.inset - 2, y: iconY - 10, width: 20, height: 20)
    }
}

final class PanelNotice: NoticeCapsule {
    private let label = NSTextField(wrappingLabelWithString: "")
    var message: String { label.stringValue }
    private var naturalTextWidth: CGFloat = 0

    init(_ message: String, kind: NoticeKind = .warning) {
        super.init(frame: .zero, kind: kind)
        label.font = Self.font
        label.textColor = .labelColor
        label.cell?.truncatesLastVisibleLine = true
        addSubview(label)
        setMessage(message)
    }

    private func setMessage(_ text: String) {
        label.stringValue = text
        label.preferredMaxLayoutWidth = 0
        naturalTextWidth = ceil(label.fittingSize.width)
    }

    func replace(with message: String, kind: NoticeKind) {
        // Crossfade in place, including when a new result interrupts dismissal.
        layer?.removeAnimation(forKey: "noticeVisibility")
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.15
        layer?.add(fade, forKey: kCATransition)
        setKind(kind)
        setMessage(message)
    }

    static func transition(visible: Bool, reduceMotion: Bool) -> CAAnimationGroup {
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = visible ? 0 : 1
        opacity.toValue = visible ? 1 : 0
        var effects = [opacity]
        if !reduceMotion {
            // Position is relative to the flipped launcher, independent of folder reflow.
            let slide = CABasicAnimation(keyPath: "position.y")
            slide.isAdditive = true
            slide.fromValue = visible ? -6 : 0
            slide.toValue = visible ? 0 : -6
            effects.append(slide)
        }
        let group = CAAnimationGroup()
        group.duration = visible ? 0.2 : 0.15
        group.timingFunction = CAMediaTimingFunction(name: visible ? .easeOut : .easeIn)
        group.animations = effects
        group.fillMode = .forwards
        group.isRemovedOnCompletion = visible
        return group
    }

    func animateVisibility(_ visible: Bool, completion: (() -> Void)? = nil) {
        guard let layer else { completion?(); return }
        let group = Self.transition(visible: visible, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        layer.add(group, forKey: "noticeVisibility")
        CATransaction.commit()
    }

    // Folder titles can be wider than search. Reflow without restarting the
    // notice timer if a folder opens or closes while a message is visible.
    func place(in area: CGRect, avoiding title: CGRect?) {
        var left = area.minX
        if let title, title.intersects(area) {
            left = max(area.minX, min(area.maxX - 64, title.maxX + 10))
        }
        let width = min(area.maxX - left, Self.textX + naturalTextWidth + Self.inset)
        let textWidth = max(1, width - Self.textX - Self.inset)
        label.maximumNumberOfLines = area.height >= 56 ? 3 : 2
        label.preferredMaxLayoutWidth = textWidth
        let measuredHeight = ceil(label.fittingSize.height)
        let height = min(area.height, max(36, measuredHeight + 12))
        frame = CGRect(x: left, y: area.midY - height / 2, width: width, height: height)
        layoutCapsule(iconY: bounds.midY)
        let textHeight = min(height - 6, measuredHeight)
        label.frame = CGRect(x: Self.textX, y: (height - textHeight) / 2, width: textWidth, height: textHeight)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
