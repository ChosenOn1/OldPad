import AppKit

/// Only the edge next to the Dock hands a local drag over to AppKit.
@MainActor
final class DockDrag: NSObject, NSDraggingSource {
    #if OLDPAD_QA
    var region: DockRegion
    #else
    let region: DockRegion
    #endif

    init(screen: NSScreen) {
        let orientation = UserDefaults.standard.persistentDomain(forName: "com.apple.dock")?["orientation"] as? String
        region = DockRegion(frame: screen.frame, visible: screen.visibleFrame, orientation: orientation)
    }

    func contains(_ point: CGPoint) -> Bool { region.contains(point) }

    #if OLDPAD_QA
    var inspect: ((NSDraggingItem) -> Void)?
    #endif

    func begin(app: AppEntry, image: CGImage, frame: CGRect, event: NSEvent, in view: NSView) {
        guard app.url.isFileURL else { return }
        let item = NSDraggingItem(pasteboardWriter: app.url as NSURL)
        item.setDraggingFrame(frame, contents: NSImage(cgImage: image, size: frame.size))
        #if OLDPAD_QA
        inspect?(item)
        #else
        // The frame and mouse event both refer to the current grab location.
        // The grid is already restored, so there is no second landing to animate.
        let session = view.beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
        #endif
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        operationMask(for: context)
    }

    func operationMask(for context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .generic : []
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}
