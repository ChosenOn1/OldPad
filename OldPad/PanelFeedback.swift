import AppKit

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

final class PanelNotice: TopView {
    let message: String
    private let glass = PanelGlass(radius: 16)
    private let icon = NSImageView()
    private let label: NSTextField
    private let naturalTextWidth: CGFloat

    init(_ message: String) {
        self.message = message
        let text = NSTextField(wrappingLabelWithString: message)
        text.font = .systemFont(ofSize: 13, weight: .medium)
        naturalTextWidth = ceil(text.fittingSize.width)
        label = text
        super.init(frame: .zero)
        addSubview(glass)
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        icon.contentTintColor = .systemYellow
        glass.addSubview(icon)
        label.cell?.truncatesLastVisibleLine = true
        glass.addSubview(label)
    }

    // Folder titles can be wider than search. Reflow without restarting the
    // notice timer if a folder opens or closes while a message is visible.
    func place(in area: CGRect, avoiding title: CGRect?) {
        var left = area.minX
        if let title, title.intersects(area) {
            left = max(area.minX, min(area.maxX - 64, title.maxX + 10))
        }
        let inset: CGFloat = 14
        let textX = inset + 18 + 6
        let width = min(area.maxX - left, textX + naturalTextWidth + inset)
        let textWidth = max(1, width - textX - inset)
        label.maximumNumberOfLines = area.height >= 56 ? 3 : 2
        label.preferredMaxLayoutWidth = textWidth
        let measuredHeight = ceil(label.fittingSize.height)
        let height = min(area.height, max(36, measuredHeight + 12))
        frame = CGRect(x: left, y: area.midY - height / 2, width: width, height: height)
        glass.frame = bounds
        icon.frame = CGRect(x: inset, y: height / 2 - 9, width: 18, height: 18)
        let textHeight = min(height - 6, measuredHeight)
        label.frame = CGRect(x: textX, y: (height - textHeight) / 2, width: textWidth, height: textHeight)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
