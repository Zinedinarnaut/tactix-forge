import SwiftUI
import QuartzCore
import TACTIXForgeEngine

struct EditorSurface: NSViewRepresentable {
    let tab: EditorTab
    let active: Bool
    let onActivate: () -> Void
    @Environment(\.colorScheme) private var appearance
    @AppStorage("fontSize") private var fontSize = 14
    @AppStorage("indent") private var indent = 4
    @Environment(\.projectIndent) private var projectIndent

    @AppStorage("showWhitespace") private var whitespace = false
    @AppStorage("caretStyle") private var caretStyle = "bar"
    @AppStorage("fontName") private var fontName = ""
    @AppStorage("ligatures") private var ligatures = false
    @AppStorage("vim") private var vim = false

    func makeNSView(context: Context) -> NSView {
        if let view = CodeView(tab: tab, activate: onActivate) { return view }
        let error = NSTextField(wrappingLabelWithString:
            "The editor could not initialize Metal. Check GPU availability and reopen the tab.")
        error.alignment = .center
        return error
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? CodeView else { return }
        let width = projectIndent.wrappedValue
        view.configure(size: fontSize, indent: (1...8).contains(width) ? width : min(8, max(1, indent)), dark: appearance == .dark, whitespace: whitespace,
                       caretStyle: caretStyle, ligatures: ligatures, fontName: fontName, vim: vim)
        view.applyStructure(tab.doc.outline.revision, folds: tab.folds)
        view.update(revision: tab.doc.revision, selection: tab.selection,
                    focus: active ? tab.focusRequest : nil, reveal: tab.revealRequest,
                    diagnostics: tab.doc.diagnostics, popup: !tab.suggestions.isEmpty)
    }
}

@MainActor final class CodeView: NSView {
    let tab: EditorTab
    let activate: () -> Void
    var buffer: RustBuffer { tab.doc.buffer }
    let renderer: MetalRenderer
    var indent = 4
    var marked: NSRange?
    var preferredX: CGFloat?
    var vimEnabled = false
    var motionPrefix: String?
    var columnOrigin: CGPoint?
    var draggingBase: [TextSelection] = []
    var rowCache = ViewportCache()
    var lineHeight: CGFloat { renderer.lineHeight }
    var origin: CGPoint { tab.scroll }
    let inset: CGFloat = 9
    private let vertical = NSScroller(frame: NSRect(x: 0, y: 0, width: 12, height: 100))
    private let horizontal = NSScroller(frame: NSRect(x: 0, y: 0, width: 100, height: 12))
    private var maxWidth: CGFloat = 0
    private var focusID = 0, revealID = 0
    private var needsFocus = false, needsReveal = false
    private var lastSelections = [TextSelection()]
    private var blink: Task<Void, Never>?
    private var parseCheck: Task<Void, Never>?
    private var caretVisible = true
    private var announcedRevision: UInt64 = 0
    private var lastSize = 0
    private var lastDark = false
    var draggingAnchor = 0
    private var lastStyle = "", lastFont = ""
    private var lastWhitespace = false, lastLigatures = false
    private var structureRevision: UInt64 = 0
    private var visibleFolds = FoldMap()

    init?(tab: EditorTab, activate: @escaping () -> Void) {
        self.tab = tab
        self.activate = activate
        guard let renderer = MetalRenderer() else { return nil }
        self.renderer = renderer
        super.init(frame: .zero)
        tab.view = self
        wantsLayer = true
        layer?.addSublayer(renderer.layer)
        for bar in [vertical, horizontal] {
            bar.scrollerStyle = .overlay
            bar.controlSize = .small
            bar.target = self
            bar.action = #selector(scrollBar(_:))
            addSubview(bar)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel(tab.doc.url.lastPathComponent)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var undoManager: UndoManager? { tab.doc.undo }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

    func applyStructure(_ revision: UInt64, folds: FoldMap) {
        if revision != structureRevision || visibleFolds != folds {
            structureRevision = revision
            visibleFolds = folds
            needsDisplay = true
        }
    }

    func configure(size: Int, indent: Int, dark: Bool, whitespace: Bool = false,
                   caretStyle: String = "bar", ligatures: Bool = false, fontName: String = "", vim: Bool = false) {
        if vimEnabled != vim {
            vimEnabled = vim
            tab.mode = vim ? .normal : .insert
            motionPrefix = nil
        }
        let style = vim && tab.mode != .insert ? "block" : caretStyle
        guard size != lastSize || dark != lastDark || indent != self.indent || lastStyle != style
                || fontName != lastFont || whitespace != lastWhitespace || ligatures != lastLigatures else { return }
        lastStyle = style
        lastFont = fontName
        lastWhitespace = whitespace
        lastLigatures = ligatures
        lastSize = size
        lastDark = dark
        self.indent = indent
        renderer.configure(fontSize: CGFloat(size), dark: dark, tabWidth: indent, whitespace: whitespace,
                           caretStyle: style, ligatures: ligatures, fontName: fontName)
        maxWidth = 0
        needsDisplay = true
    }

    func update(revision: UInt64, selection: TextSelection, focus: Int?, reveal: Int,
                diagnostics: [LSPDiagnostic], popup: Bool) {
        if focus == nil { needsFocus = false }
        if let focus, focusID != focus {
            focusID = focus
            needsFocus = true
        }
        if revealID != reveal { revealID = reveal; needsReveal = true }
        if announcedRevision != revision {
            if announcedRevision != 0 { NSAccessibility.post(element: self, notification: .valueChanged) }
            announcedRevision = revision
        }
        if lastSelections != tab.selections {
            lastSelections = tab.selections
            resetBlink()
            NSAccessibility.post(element: self, notification: .selectedTextChanged)
        }
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            blink?.cancel()
            parseCheck?.cancel()
            parseCheck = nil
        }
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() { needsDisplay = true }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderer.layer.frame = bounds
        CATransaction.commit()
        vertical.frame = NSRect(x: bounds.width - 12, y: 0, width: 12, height: max(0, bounds.height - 12))
        horizontal.frame = NSRect(x: 0, y: bounds.height - 12, width: max(0, bounds.width - 12), height: 12)
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        activate()
        resetBlink()
        needsDisplay = true
        return true
    }
    override func resignFirstResponder() -> Bool {
        unmarkText()
        blink?.cancel()
        tab.dismissSuggestions()
        needsDisplay = true
        return true
    }

    private func resetBlink() {
        caretVisible = true
        blink?.cancel()
        guard window?.firstResponder === self else { return }
        blink = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
                guard let self, self.window?.firstResponder === self else { return }
                if self.window?.isKeyWindow == true && self.window?.occlusionState.contains(.visible) == true {
                    self.caretVisible.toggle()
                    self.needsDisplay = true
                }
            }
        }
    }

    private var maxY: CGFloat { max(0, lineHeight * CGFloat(visibleLineCount) + 2 * inset - bounds.height + 18) }
    private var maxX: CGFloat { max(0, maxWidth + renderer.textOriginX + 36 - bounds.width) }
    func scroll(x: CGFloat, y: CGFloat) {
        let p = CGPoint(x: min(maxX, max(0, x)), y: min(maxY, max(0, y)))
        if p != origin { tab.scroll = p; needsDisplay = true }
    }

    @objc private func scrollBar(_ sender: NSScroller) {
        let v = sender === vertical
        var value = v ? origin.y : origin.x
        let page = v ? bounds.height : bounds.width
        switch sender.hitPart {
        case .decrementPage: value -= page
        case .incrementPage: value += page
        default: value = sender.doubleValue * (v ? maxY : maxX)
        }
        scroll(x: v ? origin.x : value, y: v ? value : origin.y)
    }

    override func scrollWheel(with event: NSEvent) {
        let scale = event.hasPreciseScrollingDeltas ? 1 : lineHeight * 2
        scroll(x: origin.x - scale * event.scrollingDeltaX, y: origin.y - scale * event.scrollingDeltaY)
        tab.dismissSuggestions()
    }

    func point(at position: Int) -> CGPoint {
        let line = buffer.line(position)
        let x = horizontalPosition(line, position - buffer.start(line))
        return CGPoint(x: renderer.textOriginX + x - origin.x, y: inset + CGFloat(tab.folds.visual(line)) * lineHeight - origin.y)
    }

    func position(at point: CGPoint) -> Int {
        let line = lineAt(y: point.y)
        let column = columnAt(line: line, x: point.x + origin.x - renderer.textOriginX)
        return buffer.start(line) + column
    }

    private func ensureVisible() {
        tab.folds.reveal(tab.line)
        let p = point(at: tab.selection.head)
        maxWidth = max(maxWidth, p.x + origin.x - renderer.textOriginX)
        var x = origin.x, y = origin.y
        if p.x < renderer.textOriginX { x -= renderer.textOriginX - p.x + 10 }
        if p.x > bounds.width - 22 { x += p.x - bounds.width + 30 }
        if p.y < 0 { y += p.y - inset }
        if p.y + lineHeight > bounds.height - 12 { y += p.y + lineHeight - bounds.height + 18 }
        scroll(x: x, y: y)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let window, bounds.width > 1, bounds.height > 1 else { return }
        if needsFocus {
            needsFocus = false
            if window.firstResponder !== self { window.makeFirstResponder(self) }
        }
        let frame = viewport()
        let y = min(maxY, origin.y)
        scroll(x: origin.x, y: y)
        if !tab.suggestions.isEmpty {
            var p = point(at: tab.selection.head)
            p.y += lineHeight + 3
            if p != tab.popupPoint { tab.popupPoint = p }
        }
        for (bar, pos, limit, size) in [(vertical, y, maxY, bounds.height), (horizontal, origin.x, maxX, bounds.width)] {
            bar.isHidden = limit <= 0
            bar.doubleValue = pos / max(1, limit)
            bar.knobProportion = size / (size + limit)
        }
        renderer.draw(rows: frame.rows, top: frame.top, scrollX: origin.x,
                      size: bounds.size, scale: window.backingScaleFactor)
    }

    /// Build only the visible rows. Offscreen tests consume the very same
    /// input as the drawable path, including syntax, selection and carets.
    func viewport() -> (rows: [RenderRow], top: CGFloat) {
        renderer.setLineCount(buffer.count)
        if needsReveal { needsReveal = false; ensureVisible() }
        let y = min(maxY, origin.y)
        return renderRows(y: y, focused: window?.firstResponder === self, blink: caretVisible)
    }

    func includeWidth(_ width: CGFloat) { maxWidth = max(maxWidth, width) }

    func waitForParse() {
        guard parseCheck == nil else { return }
        parseCheck = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
                guard let self else { return }
                if self.buffer.parsed == self.buffer.revision {
                    self.parseCheck = nil
                    self.needsDisplay = true
                    return
                }
            }
        }
    }

    override func keyDown(with event: NSEvent) { handleKey(event) }
    override func selectAll(_ sender: Any?) {
        tab.dismissSuggestions()
        tab.selection = TextSelection(anchor: 0, head: buffer.length)
        needsDisplay = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        let menu = NSMenu()
        for (title, action) in [("Cut", #selector(cut(_:))), ("Copy", #selector(copy(_:))),
                                ("Paste", #selector(paste(_:))), ("Select All", #selector(selectAll(_:)))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }
}
