import AppKit

struct ToolbarLayout {
    static let width: CGFloat = 366
    static let height: CGFloat = 36
    let bar: CGRect
    let panel: CGRect?

    init(selection: CGRect, safeArea: CGRect, panelHeight: CGFloat, pinned: CGPoint?) {
        let available = safeArea.insetBy(dx: min(6, safeArea.width / 10), dy: min(6, safeArea.height / 10))
        let extra = panelHeight > 0 ? panelHeight + 5 : 0
        let scale = min(1, available.width / Self.width, available.height / (Self.height + extra))
        let width = Self.width * scale
        let height = Self.height * scale
        let space = extra * scale
        let x = min(available.maxX - width, max(available.minX, pinned?.x ?? selection.maxX - width))
        let gap = 9 + max(0, 14 - selection.height / 2)
        let down = max(selection.maxY + gap, selection.height < 28 ? available.minY + 39 : available.minY)
        let up = min(selection.minY - gap, selection.height < 28 ? available.maxY - 39 : available.maxY) - height
        let proposed: CGFloat
        var flip: Bool
        if let pinned {
            proposed = pinned.y
            flip = proposed + height + space > available.maxY
        } else if down + height + space <= available.maxY {
            proposed = down
            flip = false
        } else if up - space >= available.minY {
            proposed = up
            flip = true
        } else {
            proposed = selection.maxY - height - 9
            flip = true
        }
        let y = min(available.maxY - height - (flip ? 0 : space),
                    max(available.minY + (flip ? space : 0), proposed))
        bar = CGRect(x: x, y: y, width: width, height: height)
        panel = extra > 0 ? CGRect(x: x, y: flip ? y - space : y + height + 5 * scale,
                                   width: width, height: panelHeight * scale) : nil
    }
}

enum ToolbarAction: Equatable {
    case choose(AnnotationTool), undo, save, cancel, complete
    case ink(Ink), fill(Bool), lineWidth(CGFloat), diameter(CGFloat), fontSize(CGFloat), mosaic(MosaicMode)
    case moveBar

    func apply(to style: inout ToolStyle) {
        switch self {
        case .ink(let ink): style.ink = ink
        case .fill(let filled): style.filled = filled
        case .lineWidth(let width): style.lineWidth = width
        case .diameter(let size): style.diameter = size
        case .fontSize(let size): style.fontSize = size
        case .mosaic(let mode): style.mosaic = mode
        default: break
        }
    }
}

@MainActor
private final class ToolButton: NSButton {
    let command: ToolbarAction

    private static func toolImage(_ tool: AnnotationTool, active: Bool) -> NSImage? {
        let symbol: String
        switch tool {
        case .rectangle: symbol = "rectangle"
        case .ellipse: symbol = "circle"
        case .arrow: symbol = "arrow.up.right"
        case .pen: symbol = "pencil.tip"
        case .mosaic, .text:
            // Keep the checkerboard black and white even when the button is selected.
            let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
                let ink = active ? NSColor(srgbRed: 0.04, green: 0.51, blue: 0.22, alpha: 1) : .black
                if tool == .mosaic {
                    ink.setFill()
                    bounds.fill()
                    for row in 0 ..< 4 {
                        for column in 0 ..< 4 {
                            let dark = (row + column).isMultiple(of: 2)
                            (dark ? NSColor.black : NSColor.white).setFill()
                            NSRect(x: 1 + 4 * column, y: 13 - 4 * row, width: 4, height: 4).fill()
                        }
                    }
                } else {
                    let frame = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75),
                                             xRadius: 2.5, yRadius: 2.5)
                    frame.lineWidth = 1.5
                    ink.setStroke()
                    frame.stroke()
                    ink.setFill()
                    NSRect(x: 4, y: 12, width: 10, height: 2).fill()
                    NSRect(x: 8, y: 4, width: 2, height: 8).fill()
                }
                return true
            }
            image.accessibilityDescription = tool.rawValue
            return image
        }
        return symbolImage(symbol, hint: tool.rawValue)
    }

    private static func symbolImage(_ name: String, hint: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: hint)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
    }

    init(_ command: ToolbarAction, title: String, symbol: String?, hint: String,
         frame: CGRect, active: Bool, tint: NSColor?) {
        self.command = command
        super.init(frame: frame)
        isBordered = false
        self.title = title
        font = .systemFont(ofSize: 12, weight: .medium)
        if case .choose(let tool) = command {
            image = Self.toolImage(tool, active: active)
        } else if let symbol {
            image = Self.symbolImage(symbol, hint: hint)
        }
        if image != nil { imagePosition = .imageOnly }
        toolTip = hint
        setAccessibilityLabel(hint)
        wantsLayer = true
        layer?.cornerRadius = 6
        contentTintColor = tint ?? (active ? .systemGreen : .labelColor)
        if active { layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.18).cgColor }
        if case .ink(let ink) = command {
            self.title = ""
            let swatch = CALayer()
            swatch.frame = CGRect(x: (frame.width - 16) / 2, y: (frame.height - 16) / 2, width: 16, height: 16)
            swatch.cornerRadius = 8
            swatch.backgroundColor = ink.color
            swatch.borderColor = NSColor.black.withAlphaComponent(0.16).cgColor
            swatch.borderWidth = 0.75
            layer?.addSublayer(swatch)
            if active {
                layer?.borderColor = NSColor.systemGreen.cgColor
                layer?.borderWidth = 1.5
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class EditorToolbar {
    private struct Configuration: Equatable {
        let tool: AnnotationTool?
        let style: ToolStyle
        let canUndo: Bool
    }

    let bar = NSView()
    let panel = NSView()
    var pinned: CGPoint?
    private var configuration: Configuration?
    private var panelHeight: CGFloat = 0

    init() {
        for view in [bar, panel] {
            view.wantsLayer = true
            view.appearance = NSAppearance(named: .aqua)
            view.layer?.backgroundColor = NSColor(white: 0.99, alpha: 1).cgColor
            view.layer?.cornerRadius = 10
            view.layer?.shadowOpacity = 0.26
            view.layer?.shadowRadius = 7
            view.layer?.shadowOffset = CGSize(width: 0, height: -2)
            view.layer?.borderWidth = 0.5
            view.layer?.borderColor = NSColor.black.withAlphaComponent(0.12).cgColor
            view.isHidden = true
        }
    }

    func hide() { bar.isHidden = true; panel.isHidden = true }

    func update(state: EditorState, selection: CGRect, safeArea: CGRect, canUndo: Bool) {
        let next = Configuration(tool: state.tool, style: state.style, canUndo: canUndo)
        if next != configuration {
            configuration = next
            build(next)
        }
        let layout = ToolbarLayout(selection: selection, safeArea: safeArea, panelHeight: panelHeight, pinned: pinned)
        bar.isHidden = false
        bar.frame = layout.bar
        bar.bounds.size = CGSize(width: ToolbarLayout.width, height: ToolbarLayout.height)
        panel.isHidden = layout.panel == nil
        if let frame = layout.panel {
            panel.frame = frame
            panel.bounds.size = CGSize(width: ToolbarLayout.width, height: panelHeight)
        }
    }

    func action(at point: CGPoint) -> ToolbarAction? {
        for view in [bar, panel] where !view.isHidden && view.frame.contains(point) {
            let local = view.convert(point, from: view.superview)
            for case let button as ToolButton in view.subviews where button.frame.contains(local) {
                return button.isEnabled ? button.command : .moveBar
            }
            return .moveBar
        }
        return nil
    }

    private func build(_ config: Configuration) {
        bar.subviews = []
        panel.subviews = []
        let grip = NSTextField(labelWithString: "⠿")
        grip.textColor = .tertiaryLabelColor
        grip.frame = CGRect(x: 7, y: 7, width: 14, height: 20)
        bar.addSubview(grip)
        var x: CGFloat = 22
        func button(_ action: ToolbarAction, _ hint: String, _ symbol: String? = nil, tint: NSColor? = nil) {
            let control = ToolButton(action, title: String(hint.prefix(1)), symbol: symbol, hint: hint,
                                     frame: CGRect(x: x, y: 3, width: 31, height: 30),
                                     active: config.tool.map { .choose($0) == action } ?? false, tint: tint)
            control.isEnabled = action != .undo || config.canUndo
            bar.addSubview(control)
            x += 33
        }
        for tool in AnnotationTool.allCases { button(.choose(tool), tool.rawValue) }
        let separator = NSBox(frame: CGRect(x: x + 2, y: 8, width: 1, height: 20))
        separator.boxType = .separator
        bar.addSubview(separator)
        x += 8
        button(.undo, "撤销 ⌘Z", "arrow.uturn.backward")
        button(.save, "保存 ⌘S", "arrow.down.to.line")
        button(.cancel, "取消截图", "xmark", tint: .systemRed)
        button(.complete, "完成 ↩ / ⌘C", "checkmark", tint: .systemGreen)

        panelHeight = 0
        guard let tool = config.tool else { return }
        let style = config.style
        panelHeight = tool == .mosaic ? 82 : 38
        func option(_ action: ToolbarAction, _ label: String, _ active: Bool, _ x: CGFloat, _ width: CGFloat,
                    y: CGFloat = 5, symbol: String? = nil, hint: String? = nil) {
            panel.addSubview(ToolButton(action, title: label, symbol: symbol, hint: hint ?? label,
                                        frame: CGRect(x: x, y: y, width: width, height: 28),
                                        active: active, tint: nil))
        }
        if tool == .mosaic {
            for (index, mode) in MosaicMode.allCases.enumerated() {
                option(.mosaic(mode), mode.rawValue, style.mosaic == mode, 7 + CGFloat(index) * 118, 116, y: 49)
            }
            if style.mosaic == .brush {
                for (index, size) in ToolStyle.diameters.enumerated() {
                    option(.diameter(size), "\(Int(size))", style.diameter == size, 8 + CGFloat(index) * 36, 34,
                           y: 20, hint: "直径 \(Int(size)) 点")
                }
            }
            let note = NSTextField(labelWithString: "遮挡隐私信息建议使用实心遮挡")
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            note.frame = CGRect(x: 12, y: 3, width: 340, height: 16)
            panel.addSubview(note)
            return
        }
        if tool == .text {
            for (index, size) in ToolStyle.fontSizes.enumerated() {
                option(.fontSize(size), "\(Int(size))", style.fontSize == size, 9 + CGFloat(index) * 46, 44,
                       hint: "字号 \(Int(size)) 点")
            }
        } else {
            let shape = tool == .rectangle || tool == .ellipse
            if shape {
                let symbol = tool == .ellipse ? "circle" : "square"
                option(.fill(false), "空心", !style.filled, 6, 30, symbol: symbol)
                option(.fill(true), "实心", style.filled, 37, 30, symbol: symbol + ".fill")
            }
            if !shape || !style.filled {
                for (index, width) in ToolStyle.lineWidths.enumerated() {
                    let start: CGFloat = shape ? 71 : 10
                    option(.lineWidth(width), ["细", "中", "粗"][index], style.lineWidth == width,
                           start + CGFloat(index) * 31, 30, hint: "线宽 \(Int(width)) 点")
                }
            }
        }
        for (index, ink) in Ink.allCases.enumerated() {
            option(.ink(ink), ink.rawValue, style.ink == ink, 177 + CGFloat(index) * 31, 28)
        }
    }
}
