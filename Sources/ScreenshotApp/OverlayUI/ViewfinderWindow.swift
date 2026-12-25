import AppKit

enum ViewfinderCommand {
    case cancel, copyColor, copyImage, save, undo

    init?(event: NSEvent, mouseButtons: Int, selected: Bool = false) {
        guard event.type == .keyDown, !event.isARepeat else { return nil }
        let modifiers = event.modifierFlags.intersection(CaptureShortcut.supportedModifiers)
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "\u{1b}": self = .cancel
        case "c" where modifiers == .command && mouseButtons == 0:
            self = selected ? .copyImage : .copyColor
        case "s" where modifiers == .command && selected && mouseButtons == 0: self = .save
        case "z" where modifiers == .command && selected && mouseButtons == 0: self = .undo
        case "\r", "\u{3}":
            guard selected, modifiers.isEmpty, mouseButtons == 0 else { return nil }
            self = .copyImage
        default: return nil
        }
    }
}

@MainActor
final class ViewfinderWindow: NSWindow {
    let displayID: CGDirectDisplayID
    let canvas: ViewfinderCanvas
    var safeArea: CGRect
    weak var controller: ViewfinderController?

    init(displayID: CGDirectDisplayID, geometry: DisplayGeometry, frozen: ViewfinderFrame) {
        self.displayID = displayID
        safeArea = geometry.safeArea
        let bounds = CGRect(origin: .zero, size: geometry.frame.size)
        canvas = ViewfinderCanvas(frame: bounds, frozen: frozen)
        super.init(contentRect: geometry.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        isRestorable = false
        animationBehavior = .none
        hasShadow = false
        acceptsMouseMovedEvents = true
        contentView = canvas
        setFrame(geometry.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func canvasPoint(_ global: CGPoint) -> CGPoint {
        canvas.convert(convertPoint(fromScreen: global), from: nil)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.contains(.command),
           controller?.key(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            if controller?.key(event) == true { return }
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
            if controller?.pointer(event, in: self) == true { return }
        default: break
        }
        super.sendEvent(event)
    }
}
