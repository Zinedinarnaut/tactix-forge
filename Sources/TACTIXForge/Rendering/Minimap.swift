import SwiftUI
import TACTIXForgeEngine

/// Logical source rows map onto a fixed-height strip. Short files use up
/// to three points per row. Dense files sample both ends of the document.
struct MinimapLayout: Sendable {
    let lines: Int
    let height: CGFloat
    let samples: Int

    init(lines: Int, height: CGFloat) {
        self.lines = max(1, lines)
        self.height = min(CGFloat(self.lines) * 3, max(0, height))
        samples = min(self.lines, Int(ceil(min(self.height, 2048))))
    }

    func sampleLine(_ slot: Int) -> Int {
        guard samples > 1 else { return 0 }
        return min(max(0, slot), samples - 1) * (lines - 1) / (samples - 1)
    }

    func y(_ line: Int) -> CGFloat {
        height * CGFloat(min(max(0, line), lines)) / CGFloat(lines)
    }

    func indicator(first: Int, visible: Int) -> Range<CGFloat> {
        let count = min(max(visible, 1), lines)
        let size = min(height, max(8, y(count)))
        let last = lines - count
        let fraction = CGFloat(min(max(first, 0), last)) / CGFloat(max(1, last))
        let top = (height - size) * fraction
        return top..<(top + size)
    }

    func scrollTarget(center: CGFloat, visible: Int) -> Int {
        let thumb = indicator(first: 0, visible: visible).upperBound
        guard height > thumb else { return 0 }
        let fraction = min(1, max(0, (center - thumb / 2) / (height - thumb)))
        return Int((fraction * CGFloat(lines - min(lines, max(1, visible)))).rounded())
    }
}

/// Each sample reads a short, scalar-safe prefix from the rope. No document
/// export or main-actor walk is needed. Drop incomplete frames on any edit.
struct MinimapDensity: Sendable {
    static let columns = 96
    let id: UUID
    let samples: Int
    let path: Path

    static func build(_ buffer: RustBuffer, id: UUID, revision: UInt64, layout: MinimapLayout,
                      indent: Int) throws -> Self {
        let ink = CGMutablePath()
        for slot in 0..<layout.samples {
            try Task.checkCancellation()
            guard buffer.revision == revision else { throw CancellationError() }
            let line = layout.sampleLine(slot)
            let start = buffer.start(line), end = buffer.offset(line: line, column: columns)
            guard end >= start, end - start <= columns else { throw CancellationError() }
            guard end > start else { continue }
            let text = try buffer.read(.init(location: start, length: end - start))
            let tabWidth = min(max(1, indent), 16)
            var column = 0, left = 0, right = 0, segments = 0
            func flush() {
                guard right > left else { return }
                ink.addRect(CGRect(x: CGFloat(left), y: CGFloat(slot), width: CGFloat(right - left), height: 0.72))
                segments += 1
                left = right
            }
            for unit in text.utf16 {
                if column >= columns { break }
                if unit == 9 || unit == 32 {
                    if segments < 11 { flush() }
                    column += unit == 9 ? tabWidth - column % tabWidth : 1
                } else {
                    if right == left { left = column }
                    column += 1
                    right = column
                }
            }
            flush()
        }
        try Task.checkCancellation()
        guard buffer.revision == revision else { throw CancellationError() }
        return Self(id: id, samples: layout.samples, path: Path(ink))
    }
}

struct EditorMinimap: View {
    private struct Request: Hashable {
        let id: UUID
        let revision: UInt64
        let samples, indent: Int
    }

    let tab: EditorTab
    @AppStorage("indent") private var indent = 4
    @State private var density: MinimapDensity?
    @State private var grab: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let map = MinimapLayout(lines: tab.doc.buffer.count, height: proxy.size.height)
            let request = Request(id: tab.id, revision: tab.doc.revision, samples: map.samples, indent: indent)
            let first = tab.firstVisibleLine
            let end = tab.folds.logical(tab.folds.visual(first) + tab.visibleLineCount)
            let visible = max(1, end - first)
            let thumb = map.indicator(first: first, visible: visible)
            let center = (thumb.lowerBound + thumb.upperBound) / 2
            let diagnostics = tab.doc.diagnostics
            let current = density
            ZStack(alignment: .topLeading) {
                Canvas(rendersAsynchronously: true) { context, size in
                    if let current, current.id == request.id, current.samples > 0 {
                        var ink = context
                        ink.translateBy(x: 5, y: 0)
                        ink.scaleBy(x: max(0, size.width - 11) / CGFloat(MinimapDensity.columns),
                                    y: map.height / CGFloat(current.samples))
                        ink.fill(current.path, with: .color(.primary.opacity(0.45)))
                    }
                    for diagnostic in diagnostics.prefix(1024) {
                        let mark = CGRect(x: size.width - 4, y: map.y(diagnostic.line), width: 4, height: 2)
                        context.fill(Path(mark), with: .color(diagnostic.severity == 1 ? .red : .orange))
                    }
                }
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.accentColor.opacity(grab == nil ? 0.15 : 0.25))
                    .frame(height: thumb.upperBound - thumb.lowerBound)
                    .offset(y: thumb.lowerBound)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                let start = event.startLocation.y
                if grab == nil { grab = thumb.contains(start) ? start - center : 0 }
                let target = map.scrollTarget(center: event.location.y - (grab ?? 0), visible: visible)
                tab.view?.scrollToLine(target)
            }.onEnded { _ in grab = nil })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Document minimap")
            .accessibilityValue("Line \(first + 1) of \(map.lines)")
            .accessibilityAdjustableAction { direction in
                let delta = direction == .increment ? visible : -visible
                tab.view?.scrollToLine(first + delta)
            }
            .task(id: request) {
                let buffer = tab.doc.buffer
                do {
                    try await Task.sleep(for: .milliseconds(130))
                    let worker = Task.detached(priority: .utility) {
                        try MinimapDensity.build(buffer, id: request.id, revision: request.revision,
                                                 layout: map, indent: request.indent)
                    }
                    let frame = try await withTaskCancellationHandler { try await worker.value }
                        onCancel: { worker.cancel() }
                    guard !Task.isCancelled, request.revision == tab.doc.revision else { return }
                    density = frame
                } catch { return }
            }
        }
        .padding(.vertical, 8)
        .background(.primary.opacity(0.025))
        .overlay(alignment: .leading) { Divider() }
    }
}
