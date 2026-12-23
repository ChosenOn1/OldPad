import AppKit

/// A nonmodal notice in the launcher's search area. The commands stay out
/// of the search field's key loop but remain separate VoiceOver buttons.
final class GestureBanner: NoticeCapsule {
    let guideButton = NSButton(title: "如何解决", target: nil, action: nil)
    let dismissButton = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)!,
                                 target: nil, action: nil)
    var onGuide: (() -> Void)?
    var onDismiss: (() -> Void)?

    static let minimumWidth: CGFloat = 144

    init(area: CGRect) {
        let label = NSTextField(labelWithString: "四指捏合可能与系统冲突")
        label.font = NoticeCapsule.font
        let textX = NoticeCapsule.textX
        let guideWidth: CGFloat = 66
        let closeWidth: CGFloat = 30
        var textWidth = ceil(label.fittingSize.width)
        let inlineWidth = textX + textWidth + 8 + guideWidth + closeWidth
        let stacked = inlineWidth > area.width
        if textX + textWidth + NoticeCapsule.inset > area.width {
            label.stringValue = "四指捏合冲突"
            textWidth = ceil(label.fittingSize.width)
        }
        let stackedWidth = max(Self.minimumWidth, textX + textWidth + NoticeCapsule.inset)
        let width = min(area.width, stacked ? stackedWidth : inlineWidth)
        let height: CGFloat = stacked ? min(48, area.height) : 36
        super.init(frame: CGRect(x: area.minX, y: area.midY - height / 2, width: width, height: height),
                   kind: .warning)

        // The unflipped view places the text above the actions on narrow displays.
        let textY = stacked ? round(height * 0.75) : bounds.midY
        layoutCapsule(iconY: textY)

        label.textColor = .labelColor
        label.frame = CGRect(x: textX, y: textY - 9, width: textWidth, height: 18)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)

        let actionX = stacked ? floor((width - guideWidth) / 2) : width - closeWidth - guideWidth
        let actionHeight = stacked ? height / 2 : height
        guideButton.frame = CGRect(x: actionX, y: 0, width: guideWidth, height: actionHeight)
        dismissButton.frame = CGRect(x: width - closeWidth, y: 0,
                                     width: 26, height: actionHeight)
        dismissButton.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        dismissButton.contentTintColor = .secondaryLabelColor
        dismissButton.setAccessibilityLabel("关闭本次手势提醒")
        dismissButton.toolTip = "本次运行期间不再提示"
        guideButton.toolTip = "在 OldPad 设置中查看操作指引"
        guideButton.attributedTitle = NSAttributedString(string: guideButton.title, attributes: [
            .font: NoticeCapsule.font,
            .foregroundColor: NSColor.controlAccentColor
        ])
        for button in [guideButton, dismissButton] {
            button.isBordered = false
            button.refusesFirstResponder = true
            button.target = self
            button.action = #selector(choose(_:))
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func choose(_ sender: NSButton) {
        guard !isHiddenOrHasHiddenAncestor, let window, window.isVisible, !window.ignoresMouseEvents else { return }
        if sender === guideButton { onGuide?() }
        else if sender === dismissButton { onDismiss?() }
    }
}
