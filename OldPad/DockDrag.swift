import AppKit

/// Only the edge next to the Dock hands a local drag over to AppKit. In
/// particular, stop short of the normal left/right page-turn margins.
@MainActor
final class DockDrag: NSObject, NSDraggingSource {
    private let bounds: CGRect
    private let edge: NSRectEdge
    private let inset: CGFloat

    init(screen: NSScreen) {
        let frame = screen.frame
        let visible = screen.visibleFrame
        bounds = CGRect(origin: .zero, size: frame.size)
        // Use the visible inset for a pinned Dock. An auto-hidden Dock has
        // almost no inset, so leave a narrow strip for the system drag to start.
        let orientation = UserDefaults.standard.persistentDomain(forName: "com.apple.dock")?["orientation"] as? String
        switch orientation {
        case "left":
            edge = .minX
            inset = max(12, visible.minX - frame.minX + 2)
        case "right":
            edge = .maxX
            inset = max(12, frame.maxX - visible.maxX + 2)
        default:
            edge = .maxY // Surface uses a top-left origin.
            inset = max(20, visible.minY - frame.minY + 2)
        }
    }

    func contains(_ point: CGPoint) -> Bool {
        guard point.x >= 0, point.y >= 0, point.x <= bounds.maxX, point.y <= bounds.maxY else { return false }
        switch edge {
        case .minX: return point.x <= inset
        case .maxX: return point.x >= bounds.maxX - inset
        default: return point.y >= bounds.maxY - inset
        }
    }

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
