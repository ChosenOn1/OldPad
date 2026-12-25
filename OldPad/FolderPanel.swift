import AppKit
import QuartzCore

private final class FolderTitleField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? {
        isEditable ? super.hitTest(point) : nil
    }

    override func mouseDown(with event: NSEvent) {
        if currentEditor() == nil { selectText(nil) }
        else { super.mouseDown(with: event) }
    }
}

/// The wallpaper beneath this view is already blurred. Keep the glass static
/// so only the grid needs to move during paging.
final class FolderPanel: TopView, NSTextFieldDelegate {
    enum Content {
        case folder(AppFolder)
        case hiddenApps([AppEntry])
    }

    let folder: AppFolder?
    var showsHiddenApps: Bool { folder == nil }
    let deck: PageDeck
    let titleField: NSTextField = FolderTitleField()
    // Keep the full-screen hit target stationary. Only the title and card move.
    let motionView = TopView()
    private let card = TopView()
    private var savedTitle: String
    private var endingEdit = false
    var cardFrame: CGRect { motionView.convert(card.frame, to: self) }
    var titleFrame: CGRect { motionView.convert(titleField.frame, to: self) }
    var visibleMotion: (transform: CATransform3D, opacity: Float)? {
        guard let layer = motionView.layer?.presentation() else { return nil }
        return (layer.transform, layer.opacity)
    }
    var sourceFrame: CGRect?
    private var closing = false
    var editing: Bool { titleField.currentEditor() != nil }
    var onClose: (() -> Void)?
    var onRename: ((String) -> Void)?

    init(content: Content, root: GridGeometry, icons: IconBank, page: Int, reusing artwork: GridArtwork) {
        let apps: [AppEntry]
        switch content {
        case .folder(let group):
            folder = group
            savedTitle = group.title
            apps = group.apps
        case .hiddenApps(let entries):
            folder = nil
            savedTitle = "隐藏的应用"
            apps = entries
        }
        let geo = GridGeometry(folderFor: root, appCount: apps.count)
        deck = PageDeck(geo: geo, icons: icons, isInsideFolder: true)
        super.init(frame: CGRect(origin: .zero, size: root.size))
        wantsLayer = true

        let centered = (bounds.height - geo.size.height) / 2 + 16
        let preferred = min(bounds.height - geo.size.height - 24, max(root.search.maxY + 5, centered))
        let top = max(root.folderArea.lowerBound, min(preferred, root.folderArea.upperBound - geo.size.height)).rounded()
        let offset = GridGeometry.folderTitleOffset
        motionView.frame = CGRect(x: (bounds.midX - geo.size.width / 2).rounded(), y: top - offset,
                                  width: geo.size.width, height: geo.size.height + offset)
        motionView.wantsLayer = true
        addSubview(motionView)

        card.frame = CGRect(origin: CGPoint(x: 0, y: offset), size: geo.size)
        card.wantsLayer = true
        card.layer?.cornerRadius = 24
        card.layer?.cornerCurve = .continuous
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.white.withAlphaComponent(0.34).cgColor
        let glass = CAGradientLayer()
        glass.frame = card.bounds
        glass.colors = [0.34, 0.20, 0.14, 0.20, 0.32].map { NSColor.white.withAlphaComponent($0).cgColor }
        glass.locations = [0, 0.025, 0.52, 0.975, 1]
        card.layer?.addSublayer(glass)
        motionView.addSubview(card)

        let width = min(440, card.bounds.width)
        titleField.frame = CGRect(x: (bounds.midX - width / 2).rounded() - motionView.frame.minX, y: 0,
                                  width: width, height: 36)
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        titleField.font = .systemFont(ofSize: 26, weight: .light)
        titleField.alignment = .center
        titleField.textColor = NSColor.white.withAlphaComponent(0.90)
        titleField.cell?.usesSingleLineMode = true
        titleField.isAutomaticTextCompletionEnabled = false
        titleField.stringValue = savedTitle
        titleField.isEditable = !showsHiddenApps
        titleField.isSelectable = !showsHiddenApps
        titleField.setAccessibilityLabel(showsHiddenApps ? savedTitle : "分组名称")
        if !showsHiddenApps { titleField.delegate = self }
        motionView.addSubview(titleField)

        deck.frame = card.bounds
        card.addSubview(deck)
        let dots = PageDots()
        dots.wantsLayer = true
        card.addSubview(dots)
        dots.onPick = { [weak self] page in
            self?.finishEditing(commit: true)
            self?.deck.go(page)
        }
        deck.onPage = { [weak dots] page, count, animate in
            dots?.refresh(page, count: count, geo: geo, animate: animate)
        }
        deck.onBlank = { [weak self] in
            guard let self else { return }
            if showsHiddenApps { onClose?() }
            else { finishEditing(commit: true) }
        }
        deck.displayGrid(apps.map(GridItem.app), at: page, reusing: artwork)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    // During the return flight the main grid already owns input and focus.
    func retire() {
        closing = true
        onClose = nil
        onRename = nil
        deck.cancelPress()
        setAccessibilityChildren([])
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !closing else { return nil }
        let hit = super.hitTest(point)
        return hit === motionView ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        finishEditing(commit: true)
        if !cardFrame.contains(point) { onClose?() }
    }

    func editName() {
        guard !showsHiddenApps else { return }
        titleField.selectText(nil)
    }

    func finishEditing(commit: Bool) {
        guard !endingEdit, let editor = titleField.currentEditor() else { return }
        // Resigning the field editor calls controlTextDidEndEditing synchronously.
        // Keep one commit boundary, including when the user cancels with Escape.
        endingEdit = true
        defer { endingEdit = false }
        let name = commit ? editor.string : savedTitle
        window?.makeFirstResponder(self)
        applyName(name)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard !endingEdit else { return }
        applyName(titleField.stringValue)
    }

    private func applyName(_ value: String) {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        titleField.stringValue = name.isEmpty ? savedTitle : name
        guard !name.isEmpty, name != savedTitle else { return }
        savedTitle = name
        onRename?(name)
    }

    func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = Int(event.keyCode)
        if let editor = titleField.currentEditor() as? NSTextView {
            guard !editor.hasMarkedText() else { return false }
            if modifiers == .command {
                switch key {
                case 0: editor.selectAll(nil)
                case 6: editor.undoManager?.undo()
                case 7: editor.cut(nil)
                case 8: editor.copy(nil)
                case 9: editor.pasteAsPlainText(nil)
                default: return false
                }
                return true
            }
            if modifiers == [.command, .shift], key == 6 {
                editor.undoManager?.redo()
                return true
            }
            guard modifiers.isEmpty, [36, 76, 53].contains(key) else { return false }
            finishEditing(commit: key != 53)
            return true
        }
        if modifiers == .command, key == 123 || key == 124 {
            deck.go(deck.page + (key == 123 ? -1 : 1))
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch key {
        case 53: onClose?()
        case 36, 76: deck.openSelected()
        case 123: deck.moveSelection(-1)
        case 124: deck.moveSelection(1)
        case 125: deck.moveSelection(deck.geo.columns)
        case 126: deck.moveSelection(-deck.geo.columns)
        case 116: deck.go(deck.page - 1)
        case 121: deck.go(deck.page + 1)
        default: return false
        }
        return true
    }
}
