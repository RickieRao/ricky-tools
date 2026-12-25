import AppKit

@MainActor
final class DraftTextView: NSTextView {
    private let draftUndo = UndoManager()
    override var undoManager: UndoManager? { draftUndo }
    var onMarkedTextChange: (() -> Void)?

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        // Composition can change the visible text before textDidChange is sent.
        onMarkedTextChange?()
    }
}

@MainActor
final class TextDraftViewport: NSScrollView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard bounds.width > 2, bounds.height > 2 else { return }
        let outline = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        outline.lineWidth = 1
        NSColor.black.withAlphaComponent(0.5).setStroke()
        outline.stroke()
        outline.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.white.setStroke()
        outline.stroke()
    }
}

@MainActor
final class TextDraft: NSObject, NSTextViewDelegate {
    enum Problem: Error { case overflow }
    let view = DraftTextView(usingTextLayoutManager: false)
    let viewport = TextDraftViewport()
    private let mapping: PixelMapping
    private let selection: CGRect
    private let anchor: CGPoint
    private var overflow = false
    private var style: ToolStyle
    var onChange: (() -> Void)?

    init(at point: CGPoint, selection: CGRect, mapping: PixelMapping, style: ToolStyle) {
        self.mapping = mapping
        self.selection = selection
        self.anchor = point
        self.style = style
        super.init()
        view.isRichText = false
        view.importsGraphics = false
        view.allowsImageEditing = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.minSize = .zero
        view.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.delegate = self
        view.onMarkedTextChange = { [weak self] in self?.layout() }
        viewport.drawsBackground = false
        viewport.borderType = .noBorder
        viewport.documentView = view
        viewport.hasVerticalScroller = false
        viewport.hasHorizontalScroller = false
        viewport.wantsLayer = true
        apply(style)
    }

    func apply(_ next: ToolStyle) {
        style = next
        let font = NSFont.systemFont(ofSize: style.fontSize)
        let ink = NSColor(cgColor: style.ink.color) ?? .systemRed
        view.font = font
        view.textColor = ink
        view.insertionPointColor = ink
        view.typingAttributes = [.font: font, .foregroundColor: ink]
        layout()
    }

    var canUndo: Bool { view.undoManager?.canUndo == true }

    func undo() {
        guard !endComposition(), canUndo else { return }
        view.breakUndoCoalescing()
        view.undoManager?.undo()
        layout()
        onChange?()
    }

    /// A pointer action during composition consumes just the composition.
    func endComposition() -> Bool {
        guard view.hasMarkedText() else { return false }
        view.unmarkText()
        view.inputContext?.discardMarkedText()
        return true
    }

    func textDidChange(_ notification: Notification) {
        layout()
        onChange?()
    }

    private func layout() {
        guard let manager = view.layoutManager, let container = view.textContainer else { return }
        let box = mapping.canvas(selection)
        // Wrap against the selection, independently of the compact editing frame.
        let wrapWidth = min(box.width, max(box.maxX - anchor.x, 120, style.fontSize * 5))
        container.containerSize = CGSize(width: wrapWidth, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let lineHeight = manager.defaultLineHeight(for: .systemFont(ofSize: style.fontSize))
        let height = ceil(max(lineHeight, used.maxY, manager.extraLineFragmentRect.maxY))
        overflow = height > box.height || used.width > box.width || manager.firstUnlaidCharacterIndex() < view.string.utf16.count

        // A newline can extend usedRect to the right margin even on short lines.
        var widestLine: CGFloat = 0
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, line, _, _, _ in
            widestLine = max(widestLine, line.maxX)
        }
        let widthIncludingCaret = max(24, style.fontSize, ceil(widestLine) + 2)
        positionViewport(width: min(wrapWidth, widthIncludingCaret), height: height, in: box)
    }

    private func positionViewport(width: CGFloat, height: CGFloat, in box: CGRect) {
        let visibleHeight = min(height, box.height)
        // Shrink the padding before letting it displace text in a tight selection.
        let inset = CGSize(width: min(4, floor((box.width - width) / 2)),
                           height: min(3, floor((box.height - visibleHeight) / 2)))
        view.textContainerInset = inset
        let size = CGSize(width: width + 2 * inset.width, height: visibleHeight + 2 * inset.height)
        let origin = mapping.pixels(CGPoint(x: min(anchor.x - inset.width, box.maxX - size.width),
                                            y: min(anchor.y - inset.height, box.maxY - size.height)))
        viewport.frame = mapping.canvas(CGRect(x: max(selection.minX, floor(origin.x)),
                                               y: max(selection.minY, floor(origin.y)),
                                               width: size.width * mapping.scaleX, height: size.height * mapping.scaleY))
        view.frame = CGRect(x: 0, y: 0, width: size.width, height: height + 2 * inset.height)
        view.scrollRangeToVisible(view.selectedRange())
    }

    func annotation() throws -> Annotation? {
        guard !view.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        layout()
        guard !overflow else { throw Problem.overflow }
        guard let manager = view.layoutManager, let container = view.textContainer else { throw RenderFailure.allocation }
        let range = manager.glyphRange(for: container)
        let used = manager.usedRect(for: container)
        let ink = manager.boundingRect(forGlyphRange: range, in: container)
        let origin = view.textContainerOrigin
        let area = used.union(ink).insetBy(dx: -1, dy: -1)
            .offsetBy(dx: origin.x, dy: origin.y).intersection(view.bounds)
        let start = mapping.pixels(viewport.frame.origin)
        let rect = CGRect(x: start.x + area.minX * mapping.scaleX, y: start.y + area.minY * mapping.scaleY,
                          width: area.width * mapping.scaleX, height: area.height * mapping.scaleY)
            .integral.intersection(selection)
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard !rect.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(rect.width), height: Int(rect.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: format) else { throw RenderFailure.allocation }
        context.translateBy(x: start.x - rect.minX, y: rect.maxY - start.y)
        context.scaleBy(x: mapping.scaleX, y: -mapping.scaleY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let selected = view.selectedRange()
        view.setSelectedRange(NSRange(location: 0, length: 0))
        manager.drawGlyphs(forGlyphRange: range, at: origin)
        view.setSelectedRange(selected)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { throw RenderFailure.allocation }
        return Annotation(clip: selection, content: .text(image, rect))
    }

    func close() {
        onChange = nil
        view.onMarkedTextChange = nil
        view.delegate = nil
        view.inputContext?.discardMarkedText()
        view.undoManager?.removeAllActions()
        viewport.removeFromSuperview()
    }
}
