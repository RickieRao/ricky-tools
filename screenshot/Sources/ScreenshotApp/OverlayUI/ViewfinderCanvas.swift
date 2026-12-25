import AppKit

extension CGContext {
    /// Both AppKit views use a top-left origin. Flip only the target image rectangle.
    func drawTopDown(_ image: CGImage, in rect: CGRect) {
        saveGState()
        translateBy(x: 0, y: rect.maxY + rect.minY)
        scaleBy(x: 1, y: -1)
        interpolationQuality = .none
        draw(image, in: rect)
        restoreGState()
    }
}

@MainActor
final class ViewfinderCanvas: NSView {
    private let frozen: ViewfinderFrame
    private let magnifier: ViewfinderMagnifier
    let mapping: PixelMapping
    let renderer: FrameRenderer
    let toolbar = EditorToolbar()
    private var selected: CGRect?
    private var showHandles = false
    private var sizeLabel = ""
    private var safeArea = CGRect.zero
    private var tiles: [Int: RenderPatch] = [:]
    private var arrows: [Annotation] = []
    private var arrowsAwaitingTiles: [Annotation] = []
    private var patchAwaitingTiles: RenderPatch?
    private var draftPatch: RenderPatch?
    private var baseID: UUID?
    private var baseTask: Task<Void, Never>?
    private var draftTask: Task<Void, Never>?
    private var brush: CGRect?
    private let status = NSTextField(wrappingLabelWithString: "")
    private var messageTask: Task<Void, Never>?
    var onPointerMove: (() -> Void)?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    var displayedColor: String? { magnifier.isHidden ? nil : magnifier.sample?.hex }
    var isRendering: Bool { baseTask != nil || draftTask != nil }

    init(frame: CGRect, frozen: ViewfinderFrame) {
        self.frozen = frozen
        renderer = FrameRenderer(frozen: frozen)
        mapping = PixelMapping(canvas: frame.size, width: frozen.image.width, height: frozen.image.height)
        magnifier = ViewfinderMagnifier(image: frozen.image)
        super.init(frame: frame)
        wantsLayer = true
        magnifier.isHidden = true
        addSubview(magnifier)
        addSubview(toolbar.bar)
        addSubview(toolbar.panel)
        status.isHidden = true
        status.font = .systemFont(ofSize: 13, weight: .medium)
        status.alignment = .center
        status.textColor = .white
        status.backgroundColor = NSColor(white: 0.12, alpha: 0.96)
        status.drawsBackground = true
        status.wantsLayer = true
        status.layer?.cornerRadius = 8
        status.layer?.masksToBounds = true
        addSubview(status)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
            owner: self, userInfo: nil
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.black.cgColor)
        context.fill(bounds)
        context.drawTopDown(frozen.image, in: bounds)
        let shade = NSBezierPath(rect: bounds)
        if let selected {
            context.saveGState()
            context.clip(to: selected)
            func paint(_ patch: RenderPatch) {
                let rect = mapping.canvas(patch.rect)
                if dirtyRect.intersects(rect) { context.drawTopDown(patch.image, in: rect) }
            }
            for tile in tiles.values { paint(tile) }
            func paintArrows(_ strokes: [Annotation]) {
                guard !strokes.isEmpty else { return }
                context.saveGState()
                context.scaleBy(x: 1 / mapping.scaleX, y: 1 / mapping.scaleY)
                for arrow in strokes where dirtyRect.intersects(mapping.canvas(arrow.affectedArea)) {
                    arrow.drawInk(in: context)
                }
                context.restoreGState()
            }
            paintArrows(arrowsAwaitingTiles)
            if let patchAwaitingTiles { paint(patchAwaitingTiles) }
            paintArrows(arrows)
            if let draftPatch { paint(draftPatch) }
            context.restoreGState()
            shade.appendRect(selected)
            shade.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.42).setFill()
        shade.fill()
        if let selected { drawSelection(selected) }
        if let brush {
            let ring = NSBezierPath(ovalIn: brush)
            NSColor.black.setStroke()
            ring.lineWidth = 2.5
            ring.stroke()
            NSColor.white.setStroke()
            ring.lineWidth = 1
            ring.stroke()
        }
    }

    private func drawSelection(_ rect: CGRect) {
        let green = NSColor(srgbRed: 0.12, green: 0.88, blue: 0.5, alpha: 1)
        green.setStroke()
        NSBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5)).stroke()
        if showHandles {
            for handle in ResizeHandle.allCases {
                let center = handle.center(in: rect, canvas: bounds)
                let square = CGRect(origin: center, size: .zero).insetBy(dx: -3.5, dy: -3.5)
                let path = NSBezierPath(roundedRect: square, xRadius: 1.5, yRadius: 1.5)
                NSColor.white.setStroke()
                green.setFill()
                path.fill()
                path.stroke()
            }
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white
        ]
        let width = ceil(sizeLabel.size(withAttributes: attributes).width) + 14
        let label = labelFrame(for: rect, width: width)
        NSColor(white: 0.09, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: label, xRadius: 5, yRadius: 5).fill()
        sizeLabel.draw(at: CGPoint(x: label.minX + 7, y: label.minY + 4), withAttributes: attributes)
    }

    func labelFrame(for rect: CGRect, width: CGFloat) -> CGRect {
        let height: CGFloat = 23
        let x = max(safeArea.minX, min(rect.minX, safeArea.maxX - width))
        let obstacles = [toolbar.bar, toolbar.panel].filter { !$0.isHidden }.map(\.frame)
        let top = rect.minY - height - 9
        var candidates = [CGPoint(x: x, y: top)]
        if rect.width < width + 12 || rect.height < height + 16 {
            candidates += [CGPoint(x: rect.maxX + 42, y: max(safeArea.minY, min(rect.minY, safeArea.maxY - height))),
                           CGPoint(x: rect.minX - width - 42, y: max(safeArea.minY, min(rect.minY, safeArea.maxY - height)))]
        }
        candidates += [CGPoint(x: x, y: max(safeArea.minY, rect.minY + 9)),
                       CGPoint(x: x, y: (obstacles.map(\.minY).min() ?? rect.minY) - height - 6),
                       CGPoint(x: safeArea.minX, y: safeArea.minY),
                       CGPoint(x: safeArea.maxX - width, y: safeArea.maxY - height)]
        for origin in candidates {
            let frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
            if safeArea.contains(frame), !obstacles.contains(where: { $0.intersects(frame) }) { return frame }
        }
        return CGRect(x: x, y: safeArea.minY, width: width, height: height)
    }

    func update(state: EditorState, displayID: CGDirectDisplayID, area: CGRect, textUndo: Bool?) {
        let selection = state.visibleSelection.flatMap { $0.displayID == displayID ? $0 : nil }
        let next = selection.map { mapping.canvas($0.rect) }
        let handles = next != nil && !state.isAdjusting
        if selected != next || showHandles != handles || safeArea != area {
            safeArea = area
            selected = next
            sizeLabel = selection?.label ?? ""
            showHandles = handles
            needsDisplay = true
        }
        let previousBar = toolbar.bar.frame
        let previousPanel = toolbar.panel.isHidden ? nil : toolbar.panel.frame
        if handles, let next {
            toolbar.update(state: state, selection: next, safeArea: area, canUndo: textUndo ?? !state.history.isEmpty)
        } else { toolbar.hide() }
        if previousBar != toolbar.bar.frame || previousPanel != (toolbar.panel.isHidden ? nil : toolbar.panel.frame) {
            needsDisplay = true
        }
    }

    func render(history: [Annotation], draft: Annotation?) {
        // Only the prefix ending in a non-arrow needs a bitmap. Never make a new
        // pointer sample cancel a committed edit or wait for it to finish.
        let split = history.lastIndex { !$0.isArrow }.map { $0 + 1 } ?? 0
        updateBase(history[..<split])
        var next = Array(history[split...])
        if let draft, draft.isArrow { next.append(draft) }
        setArrows(next)
        renderDraft(history: history, draft: draft)
    }

    private func updateBase(_ base: ArraySlice<Annotation>) {
        // Commits have immutable IDs. Undo only pops the last item.
        guard baseID != base.last?.id || (base.isEmpty && !tiles.isEmpty) else { return }
        baseID = base.last?.id
        baseTask?.cancel()
        // Preserve the last drawn frame until the new tiles incorporate these
        // arrows and the just-committed patch. Later arrows go above both.
        let included = Set(base.map(\.id))
        let retained = (arrowsAwaitingTiles + arrows).filter { included.contains($0.id) }
        clearPendingOverlay()
        arrowsAwaitingTiles = retained
        patchAwaitingTiles = draftPatch
        if base.isEmpty { setTiles([:]) }
        baseTask = Task { [weak self, renderer] in
            do {
                let preview = try await renderer.preview(history: Array(base), draft: nil)
                try Task.checkCancellation()
                guard let self else { return }
                setTiles(preview.tiles)
                clearPendingOverlay()
            } catch {
                guard !Task.isCancelled else { return }
                self?.baseID = nil
                self?.showError("无法更新预览，请撤销或重试")
            }
            self?.baseTask = nil
        }
    }

    private func clearPendingOverlay() {
        for arrow in arrowsAwaitingTiles { setNeedsDisplay(mapping.canvas(arrow.affectedArea)) }
        if let patchAwaitingTiles { setNeedsDisplay(mapping.canvas(patchAwaitingTiles.rect)) }
        arrowsAwaitingTiles.removeAll()
        patchAwaitingTiles = nil
    }

    private func setArrows(_ next: [Annotation]) {
        let shared = zip(arrows, next).prefix { $0.id == $1.id }.count
        for arrow in arrows.dropFirst(shared) { setNeedsDisplay(mapping.canvas(arrow.affectedArea)) }
        for arrow in next.dropFirst(shared) { setNeedsDisplay(mapping.canvas(arrow.affectedArea)) }
        arrows = next
    }

    private func renderDraft(history: [Annotation], draft: Annotation?) {
        draftTask?.cancel()
        draftTask = nil
        guard let draft, !draft.isArrow else {
            setDraft(nil)
            return
        }
        draftTask = Task { [weak self, renderer] in
            do {
                // A mosaic must sample the full history, including the vector arrows.
                // Only install its patch. The tiles here already contain those arrows.
                let preview = try await renderer.preview(history: history, draft: draft)
                try Task.checkCancellation()
                self?.setDraft(preview.draft)
            } catch {
                guard !Task.isCancelled else { return }
                self?.showError("无法更新预览，请撤销或重试")
            }
            self?.draftTask = nil
        }
    }

    private func setDraft(_ next: RenderPatch?) {
        if let draftPatch { setNeedsDisplay(mapping.canvas(draftPatch.rect)) }
        if let next { setNeedsDisplay(mapping.canvas(next.rect)) }
        draftPatch = next
    }

    private func setTiles(_ next: [Int: RenderPatch]) {
        for (key, tile) in tiles where next[key]?.image !== tile.image {
            setNeedsDisplay(mapping.canvas(tile.rect))
        }
        for (key, tile) in next where tiles[key]?.image !== tile.image {
            setNeedsDisplay(mapping.canvas(tile.rect))
        }
        tiles = next
    }

    func setBrush(_ next: CGRect?) {
        guard brush != next else { return }
        if let brush { setNeedsDisplay(brush.insetBy(dx: -2, dy: -2)) }
        if let next { setNeedsDisplay(next.insetBy(dx: -2, dy: -2)) }
        brush = next
    }

    func showError(_ message: String) {
        messageTask?.cancel()
        status.stringValue = message
        let width = min(safeArea.width - 16, 440)
        status.preferredMaxLayoutWidth = width - 16
        let height = status.fittingSize.height + 16
        status.frame = CGRect(x: safeArea.midX - width / 2, y: safeArea.minY + 16, width: width, height: height)
        status.isHidden = false
        messageTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.status.isHidden = true
        }
    }

    func tearDown() {
        messageTask?.cancel()
        messageTask = nil
        baseTask?.cancel()
        baseTask = nil
        draftTask?.cancel()
        draftTask = nil
        tiles.removeAll()
        arrows.removeAll()
        arrowsAwaitingTiles.removeAll()
        patchAwaitingTiles = nil
        draftPatch = nil
        onPointerMove = nil
    }

    override func cursorUpdate(with event: NSEvent) { onPointerMove?() }
    override func mouseEntered(with event: NSEvent) { onPointerMove?() }
    override func mouseMoved(with event: NSEvent) { onPointerMove?() }
    override func mouseDragged(with event: NSEvent) { onPointerMove?() }
    override func mouseUp(with event: NSEvent) { onPointerMove?() }

    func showSample(at point: CGPoint, safeArea: CGRect, selecting: Bool = false) {
        if magnifier.selecting != selecting {
            magnifier.selecting = selecting
            magnifier.needsDisplay = true
        }
        let next = frozen.sample(at: point, in: bounds.size)
        if next != magnifier.sample {
            magnifier.sample = next
            magnifier.copyFailed = false
            magnifier.needsDisplay = true
        }
        magnifier.frame = Self.cardFrame(at: point, within: safeArea)
        magnifier.bounds.size = ViewfinderMagnifier.size
        magnifier.isHidden = false
    }

    func hideSample() { magnifier.isHidden = true }

    func showCopyFailure() {
        magnifier.copyFailed = true
        magnifier.needsDisplay = true
    }

    static func cardFrame(at point: CGPoint, within safeArea: CGRect) -> CGRect {
        let size = ViewfinderMagnifier.size
        let margin: CGFloat = 8
        let gap: CGFloat = 16
        let available = safeArea.insetBy(dx: margin, dy: margin)
        // On small displays leave enough space on at least one axis to expose the pixel.
        let scale = min(1, available.width / size.width, available.height / size.height,
                        max((available.width / 2 - gap) / size.width, (available.height / 2 - gap) / size.height))
        let width = floor(size.width * scale)
        let height = floor(size.height * scale)
        func origin(_ value: CGFloat, length: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
            let after = value + gap
            let preferred = after + length <= upper ? after : value - gap - length
            return min(max(preferred.rounded(), lower), upper - length)
        }
        return CGRect(
            x: origin(point.x, length: width, lower: available.minX, upper: available.maxX),
            y: origin(point.y, length: height, lower: available.minY, upper: available.maxY),
            width: width, height: height
        )
    }
}

@MainActor
private final class ViewfinderMagnifier: NSView {
    static let size = CGSize(width: 150, height: 228)
    private let image: CGImage
    var sample: ViewfinderSample?
    var copyFailed = false
    var selecting = false

    init(image: CGImage) {
        self.image = image
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.shadowOpacity = 0.32
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: -2)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let sample else { return }
        let card = NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10)
        card.addClip()
        NSColor.white.setFill()
        card.fill()
        let lens = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.width)
        context.setFillColor(NSColor(white: 0.88, alpha: 1).cgColor)
        context.fill(lens)
        let step = lens.width / CGFloat(ViewfinderSample.diameter)
        let source = sample.region.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        if let patch = image.cropping(to: source) {
            let destination = CGRect(
                x: (source.minX - sample.region.minX) * step, y: (source.minY - sample.region.minY) * step,
                width: source.width * step, height: source.height * step
            )
            context.drawTopDown(patch, in: destination)
        }
        drawCrosshair(in: lens, pixelSize: step)
        drawDetails(sample, below: lens.maxY)
        NSColor.black.withAlphaComponent(0.18).setStroke()
        card.stroke()
    }

    private func drawCrosshair(in lens: CGRect, pixelSize: CGFloat) {
        let center = lens.insetBy(dx: (lens.width - pixelSize) / 2, dy: (lens.height - pixelSize) / 2)
        let lines = NSBezierPath(rect: center)
        lines.move(to: CGPoint(x: 0, y: lens.midY))
        lines.line(to: CGPoint(x: center.minX, y: lens.midY))
        lines.move(to: CGPoint(x: center.maxX, y: lens.midY))
        lines.line(to: CGPoint(x: lens.maxX, y: lens.midY))
        lines.move(to: CGPoint(x: lens.midX, y: 0))
        lines.line(to: CGPoint(x: lens.midX, y: center.minY))
        lines.move(to: CGPoint(x: lens.midX, y: center.maxY))
        lines.line(to: CGPoint(x: lens.midX, y: lens.maxY))
        NSColor.black.withAlphaComponent(0.45).setStroke()
        lines.lineWidth = 2.5
        lines.stroke()
        NSColor(srgbRed: 0.17, green: 0.93, blue: 0.57, alpha: 1).setStroke()
        lines.lineWidth = 1.25
        lines.stroke()
    }

    private func drawDetails(_ sample: ViewfinderSample, below top: CGFloat) {
        let ink = NSColor(white: 0.1, alpha: 1)
        let muted = NSColor(white: 0.36, alpha: 1)
        let label = NSFont.systemFont(ofSize: 12)
        let value = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        let hint = NSFont.systemFont(ofSize: 11)
        func text(_ title: String, _ y: CGFloat, _ font: NSFont, _ color: NSColor, right: Bool = false) {
            let style: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let x = right ? bounds.width - 10 - title.size(withAttributes: style).width : 10
            title.draw(at: CGPoint(x: x, y: top + y), withAttributes: style)
        }
        NSColor.black.withAlphaComponent(0.14).setFill()
        NSRect(x: 0, y: top, width: bounds.width, height: 1).fill()
        text("坐标", 8, label, ink)
        text("\(sample.x), \(sample.y)", 8, value, ink, right: true)
        text("色值", 29, label, ink)
        text(sample.hex, 29, value, ink, right: true)
        if !selecting { text(copyFailed ? "复制失败，请重试" : "⌘C 复制色值", 54, hint, copyFailed ? .systemRed : muted) }
        text(selecting ? "Esc 取消框选" : "Esc 退出", 54, hint, muted, right: true)
    }
}
