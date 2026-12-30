import Cocoa
import PDFKit
@preconcurrency import WebKit

// Native document surface sits between the toolbar and the status bar.
// Only positions and the user's own annotations cross the WebKit boundary.
private func droppedFileURLs(from sender: NSDraggingInfo) -> [URL] {
    (sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]
    ) as? [URL]) ?? []
}

final class StudyWebView: WKWebView {
    var dropHandler: (([URL]) -> Void)?
    var dragStateHandler: ((Bool) -> Void)?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !droppedFileURLs(from: sender).isEmpty {
            dragStateHandler?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !droppedFileURLs(from: sender).isEmpty { return .copy }
        return super.draggingUpdated(sender)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        dragStateHandler?(false)
        super.draggingExited(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedFileURLs(from: sender)
        if !urls.isEmpty {
            dragStateHandler?(false)
            dropHandler?(urls)
            return true
        }
        return super.performDragOperation(sender)
    }
}

final class StudyWindow: NSWindow, NSDraggingDestination {
    var route: ((NSEvent) -> Bool)?
    var dropHandler: (([URL]) -> Void)?
    var dragStateHandler: ((Bool) -> Void)?
    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !droppedFileURLs(from: sender).isEmpty else { return [] }
        dragStateHandler?(true)
        return .copy
    }
    func draggingExited(_ sender: NSDraggingInfo?) {
        dragStateHandler?(false)
    }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dragStateHandler?(false)
        let urls = droppedFileURLs(from: sender)
        dropHandler?(urls)
        return !urls.isEmpty
    }
    override func sendEvent(_ event:NSEvent) {
        if route?(event) == true { return }
        super.sendEvent(event)
        if let pdf = contentView?.subviews.first(where: { $0 is StudyPDF }) as? StudyPDF {
            if (event.type == .leftMouseDown || event.type == .leftMouseUp),
               !pdf.isHidden,
               pdf.styleMode == "select",
               !pdf.selectingMark,
               !pdf.draggingText,
               !pdf.erasing,
               !pdf.drawingInk,
               pdf.startBox == nil,
               pdf.bounds.contains(pdf.convert(event.locationInWindow, from: nil)) {
                pdf.finishNativeSelectionIfReady()
            }
            if [.mouseMoved,.cursorUpdate,.leftMouseDragged,.leftMouseUp,.mouseEntered,.scrollWheel].contains(event.type) {
                pdf.refreshCursor(event.locationInWindow)
            }
        }
    }
}

private func scalar(_ value:Any?)->CGFloat?{
    if let n=value as? NSNumber {return CGFloat(n.doubleValue)}
    return value as? CGFloat
}

// The stored box uses fractions of the rotated, visible page, starting at
// its top left. Rasterize in display space. Only text selection needs the
// inverse transform back to unrotated PDF coordinates.
func renderPDFBox(_ box: Dict, on page: PDFPage, displayBox: PDFDisplayBox) throws -> (png: Data, pageCrop: CGRect) {
    guard let x = scalar(box["x"]), let y = scalar(box["y"]),
          let w = scalar(box["w"]), let h = scalar(box["h"]),
          x.isFinite, y.isFinite, w.isFinite, h.isFinite, w > 0, h > 0 else {
        throw fail("PDF 框选矩形无效")
    }
    let transform = page.transform(for: displayBox)
    let bounds = page.bounds(for: displayBox).applying(transform)
    let crop = CGRect(x: bounds.minX + x * bounds.width, y: bounds.maxY - (y + h) * bounds.height,
                      width: w * bounds.width, height: h * bounds.height).intersection(bounds)
    guard crop.width >= 2, crop.height >= 2, crop.width.isFinite, crop.height.isFinite else {
        throw fail("框选区域过小")
    }
    let scale = min(3.0, 1400.0 / max(crop.width, crop.height))
    let pxW = min(1400, max(1, Int(ceil(crop.width * scale))))
    let pxH = min(1400, max(1, Int(ceil(crop.height * scale))))
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes:nil, pixelsWide:pxW, pixelsHigh:pxH,
        bitsPerSample:8, samplesPerPixel:4, hasAlpha:true, isPlanar:false,
        colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0
    ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else { throw fail("无法创建截图画布") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.setFillColor(NSColor.white.cgColor)
    cg.fill(CGRect(x:0, y:0, width:CGFloat(pxW), height:CGFloat(pxH)))
    cg.scaleBy(x: scale, y: scale)
    cg.translateBy(x: bounds.minX - crop.minX, y: bounds.minY - crop.minY)
    page.draw(with: displayBox, to: cg)
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using:.png, properties:[:]) else { throw fail("无法编码截图") }
    return (png, crop.applying(transform.inverted()))
}

private final class InkPreview: NSView {
    let stroke = NSBezierPath()
    var color = NSColor.systemRed
    override func hitTest(_ point:NSPoint) -> NSView? {nil}
    override func draw(_ dirtyRect:NSRect){
        color.setStroke();stroke.lineCapStyle = .round;stroke.lineJoinStyle = .round;stroke.stroke()
    }
    func reset(){stroke.removeAllPoints();needsDisplay=true}
}
private enum ResizeAxis { case right, bottom, corner }
private final class HiddenScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat { 0 }
    override func draw(_ dirtyRect: NSRect) {}
    override func drawKnob() {}
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class MoveBarView: NSView {
    var onDrag: ((NSEvent, Bool) -> Void)?
    private var dragging = false
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
    override func draw(_ dirtyRect: NSRect) {
        let pill = CGRect(x: (bounds.width - 22) / 2, y: (bounds.height - 3) / 2, width: 22, height: 3)
        NSColor(calibratedRed: 0.0, green: 0.44, blue: 0.89, alpha: 0.65).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 1.5, yRadius: 1.5).fill()
    }
    override func mouseDown(with event: NSEvent) { dragging = true; onDrag?(event, false) }
    override func mouseDragged(with event: NSEvent) { if dragging { onDrag?(event, false) } }
    override func mouseUp(with event: NSEvent) { if dragging { dragging = false; onDrag?(event, true) } }
}
private final class ResizeHandleView: NSView {
    let axis: ResizeAxis
    var onDrag: ((ResizeAxis, NSEvent, Bool) -> Void)?
    private var dragging = false
    init(axis: ResizeAxis) {
        self.axis = axis
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: axis == .right ? .resizeLeftRight : axis == .bottom ? .resizeUpDown : .crosshair)
    }
    override func draw(_ dirtyRect: NSRect) {
        let dot: NSRect
        switch axis {
        case .right: dot = NSRect(x: (bounds.width - 7) / 2, y: (bounds.height - 13) / 2, width: 7, height: 13)
        case .bottom: dot = NSRect(x: (bounds.width - 13) / 2, y: (bounds.height - 7) / 2, width: 13, height: 7)
        case .corner: dot = NSRect(x: (bounds.width - 9) / 2, y: (bounds.height - 9) / 2, width: 9, height: 9)
        }
        let path = axis == .corner ? NSBezierPath(ovalIn: dot) : NSBezierPath(roundedRect: dot, xRadius: 2, yRadius: 2)
        NSColor.white.setFill(); path.fill()
        NSColor(calibratedRed: 0.0, green: 0.44, blue: 0.89, alpha: 0.95).setStroke()
        path.lineWidth = 1.4; path.stroke()
    }
    override func mouseDown(with event: NSEvent) { dragging = true; onDrag?(axis, event, false) }
    override func mouseDragged(with event: NSEvent) { if dragging { onDrag?(axis, event, false) } }
    override func mouseUp(with event: NSEvent) { if dragging { dragging = false; onDrag?(axis, event, true) } }
}
private final class InlineTextBox: NSView, NSTextViewDelegate {
    let moveBar = MoveBarView()
    let scroll = NSScrollView()
    let textView = NSTextView()
    let handleRight = ResizeHandleView(axis: .right)
    let handleBottom = ResizeHandleView(axis: .bottom)
    let handleCorner = ResizeHandleView(axis: .corner)
    var onMove: ((NSEvent, Bool) -> Void)?
    var onResize: ((ResizeAxis, NSEvent, Bool) -> Void)?
    var onTextChange: (() -> Void)?
    var onCommit: (() -> Void)?
    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor(calibratedRed: 1, green: 0.988, blue: 0.925, alpha: 0.84).cgColor
        layer?.borderColor = NSColor(calibratedRed: 0.0, green: 0.44, blue: 0.89, alpha: 0.92).cgColor
        layer?.borderWidth = 1.3
        layer?.cornerRadius = 4
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.textColor = .black
        textView.insertionPointColor = .black
        textView.textContainerInset = NSSize(width: 4, height: 3)
        textView.textContainer?.lineFragmentPadding = 1
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        scroll.documentView = textView
        addSubview(scroll)
        moveBar.onDrag = { [weak self] ev, done in self?.onMove?(ev, done) }
        addSubview(moveBar)
        for h in [handleRight, handleBottom, handleCorner] {
            h.onDrag = { [weak self] axis, ev, done in self?.onResize?(axis, ev, done) }
            addSubview(h)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    func textDidChange(_ notification: Notification) { onTextChange?() }
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onCommit?()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)),
           let flags = NSApp.currentEvent?.modifierFlags,
           !flags.intersection([.command, .control]).isEmpty {
            onCommit?()
            return true
        }
        return false
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        for h in [handleCorner, handleRight, handleBottom, moveBar] {
            if h.frame.contains(local) { return h }
        }
        return super.hitTest(point)
    }
    override func layout() {
        super.layout()
        moveBar.frame = NSRect(x: 8, y: -4, width: max(20, bounds.width - 16), height: 12)
        scroll.frame = NSRect(x: 1, y: 9, width: max(16, bounds.width - 2), height: max(16, bounds.height - 10))
        textView.minSize = NSSize(width: 0, height: max(16, scroll.bounds.height))
        textView.frame = NSRect(x: 0, y: 0, width: max(16, scroll.bounds.width), height: max(textView.frame.height, scroll.bounds.height))
        handleRight.frame = NSRect(x: bounds.width - 7, y: (bounds.height - 16) / 2, width: 14, height: 16)
        handleBottom.frame = NSRect(x: (bounds.width - 16) / 2, y: bounds.height - 7, width: 16, height: 14)
        handleCorner.frame = NSRect(x: bounds.width - 7, y: bounds.height - 7, width: 14, height: 14)
    }
}
// A row-based text selection with the final, non-overlapping display geometry
// (one band per selected line, in PDF page coordinates) computed once here and
// reused by the live overlay, the commit payload and the bubble.
private struct VisualPick {
    let selection: PDFSelection
    let text: String
    let parts: [CGRect]
}
// PDFKit reports a line box taller than the line pitch on tightly-spaced slides
// (e.g. 40pt boxes on mixed Latin/CJK lines next to 27.9pt CJK lines every 33.6pt),
// so adjacent boxes overlap or vary wildly in height. First normalise inflated mixed
// line boxes toward compact same-paragraph neighbours, then separate remaining tight
// neighbours at their midline with a consistent small breathing gap (keeping first/last
// rows balanced), and apply only a gentle inset on free edges.
private func bandRects(_ rects: [CGRect], centers: [CGFloat]? = nil, requireHorizontalOverlap: Bool = false) -> [CGRect] {
    let n = rects.count
    guard n > 0 else { return [] }
    let cs = centers ?? rects.map { $0.midY }
    precondition(cs.count == n, "bandRects centers count mismatch")
    var lo = rects.map { $0.minY }
    var hi = rects.map { $0.maxY }
    var normalized = [Bool](repeating: false, count: n)
    var cutLo = [Bool](repeating: false, count: n)
    var cutHi = [Bool](repeating: false, count: n)
    if n > 1 {
        // Pass 1: find nearest vertical neighbour above/below each row and
        // iteratively pull down Latin-inflated boxes that fill >=90% of pitch
        // toward adjacent tighter same-paragraph rows.
        var above = [(idx: Int, dy: CGFloat)?](repeating: nil, count: n)
        var below = [(idx: Int, dy: CGFloat)?](repeating: nil, count: n)
        for i in 0..<n {
            let a = rects[i]
            guard !a.isEmpty else { continue }
            for j in 0..<n where j != i {
                let b = rects[j]
                guard !b.isEmpty else { continue }
                if requireHorizontalOverlap {
                    guard min(a.maxX, b.maxX) - max(a.minX, b.minX) > 0.01 else { continue }
                }
                let dy = cs[j] - cs[i]
                let ady = abs(dy)
                guard ady > min(a.height, b.height) * 0.45, ady <= max(a.height, b.height) * 2.1 else { continue }
                if dy > 0 {
                    if above[i] == nil || ady < above[i]!.dy { above[i] = (j, ady) }
                } else {
                    if below[i] == nil || ady < below[i]!.dy { below[i] = (j, ady) }
                }
            }
        }
        for _ in 0..<3 {
            var changed = false
            for i in 0..<n {
                let a = rects[i]
                let curH = hi[i] - lo[i]
                guard !a.isEmpty, curH > 1 else { continue }
                let nbrs = [above[i], below[i]].compactMap { $0 }
                var refH: CGFloat = 0
                var minPitch = CGFloat.infinity
                for (j, dy) in nbrs {
                    let bh = hi[j] - lo[j]
                    if bh < curH * 0.86, bh >= curH * 0.55, curH >= dy * 0.90 {
                        refH = max(refH, bh)
                        minPitch = min(minPitch, dy)
                    }
                }
                if refH > 0, minPitch.isFinite {
                    let targetH = min(curH, max(refH * 1.02, minPitch * 0.82))
                    if targetH < curH - 0.2 {
                        let half = targetH * 0.5
                        lo[i] = max(a.minY, cs[i] - half)
                        hi[i] = min(a.maxY, cs[i] + half)
                        normalized[i] = true
                        changed = true
                    }
                }
            }
            if !changed { break }
        }
        // Pass 2: separate overlapping or overly tight neighbours around their midline
        // with a consistent breathing gap so bands never weld together with 0pt seam.
        for i in 0..<n {
            let a = rects[i]
            guard !a.isEmpty else { continue }
            for j in 0..<n where j != i {
                let b = rects[j]
                guard !b.isEmpty else { continue }
                if requireHorizontalOverlap {
                    guard min(a.maxX, b.maxX) - max(a.minX, b.minX) > 0.01 else { continue }
                }
                let dy = abs(cs[i] - cs[j])
                guard dy > min(a.height, b.height) * 0.45 else { continue }
                let gap = min(dy * 0.10, 2.6)
                let mid = (cs[i] + cs[j]) * 0.5
                // Require the midline to sit inside both current boxes (or with tight proximity).
                guard mid > lo[i] - gap, mid < hi[i] + gap,
                      mid > lo[j] - gap, mid < hi[j] + gap else { continue }
                if cs[j] < cs[i] {
                    let sep = mid + gap * 0.5
                    if lo[i] < sep && sep < hi[i] - 1.0 { lo[i] = sep; cutLo[i] = true }
                } else {
                    let sep = mid - gap * 0.5
                    if hi[i] > sep && sep > lo[i] + 1.0 { hi[i] = sep; cutHi[i] = true }
                }
            }
        }
        // Balance first/last rows of a tight-leading paragraph when only one edge was clipped.
        for i in 0..<n where !normalized[i] && cutLo[i] != cutHi[i] {
            let half = cutLo[i] ? (cs[i] - lo[i]) : (hi[i] - cs[i])
            if half > 1.0 {
                if !cutHi[i] { hi[i] = min(hi[i], cs[i] + half); cutHi[i] = true }
                if !cutLo[i] { lo[i] = max(lo[i], cs[i] - half); cutLo[i] = true }
            }
        }
    }
    var out = [CGRect](repeating: .zero, count: n)
    for i in 0..<n {
        let r = rects[i]
        if r.isEmpty { out[i] = r; continue }
        let curH = max(1, hi[i] - lo[i])
        let inset = min(curH * 0.055, 1.3)
        var a = lo[i], b = hi[i]
        if !cutLo[i] { a += inset }
        if !cutHi[i] { b -= inset }
        out[i] = b - a > 0.5 ? CGRect(x: r.minX, y: a, width: r.width, height: b - a) : r
    }
    return out
}
// PDFKit follows content-stream order, which can put the right side of an
// equation several paragraphs before its left side. Index in PDF coordinates
// so zoom and scrolling never invalidate the rows.
private struct VisualRows {
    struct Run {
        let bounds: CGRect
        let range: NSRange
    }
    struct Row {
        let baseline: CGRect
        var bounds: CGRect
        var runs: [Run]
        // Final display geometry for this visual line: same horizontal extent as
        // `bounds`, vertically clipped against overlapping neighbours and inset
        // on free sides. Adjacent bands never overlap.
        var band: CGRect
        init(baseline: CGRect, bounds: CGRect, runs: [Run]) {
            self.baseline = baseline
            self.bounds = bounds
            self.runs = runs
            self.band = bounds
        }
    }
    let page: PDFPage
    private var rows = [Row]()
    private var vertical = [Run]()
    private var divider: CGFloat?
    var columnDivider: CGFloat? { divider }
    var columnTopY: CGFloat? {
        guard let mid = divider else { return nil }
        return rows.filter { $0.bounds.maxX <= mid + 2 || $0.bounds.minX >= mid - 2 }.map(\.bounds.maxY).max()
    }

    init(_ page: PDFPage) {
        self.page = page
        guard page.rotation == 0,
              let lines = page.selection(for: page.bounds(for: .cropBox))?.selectionsByLine(),
              !lines.isEmpty, lines.count < 1000 else { return }
        var runs = [Run]()
        for line in lines {
            let bounds = line.bounds(for: page)
            guard !bounds.isEmpty, line.numberOfTextRanges(on: page) == 1 else { return }
            let run = Run(bounds: bounds, range: line.range(at: 0, on: page))
            if bounds.height > bounds.width * 1.6, run.range.length > 2,
               let glyph = page.selection(for: NSRange(location:run.range.location,length:1)),
               glyph.bounds(for:page).height < bounds.height * 0.65 {
                vertical.append(run)
            } else {
                runs.append(run)
            }
        }

        // Form vertical bands first. A short run can bridge two long pieces
        // of the same line, so never decide a horizontal break until all
        // fragments are present. Short mathematical accents attach last.
        var bands = [Row]()
        for run in runs.sorted(by: { $0.bounds.width > $1.bounds.width }) {
            let b = run.bounds
            var closest: Int?
            var best = CGFloat.infinity
            for (i, band) in bands.enumerated() {
                let a = band.baseline, r = band.bounds
                let distance = abs(a.midY - b.midY)
                guard distance < best else { continue }
                let height = max(a.height, b.height)
                let accent = b.width <= height * 1.5 && b.height < r.height &&
                    r.intersects(b) && abs(r.midY - b.midY) < r.height * 0.78
                if distance < height * 0.42 || accent {
                    closest = i
                    best = distance
                }
            }
            if let i = closest {
                bands[i].runs.append(run)
                bands[i].bounds = bands[i].bounds.union(b)
            } else {
                bands.append(Row(baseline: b, bounds: b, runs: [run]))
            }
        }

        // Only split columns at a repeated gutter. Isolated whitespace in
        // a justified paragraph or an equation must stay inside its line.
        var gutters = [ClosedRange<CGFloat>]()
        for i in bands.indices {
            bands[i].runs.sort {
                if $0.bounds.minX == $1.bounds.minX { return $0.range.location < $1.range.location }
                return $0.bounds.minX < $1.bounds.minX
            }
            let band = bands[i]
            var edge = band.bounds.minX
            for run in band.runs {
                if run.bounds.minX - edge > band.baseline.height * 0.9,
                   edge - band.bounds.minX > band.baseline.height * 4,
                   band.bounds.maxX - run.bounds.minX > band.baseline.height * 4 {
                    gutters.append(edge...run.bounds.minX)
                    break
                }
                edge = max(edge, run.bounds.maxX)
            }
        }
        bands.sort { $0.baseline.midY > $1.baseline.midY }
        rows = bands
        let threshold = max(3, bands.count / 4)
        if gutters.count >= threshold {
            let centers = gutters.map { ($0.lowerBound + $0.upperBound) / 2 }.sorted()
            let middle = centers[centers.count / 2]
            if gutters.filter({$0.contains(middle)}).count >= threshold {
                divider = middle
                // Read down each column. A full-width heading or footer separates
                // blocks and is included once, in its original position.
                rows.removeAll(keepingCapacity:true)
                var right = [Row]()
                for band in bands {
                    if band.runs.contains(where:{ $0.bounds.minX < middle && $0.bounds.maxX > middle }) {
                        rows += right
                        right.removeAll(keepingCapacity:true)
                        rows.append(band)
                        continue
                    }
                    for side in [false,true] {
                        let parts = band.runs.filter { ($0.bounds.midX > middle) == side }
                        guard let widest = parts.max(by: { $0.bounds.width < $1.bounds.width }) else { continue }
                        let row = Row(baseline:widest.bounds,bounds:parts.reduce(CGRect.null){$0.union($1.bounds)},runs:parts)
                        if side { right.append(row) } else { rows.append(row) }
                    }
                }
                rows += right
            }
        }
        computeBands()
    }

    private mutating func computeBands() {
        guard !rows.isEmpty else { return }
        let bands = bandRects(rows.map { $0.bounds }, centers: rows.map { $0.baseline.midY }, requireHorizontalOverlap: true)
        for i in rows.indices { rows[i].band = bands[i] }
    }

    func snapBand(for rect: CGRect) -> CGRect? {
        var best: Row?
        var bestDy = CGFloat.infinity
        for row in rows {
            guard min(row.bounds.maxX, rect.maxX) - max(row.bounds.minX, rect.minX) > 0.5 else { continue }
            let dy = abs(row.bounds.midY - rect.midY)
            let dh = abs(row.bounds.height - rect.height)
            if dy <= 2.5 && dh <= 4.0 && dy < bestDy {
                best = row
                bestDy = dy
            }
        }
        guard let row = best, !row.band.isEmpty else { return nil }
        let freeInset = min(row.bounds.height * 0.055, 1.3) * 2
        guard row.bounds.height - row.band.height > freeInset + 1.5,
              row.band.minY >= rect.minY - 0.5,
              row.band.maxY <= rect.maxY + 0.5,
              row.band.height <= rect.height - 1.5 else { return nil }
        return CGRect(x: rect.minX, y: row.band.minY, width: rect.width, height: row.band.height)
    }

    // Horizontal motion (including dragging past a short line) never
    // switches rows. A small dead zone between lines filters hand jitter.
    // Distances use the non-overlapping band so the overlap strip of tight
    // lines resolves to whichever line the pointer is physically nearer.
    func nearest(_ pt: CGPoint, retaining previous: Int? = nil) -> Int? {
        var best: Int?
        var score = CGFloat.infinity
        for (i, row) in rows.enumerated() {
            let r = row.band.isEmpty ? row.bounds : row.band
            let dy = max(0, max(r.minY - pt.y, pt.y - r.maxY))
            let bias = previous == i ? min(1.6, row.baseline.height * 0.12) : 0
            let otherColumn = divider.map { x in
                (pt.x < x && r.minX >= x) || (pt.x >= x && r.maxX <= x)
            } ?? false
            let distance = dy + abs(row.baseline.midY - pt.y) * 0.12 - bias + (otherColumn ? row.bounds.height * 2 : 0)
            if distance < score { best = i; score = distance }
        }
        return best
    }
    var isUsable: Bool { !rows.isEmpty }

    // Use the true first and last text positions even when the pointer
    // travels through a page margin (including the gap between pages).
    func edge(start: Bool) -> CGPoint {
        let r = (start ? rows.first : rows.last)?.bounds ?? .zero
        return CGPoint(x: start ? r.minX : r.maxX, y: r.midY)
    }

    func contains(_ pt: CGPoint) -> Bool {
        if vertical.contains(where: { $0.bounds.contains(pt) }) { return true }
        guard let i = nearest(pt) else { return false }
        return rows[i].bounds.insetBy(dx: -8, dy: -3).contains(pt) &&
            rows[i].band.insetBy(dx: -8, dy: -3).contains(pt)
    }

    // PDFKit can put equation glyphs and diagram labels over the same
    // horizontal interval. Clip only within a run's own character indices.
    // The probe is limited to the row's band so a tightly-spaced neighbour
    // line can never contribute glyphs to this row.
    private func clipped(_ run: Run, band: CGRect, from x: CGFloat, to end: CGFloat) -> PDFSelection? {
        let r = run.bounds
        if x <= r.minX && end >= r.maxX { return page.selection(for: run.range) }
        let y = band.isEmpty ? r.midY - r.height * 0.2 : band.minY
        let h = band.isEmpty ? r.height * 0.4 : band.height
        let strip = CGRect(x: x, y: y, width: max(0.5, end - x), height: max(1, h))
        guard let hit = page.selection(for: strip) else { return nil }
        for i in 0..<hit.numberOfTextRanges(on: page) {
            let part = NSIntersectionRange(run.range, hit.range(at: i, on: page))
            if part.length > 0 { return page.selection(for: part) }
        }
        return nil
    }

    // If both ends are inside one continuous text fragment, follow that
    // fragment rather than catching overlapping strokes from another layer.
    private func localText(in row: Row, from a: CGPoint, to b: CGPoint) -> (PDFSelection, String)? {
        let left = min(a.x,b.x), right = max(a.x,b.x)
        guard right > left, row.runs.count > 1 else { return nil }
        let candidates = row.runs.filter {
            $0.bounds.minX <= left && $0.bounds.maxX >= right && $0.bounds.contains(a)
        }.sorted { abs($0.bounds.midY - a.y) < abs($1.bounds.midY - a.y) }
        for run in candidates {
            guard let piece = clipped(run, band: row.band, from: left, to: right), let text = piece.string else { continue }
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && clean.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) &&
                (clean.count > 1 || clean.unicodeScalars.first?.properties.isIdeographic == true) {
                return (piece,text)
            }
        }
        return nil
    }

    func selectLine(at pt: CGPoint) -> VisualPick? {
        if let run = vertical.first(where: { $0.bounds.insetBy(dx: -4, dy: -4).contains(pt) }),
           let sel = page.selection(for: run.range), let text = sel.string,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let b = sel.bounds(for: page)
            let x = b.width > 0.1 ? b.minX : run.bounds.minX
            let w = b.width > 0.1 ? b.width : run.bounds.width
            let area = bandRects([CGRect(x: x, y: run.bounds.minY, width: w, height: run.bounds.height)])[0]
            return VisualPick(selection: sel, text: text, parts: [area])
        }
        guard let idx = nearest(pt), rows[idx].bounds.insetBy(dx: -10, dy: -5).contains(pt) else { return nil }
        let row = rows[idx]
        var cursor: Int? = idx
        return select(CGPoint(x: row.bounds.minX, y: row.baseline.midY),
                      CGPoint(x: row.bounds.maxX, y: row.baseline.midY),
                      endpoint: &cursor)
    }

    func selectWord(at pt: CGPoint) -> VisualPick? {
        guard let idx = nearest(pt), rows[idx].bounds.insetBy(dx: -6, dy: -4).contains(pt) else { return nil }
        let row = rows[idx]
        if let word = page.selectionForWord(at: pt) {
            let wb = word.bounds(for: page)
            if !wb.isEmpty, wb.insetBy(dx: -5, dy: -4).contains(pt),
               min(wb.maxY, row.bounds.maxY + 2) > max(wb.minY, row.bounds.minY - 2),
               let s = word.string, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let parts = wb.width > 0.1
                    ? [CGRect(x: wb.minX, y: row.band.minY, width: wb.width, height: row.band.height)]
                    : []
                return VisualPick(selection: word, text: s, parts: parts)
            }
        }
        for half: CGFloat in [5, 9, 13] {
            var cursor: Int? = idx
            if let pick = select(CGPoint(x: max(row.bounds.minX, pt.x - half), y: pt.y),
                                 CGPoint(x: min(row.bounds.maxX, pt.x + half), y: pt.y),
                                 endpoint: &cursor),
               !pick.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return pick
            }
        }
        return nil
    }

    func select(_ a: CGPoint, _ b: CGPoint, endpoint: inout Int?) -> VisualPick? {
        if let run = vertical.first(where: { $0.bounds.contains(a) }) {
            let r = run.bounds
            let strip = CGRect(x:r.midX-r.width/4,y:min(a.y,b.y),width:r.width/2,height:abs(a.y-b.y))
            guard !strip.isEmpty, let hit = page.selection(for:strip) else { return nil }
            for i in 0..<hit.numberOfTextRanges(on:page) {
                let range=NSIntersectionRange(run.range,hit.range(at:i,on:page))
                if range.length > 0, let piece = page.selection(for:range), let text = piece.string {
                    let bnds = piece.bounds(for: page)
                    let xr = bnds.width > 0.1 ? bnds : r
                    let area = bandRects([CGRect(x: xr.minX, y: r.minY, width: xr.width, height: r.height)])[0]
                    return VisualPick(selection: piece, text: text, parts: [area])
                }
            }
            return nil
        }
        guard let top = rows.first, let bottom = rows.last, let doc = page.document else { return nil }
        let b = divider != nil ? b : (b.y > top.bounds.maxY + 2 ? edge(start:true) :
            (b.y < bottom.bounds.minY - 2 ? edge(start:false) : b))
        guard let first = nearest(a), let last = nearest(b, retaining: endpoint) else { return nil }
        endpoint = last
        if first == last, let match = localText(in: rows[first], from: a, to: b) {
            let row = rows[first]
            let bnds = match.0.bounds(for: page)
            let parts = bnds.width > 0.1
                ? [CGRect(x: bnds.minX, y: row.band.minY, width: bnds.width, height: row.band.height)]
                : []
            return VisualPick(selection: match.0, text: match.1, parts: parts)
        }
        let forward = first < last || (first == last && a.x <= b.x)
        let lo = min(first, last), hi = max(first, last)
        let result = PDFSelection(document: doc)
        var text = [String]()
        var parts = [CGRect]()
        for i in lo...hi {
            let row = rows[i]
            let left = i == lo ? (forward ? a.x : b.x) : row.bounds.minX
            let right = i == hi ? (forward ? b.x : a.x) : row.bounds.maxX
            var line = ""
            var lineMinX = CGFloat.infinity
            var lineMaxX = -CGFloat.infinity
            for run in row.runs {
                let r = run.bounds
                let x = max(left, r.minX), width = min(right, r.maxX) - x
                guard width > 0 else { continue }
                guard let piece = clipped(run, band: row.band, from: x, to: x + width), let s = piece.string else { continue }
                result.add(piece)
                let pb = piece.bounds(for: page)
                if pb.width > 0.01 && pb.minX.isFinite && pb.maxX.isFinite {
                    lineMinX = min(lineMinX, pb.minX)
                    lineMaxX = max(lineMaxX, pb.maxX)
                }
                let fragment = s.trimmingCharacters(in: .newlines)
                if fragment == "\u{F0AE}", r.minY > row.baseline.midY, !line.isEmpty {
                    line += "\u{20D7}" // Symbol font arrow above the preceding variable
                } else {
                    line += fragment
                }
            }
            if !line.isEmpty {
                text.append(line)
                if lineMinX.isFinite, lineMaxX - lineMinX > 0.5 {
                    parts.append(CGRect(x: lineMinX, y: row.band.minY,
                                        width: lineMaxX - lineMinX, height: row.band.height))
                }
            }
        }
        // PDFSelection.add reorders the ranges again. Keep the visual text for
        // both the annotation quote and Copy, and the band geometry for drawing.
        return text.isEmpty ? nil : VisualPick(selection: result, text: text.joined(separator: "\n"), parts: parts)
    }
}

final class StudyPDF: PDFView {
    private var visualRows: VisualRows?
    private var dragRow: Int?
    private var didDragText = false
    private struct PageSpan {
        let end: VisualRows
        let fixed: PDFSelection
        let fixedParts: [(page: PDFPage, rect: CGRect)]
        let text: String
        let forward: Bool
        var endpoint: Int?
    }
    private var span: PageSpan?
    // Single source of truth for row-based ("visual") selections. PDFKit's own
    // selection stays empty while a model is active, so its legacy full-line
    // overlay can never double-draw or deliver late selection-changed events
    // into the new state machine.
    private struct SelectionModel {
        let selection: PDFSelection
        let text: String?
        let parts: [(page: PDFPage, rect: CGRect)]
        let signature: String
    }
    private var model: SelectionModel?
    private(set) var selectionRevision = 0
    private var selectionEmitted = false
    private var lastEmittedSignature = ""
    private var findSelectionActive = false
    private var suppressNativeClear = false
    let selectionLayer = CAShapeLayer()
    override var currentSelection: PDFSelection? {
        get { model?.selection ?? super.currentSelection }
        set {
            clearModelOnly()
            super.currentSelection = newValue
        }
    }
    override func setCurrentSelection(_ selection: PDFSelection?, animate: Bool) {
        // A non-nil external selection (find, tests, PDFKit navigation) takes
        // over; a nil reset from PDFKit internals keeps our model alive.
        if selection != nil { clearModelOnly() }
        super.setCurrentSelection(selection, animate: animate)
    }
    var selectedText: String? {
        if let model { return model.text ?? model.selection.string }
        return super.currentSelection?.string
    }
    override func copy(_ sender: Any?) {
        if model != nil, document?.allowsCopying == true, let text = selectedText, !text.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            return
        }
        super.copy(sender)
    }
    private lazy var trail:InkPreview = {
        let view=InkPreview(frame:bounds);view.autoresizingMask=[.width,.height]
        addSubview(view,positioned:.above,relativeTo:nil);return view
    }()
    var penColor=0
    var penWidth:CGFloat=2
    var penAlpha:CGFloat=0.9
    var eraserSize:CGFloat=12
    var activeSymbol="★"
    var draggingInline=false
    var erasing=false
    var selectingMark=false
    var clozeMode=false
    var clozeColor=7
    var revealedClozeIDs=Set<String>()
    var paperTheme="light"
    private struct JumpRecord { let pos:Dict; let label:String }
    private var jumpStack=[JumpRecord]()
    private var concealed=false
    private var markStart: (PDFPage,CGPoint,CGPoint,String?)?
    private var symbolCenters=[String:CGPoint]()
    private var lastErasePoint:(PDFPage,CGPoint)?
    private var inkPreviews=[String:InkPreview]()
    private var inkToken=""
    private var lastCrossPageTime:CFAbsoluteTime=0
    private var lastBubbleColor = -1
    private var lastBubbleClozeColor = -1
    var hasActiveSelection:Bool {
        if boxLayer.path != nil { return true }
        guard let text=selectedText else { return false }
        return !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }
    private let symbolColors=[
        NSColor(calibratedRed:0.83,green:0.53,blue:0.02,alpha:1),
        NSColor(calibratedRed:0.12,green:0.62,blue:0.33,alpha:1),
        NSColor(calibratedRed:0.15,green:0.39,blue:0.92,alpha:1),
        NSColor(calibratedRed:0.86,green:0.15,blue:0.47,alpha:1),
        NSColor(calibratedRed:0.86,green:0.15,blue:0.15,alpha:1),
        NSColor(calibratedRed:0.92,green:0.35,blue:0.05,alpha:1),
        NSColor(calibratedRed:0.49,green:0.23,blue:0.93,alpha:1),
        NSColor(calibratedRed:0.03,green:0.57,blue:0.70,alpha:1)
    ]
    private func adjustSymbol(_ a:PDFAnnotation,_ p:PDFPage,_ pt:CGPoint,fontSize:CGFloat=16,displayStr:String="？"){
        let b=p.bounds(for:displayBox)
        let size=max(10,min(48,fontSize))
        let font=NSFont.systemFont(ofSize:size,weight:.bold)
        let measuredW=ceil((displayStr as NSString).size(withAttributes:[.font:font]).width)
        let boxH=max(24,ceil(size*1.65))
        let boxW=max(boxH,measuredW+12)
        a.bounds=CGRect(x:max(b.minX,min(pt.x-boxW/2,b.maxX-boxW)),y:max(b.minY,min(pt.y-boxH/2,b.maxY-boxH)),width:boxW,height:boxH)
        a.font=font;a.alignment = .center
    }
    func refreshCursor(_ winPoint:CGPoint){
        guard !isHidden else{return}
        let pos=convert(winPoint,from:nil)
        guard bounds.contains(pos) else{return}
        if !bubble.isHidden && bubble.frame.contains(pos) { NSCursor.arrow.set(); return }
        if isEditingText && editorContains(winPoint) { return }
        if let drag=textDrag {
            (drag.resizing ? NSCursor.crosshair : NSCursor.closedHand).set()
            return
        }
        if styleMode=="erase" { rubberCursor.set(); return }
        if ["box","textbox","ink"].contains(styleMode) || styleMode.hasPrefix("symbol-") {
            NSCursor.crosshair.set(); return
        }
        guard styleMode=="select", let p=page(for:pos,nearest:false) else { return }
        let pt=convert(pos,to:p)
        if !concealed, let (_,a,id)=regions.last(where:{$0.0===p && $0.1.type=="FreeText" && $0.1.bounds.contains(pt)}) {
            if symbolCenters[id]==nil {
                let vr=convert(a.bounds,from:p)
                if CGRect(x:vr.maxX-14,y:vr.minY,width:14,height:14).contains(pos) {
                    NSCursor.crosshair.set(); return
                }
            }
            NSCursor.openHand.set(); return
        }
        if p.annotations.contains(where:{$0.type=="Link" && $0.bounds.contains(pt)}) {
            NSCursor.pointingHand.set(); return
        }
        if visualRows?.page===p && visualRows?.contains(pt)==true {
            NSCursor.iBeam.set()
        }
    }
    func cancelGesture(){
        if erasing {handle("eraseEnd")};erasing=false;lastErasePoint=nil;markStart=nil;selectingMark=false;span=nil
        inkPage=nil;inkPoints=[];trail.reset();startBox=nil;boxPage=nil;boxPageRect=nil;boxLayer.path=nil
    }
    private func erasePoint(_ pos:CGPoint,_ phase:String) {
        if phase=="start" {lastErasePoint=nil}
        guard let p=page(for:pos,nearest:false) else{return}
        let pt=convert(pos,to:p)
        let radius=eraserSize/max(scaleFactor,0.2)
        var samples=[pt]
        if let prev=lastErasePoint,prev.0===p {
            let dx=pt.x-prev.1.x,dy=pt.y-prev.1.y
            let dist=hypot(dx,dy),stepSize=max(2,radius*0.6)
            let steps=max(1,Int(ceil(dist/stepSize)))
            samples=(1...steps).map{i in CGPoint(x:prev.1.x+dx*CGFloat(i)/CGFloat(steps),y:prev.1.y+dy*CGFloat(i)/CGFloat(steps))}
        }
        lastErasePoint=(p,pt)
        var hitIDs=[String]()
        var seen=Set<String>()
        for (page,a,id) in regions.reversed() {
            guard page===p,a.type != "Ink",!seen.contains(id) else{continue}
            let hitArea=a.bounds.insetBy(dx:-radius,dy:-radius)
            if samples.contains(where:{hitArea.contains($0)}) {
                seen.insert(id);hitIDs.append(id)
            }
        }
        var data:Dict=["num":pageNo(p),"x":pt.x,"y":pt.y,"radius":radius,"phase":phase]
        if !hitIDs.isEmpty {data["targets"]=hitIDs;data["target"]=hitIDs[0]}
        handle("erasePoint",data)
    }
    // Capture a fixed page anchor. Defer annotation clicks until mouse-up.
    func beginMarkedSelection(_ pos:CGPoint, clicks:Int)->Bool {
        guard let page=page(for:pos,nearest:false) else{return false}
        let pt=convert(pos,to:page)
        let item=concealed ? nil : regions.last(where:{$0.0===page && $0.1.type != "Ink" && $0.1.type != "FreeText" && $0.1.bounds.contains(pt)})
        if page.annotations.contains(where:{["Link","Widget","FreeText"].contains($0.type ?? "") && $0.bounds.contains(pt)}){return false}
        if visualRows?.page !== page { visualRows = VisualRows(page) }
        let inVisual = visualRows?.contains(pt) == true
        guard item != nil || inVisual || clicks >= 2 else {return false}
        if clicks>=3 {
            var picked: VisualPick?
            if let vline=visualRows?.selectLine(at:pt) {
                picked=vline
            } else if let line=page.selectionForLine(at:pt),line.bounds(for:page).insetBy(dx:-6,dy:-6).contains(pt),
                      let text=line.string, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                picked=VisualPick(selection: line, text: text, parts: [])
            }
            if let pick=picked, installPick(pick, on: page) { return true }
            guard item != nil else {return false}
        }
        if clicks==2 {
            var picked: VisualPick?
            if let vword=visualRows?.selectWord(at:pt) {
                picked=vword
            } else if let word=page.selectionForWord(at:pt),word.bounds(for:page).insetBy(dx:-4,dy:-4).contains(pt),
                      let text=word.string, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                picked=VisualPick(selection: word, text: text, parts: [])
            } else {
                for half:CGFloat in [6,10,14] {
                    if let s=page.selection(from:CGPoint(x:pt.x-half,y:pt.y),to:CGPoint(x:pt.x+half,y:pt.y)),
                       let text=s.string, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                        picked=VisualPick(selection: s, text: text, parts: [])
                        break
                    }
                }
            }
            if let pick=picked, installPick(pick, on: page) { return true }
            guard item != nil else {return false}
        }
        bubble.isHidden=true
        clearSelectionSilently()
        lastCrossPageTime=0
        NSCursor.iBeam.set()
        span = nil
        didDragText = false
        dragRow = visualRows?.nearest(pt)
        markStart=(page,pt,pos,item?.2);selectingMark=true;return true
    }
    private func installPick(_ pick: VisualPick, on page: PDFPage) -> Bool {
        let clean = pick.text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        let parts = pick.parts.isEmpty
            ? Self.normalizedParts(pick.selection)
            : pick.parts.map { (page, $0) }
        guard !parts.isEmpty else { return false }
        bubble.isHidden = true
        lastCrossPageTime = 0
        applySelection(pick.selection, text: pick.text, parts: parts, emit: true)
        return true
    }
    // Cache the stationary pages for the duration of a drag. Only the
    // page containing the pointer should be reselected on each mouse move.
    private func acrossPages(from start: VisualRows, at anchor: CGPoint, to end: PDFPage, at target: CGPoint) -> (PDFSelection, String, [(page: PDFPage, rect: CGRect)])? {
        guard let doc = document else { return nil }
        if span?.end.page !== end {
            let a = doc.index(for:start.page), b = doc.index(for:end)
            guard a != NSNotFound, b != NSNotFound, a != b else { return nil }
            let forward = a < b
            let fixed = PDFSelection(document:doc)
            var fixedParts: [(page: PDFPage, rect: CGRect)] = []
            var text = [String]()
            let endRows = VisualRows(end)
            guard endRows.isUsable else { return nil }
            for index in (forward ? a : b+1)..<(forward ? b : a+1) {
                guard let page = doc.page(at:index) else { return nil }
                let rows = index == a ? start : VisualRows(page)
                guard rows.isUsable else { return nil }
                let begin = index == a ? anchor : rows.edge(start:forward)
                var cursor: Int?
                if let pick = rows.select(begin, rows.edge(start:!forward),endpoint:&cursor) {
                    fixed.add(pick.selection)
                    for r in pick.parts { fixedParts.append((page, r)) }
                    text.append(pick.text)
                }
            }
            span = PageSpan(end:endRows,fixed:fixed,fixedParts:fixedParts,text:text.joined(separator:"\n"),forward:forward)
        }
        guard var cached = span else { return nil }
        let result = PDFSelection(document:doc)
        result.add(cached.fixed)
        var parts = cached.fixedParts
        let tailPick = cached.end.select(cached.end.edge(start:cached.forward),target,endpoint:&cached.endpoint)
        span = cached
        if let pick = tailPick {
            result.add(pick.selection)
            let tailParts = pick.parts.map { (end, $0) }
            parts = cached.forward ? parts + tailParts : tailParts + parts
        }
        let tail = tailPick?.text ?? ""
        let quotes = cached.forward ? [cached.text,tail] : [tail,cached.text]
        let joined = quotes.filter{!$0.isEmpty}.joined(separator:"\n")
        return joined.isEmpty ? nil : (result, joined, parts)
    }
    private func dragMarked(_ pos:CGPoint,finish:Bool,event:NSEvent?=nil){
        guard let (p,pt,start,id)=markStart else{return}
        if !finish {
            if let ev=event { scroll?.documentView?.autoscroll(with:ev) }
            NSCursor.iBeam.set()
        }
        let moved = hypot(pos.x-start.x,pos.y-start.y) >= 2
        if moved { didDragText = true }
        if !moved, currentSelection != nil { clearSelectionSilently() }
        if moved,let end=page(for:pos,nearest:true) {
            let target=convert(pos,to:end)
            // Compute on the same page immediately. Only throttle expensive cross-page updates.
            var selection: PDFSelection?
            var quote: String?
            var parts: [(page: PDFPage, rect: CGRect)] = []
            if p === end, let rows = visualRows, rows.page === p, rows.contains(pt) {
                if let pick = rows.select(pt, target, endpoint: &dragRow) {
                    selection = pick.selection
                    quote = pick.text
                    parts = pick.parts.map { (p, $0) }
                }
            } else if p === end {
                if let native = p.selection(from:pt,to:target) {
                    selection = native
                    quote = native.string
                    parts = Self.normalizedParts(native)
                }
            } else {
                let now=CFAbsoluteTimeGetCurrent()
                if finish || now-lastCrossPageTime>=0.016 {
                    lastCrossPageTime=now
                    if let rows=visualRows, rows.page === p, rows.isUsable,
                       let pick=acrossPages(from:rows,at:pt,to:end,at:target) {
                        selection=pick.0
                        quote=pick.1
                        parts=pick.2
                    } else if let native=document?.selection(from:p,at:pt,to:end,at:target) {
                        selection=native
                        quote=native.string
                        parts=Self.normalizedParts(native)
                    }
                } else {
                    return
                }
            }
            if let selection=selection,
               !(quote ?? selection.string ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                applySelection(selection, text: quote, parts: parts, emit: false)
            } else if model != nil, (finish || (p === end && hypot(target.x - pt.x, target.y - pt.y) < 4)) {
                clearSelectionSilently()
            }
        }
        if finish {
            let clickedPage=markStart?.0
            let clickedPt=markStart?.1
            selectingMark=false;markStart=nil;span=nil
            if hasActiveSelection {
                emitSelectionNow()
            } else if !didDragText, let id=id {
                if clozeMode && regions.contains(where:{$0.2 == id && isClozeTarget($0.1)}) {
                    toggleClozeReveal(id)
                } else {
                    handle("hit",["id":id])
                }
            } else if !didDragText, !clozeMode, let cp=clickedPage, let pt=clickedPt, tryJumpCitation(at:pt,on:cp) {
                return
            } else {
                handle("cancel")
            }
        }
    }
    private let linkHandler=LinkHandler()
    var send: (String,Dict)->Void = {_,_ in}
    var dropHandler: (([URL]) -> Void)?
    var dragStateHandler: ((Bool) -> Void)?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !droppedFileURLs(from: sender).isEmpty {
            dragStateHandler?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !droppedFileURLs(from: sender).isEmpty { return .copy }
        return super.draggingUpdated(sender)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        dragStateHandler?(false)
        super.draggingExited(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedFileURLs(from: sender)
        if !urls.isEmpty {
            dragStateHandler?(false)
            dropHandler?(urls)
            return true
        }
        return super.performDragOperation(sender)
    }
    var docID = ""
    var styleMode = "select"
    var fitMode = "width"
    var regions: [(PDFPage,PDFAnnotation,String)] = []
    var targets: [PDFDestination] = []
    var watch: [NSObjectProtocol] = []
    var pending: DispatchWorkItem?
    var selecting: DispatchWorkItem?
    var startBox: CGPoint?
    var boxPage: PDFPage?
    private var boxPageRect: (page: PDFPage, rect: CGRect)?
    var boxLayer = CAShapeLayer()
    private let pulseLayer = CAShapeLayer()
    private var pulseWork: DispatchWorkItem?
    var inkPage: PDFPage?
    var inkPoints = [CGPoint]()
    var drawingInk: Bool { inkPage != nil }
    var searchMatches: [PDFSelection] = []
    var searchIndex = -1
    var searchTerm = ""
    var scroll:NSScrollView? { documentView?.enclosingScrollView }
    var count:Int { document?.pageCount ?? 0 }
    func pageNo(_ p:PDFPage?) -> Int {
        guard let p=p,let doc=document else{return 1}
        return min(doc.pageCount-1,doc.index(for:p))+1
    }
    func handle(_ name:String,_ payload:Dict=[:]) {
        guard !docID.isEmpty else{return}
        var data=payload;data["doc"]=docID;send(name,data)
    }
    private lazy var rubberCursor: NSCursor = {
        // Draw a bitmap-backed cursor even if NSImage cannot decode the SVG.
        let source=Bundle.main.url(forResource:"eraser",withExtension:"svg").flatMap{NSImage(contentsOf:$0)}
        let img=NSImage(size:NSSize(width:28,height:28),flipped:false){ rect in
            if let source=source,source.isValid {source.draw(in:rect);return true}
            let shape=NSBezierPath()
            shape.move(to:CGPoint(x:3,y:10));shape.line(to:CGPoint(x:16,y:26))
            shape.line(to:CGPoint(x:26,y:17));shape.line(to:CGPoint(x:15,y:4));shape.line(to:CGPoint(x:9,y:4));shape.close()
            NSColor(calibratedRed:1,green:0.68,blue:0.69,alpha:1).setFill();shape.fill()
            NSColor.darkGray.setStroke();shape.lineWidth=1.5;shape.stroke();return true
        }
        return NSCursor(image:img,hotSpot:NSPoint(x:4,y:19))
    }()
    override func resetCursorRects(){
        super.resetCursorRects()
        if ["box","textbox","ink"].contains(styleMode) || styleMode.hasPrefix("symbol-") {addCursorRect(bounds,cursor:.crosshair)}
        if styleMode=="erase" {addCursorRect(bounds,cursor:rubberCursor)}
    }
    func queue(){
        bubble.isHidden=true
        pending?.cancel()
        let next=DispatchWorkItem{[weak self] in
            guard let self=self, self.document != nil else{return}
            self.handle("state",self.state())
        }
        pending=next
        DispatchQueue.main.asyncAfter(deadline:.now()+0.075,execute:next)
    }
    func setup(){
        delegate=linkHandler
        backgroundColor=NSColor(calibratedRed:0.902,green:0.910,blue:0.925,alpha:1)
        displayDirection = .vertical
        minScaleFactor=0.2;maxScaleFactor=32
        autoScales=false
        displaysPageBreaks=true
        pageShadowsEnabled=true
        pageBreakMargins=NSEdgeInsets(top:14,left:16,bottom:14,right:16)
        wantsLayer=true
        boxLayer.fillColor=NSColor(calibratedRed:0.0,green:0.44,blue:0.89,alpha:0.14).cgColor
        boxLayer.strokeColor=NSColor(calibratedRed:0.0,green:0.44,blue:0.89,alpha:0.88).cgColor
        boxLayer.lineWidth=1.6
        boxLayer.lineDashPattern=[5,3]
        boxLayer.zPosition=12
        boxLayer.actions=["path":NSNull(),"hidden":NSNull(),"bounds":NSNull(),"position":NSNull()]
        layer?.addSublayer(boxLayer)
        selectionLayer.fillColor=NSColor(srgbRed:0.0,green:0.48,blue:1.0,alpha:0.22).cgColor
        selectionLayer.zPosition=10
        selectionLayer.actions=["path":NSNull(),"hidden":NSNull(),"bounds":NSNull(),"position":NSNull()]
        layer?.addSublayer(selectionLayer)
        pulseLayer.fillColor=NSColor.systemYellow.withAlphaComponent(0.20).cgColor
        pulseLayer.strokeColor=NSColor(calibratedRed:0.86,green:0.59,blue:0.09,alpha:0.95).cgColor
        pulseLayer.lineWidth=2.2
        pulseLayer.zPosition=15
        pulseLayer.opacity=0
        layer?.addSublayer(pulseLayer)
        configureScrollBars()
        ensureOverlayLayerOrder()
    }
    private func configureScrollBars(){
        guard let sc=scroll else{ return }
        // Keep bottom horizontal scrollbar completely invisible and non-interactive
        // even if PDFKit flips hasHorizontalScroller back during tile/reflectScrolledClipView;
        // trackpad horizontal panning and programmatic scrolling remain unaffected.
        if !(sc.horizontalScroller is HiddenScroller) {
            let hidden = HiddenScroller()
            hidden.alphaValue = 0
            sc.horizontalScroller = hidden
        }
        if sc.hasHorizontalScroller { sc.hasHorizontalScroller=false }
        if sc.scrollerStyle != .overlay { sc.scrollerStyle = .overlay }
    }
    func flashTarget(_ rectInView:CGRect){
        ensureOverlayLayerOrder()
        pulseWork?.cancel()
        pulseLayer.removeAllAnimations()
        let target=rectInView.insetBy(dx:-5,dy:-4)
        guard !target.isEmpty, target.intersects(bounds) else { return }
        CATransaction.begin();CATransaction.setDisableActions(true)
        pulseLayer.path=CGPath(roundedRect:target,cornerWidth:5,cornerHeight:5,transform:nil)
        pulseLayer.opacity=1
        CATransaction.commit()
        let anim=CABasicAnimation(keyPath:"opacity")
        anim.fromValue=1.0;anim.toValue=0.0;anim.duration=0.95
        anim.timingFunction=CAMediaTimingFunction(name:.easeOut)
        pulseLayer.opacity=0
        pulseLayer.add(anim,forKey:"pulseFade")
        let work=DispatchWorkItem{[weak self] in self?.pulseLayer.path=nil}
        pulseWork=work
        DispatchQueue.main.asyncAfter(deadline:.now()+1.0,execute:work)
    }
    func observe(){
        let center=NotificationCenter.default
        for name in [Notification.Name.PDFViewPageChanged,.PDFViewScaleChanged,.PDFViewChangedHistory] {
            watch.append(center.addObserver(forName:name,object:self,queue:.main){[weak self] _ in self?.viewportChanged()})
        }
        if let clip=scroll?.contentView{
            clip.postsBoundsChangedNotifications=true
            watch.append(center.addObserver(forName:NSView.boundsDidChangeNotification,object:clip,queue:.main){[weak self] _ in self?.viewportChanged()})
        }
        watch.append(center.addObserver(forName:.PDFViewSelectionChanged,object:self,queue:.main){[weak self] _ in self?.nativeSelectionChanged()})
    }
    private func viewportChanged(){
        configureScrollBars()
        syncSelectionLayer()
        queue()
    }
    private func round2(_ v:CGFloat)->Int { Int((v*100).rounded()) }
    private func markSignature(_ mark:Dict)->String {
        var s = mark["quote"] as? String ?? ""
        for p in mark["parts"] as? [Dict] ?? [] {
            let num = p["num"] as? Int ?? 0
            s += "|\(num):\(round2(scalar(p["x"]) ?? 0)),\(round2(scalar(p["y"]) ?? 0)),\(round2(scalar(p["w"]) ?? 0)),\(round2(scalar(p["h"]) ?? 0))"
        }
        return s
    }
    // Drop the visual model and its overlay without touching PDFKit state.
    private func clearModelOnly(){
        model=nil
        CATransaction.begin();CATransaction.setDisableActions(true)
        selectionLayer.path=nil
        CATransaction.commit()
    }
    private func ensureOverlayLayerOrder(){
        guard let root=layer else{ return }
        let scale=window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let scrollLayer=scroll?.layer
        CATransaction.begin();CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for overlay in [selectionLayer, boxLayer, pulseLayer] {
            overlay.contentsScale=scale
            if overlay.frame != bounds { overlay.frame=bounds }
            if overlay.superlayer !== root { root.addSublayer(overlay) }
            if let scrollLayer, let layers=root.sublayers,
               let idx=layers.firstIndex(of: overlay),
               let sIdx=layers.firstIndex(of: scrollLayer),
               idx < sIdx {
                overlay.removeFromSuperlayer()
                root.addSublayer(overlay)
            }
        }
        if let bl=bubble.layer, bl.zPosition < 50 { bl.zPosition=50 }
    }
    override func viewDidMoveToWindow(){
        super.viewDidMoveToWindow()
        configureScrollBars()
        ensureOverlayLayerOrder()
        syncSelectionLayer()
    }
    override func layout(){
        super.layout()
        configureScrollBars()
        ensureOverlayLayerOrder()
        syncSelectionLayer()
    }
    private func syncBoxLayer(){
        ensureOverlayLayerOrder()
        guard startBox == nil else { return }
        CATransaction.begin();CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let (page, rect) = boxPageRect, !isHidden, targetScale == nil else {
            if boxPageRect == nil { boxLayer.path = nil }
            return
        }
        let viewRect = convert(rect, from: page).intersection(bounds)
        if !viewRect.isNull, viewRect.width > 1, viewRect.height > 1 {
            boxLayer.path = CGPath(roundedRect: viewRect, cornerWidth: 3, cornerHeight: 3, transform: nil)
        } else {
            boxLayer.path = nil
        }
    }
    private func syncSelectionLayer(){
        ensureOverlayLayerOrder()
        CATransaction.begin();CATransaction.setDisableActions(true)
        if let model=model, !isHidden, targetScale == nil, !model.parts.isEmpty {
            let path=CGMutablePath()
            for (page,r) in model.parts {
                let viewRect=convert(r,from:page)
                guard viewRect.width>0.1, viewRect.height>0.1, viewRect.minX.isFinite, viewRect.minY.isFinite else { continue }
                let clipped=viewRect.intersection(bounds)
                guard !clipped.isNull, clipped.width>0.1, clipped.height>0.1 else { continue }
                let radius=min(2.4,min(clipped.width,clipped.height)*0.16)
                path.addRoundedRect(in:clipped,cornerWidth:radius,cornerHeight:radius)
            }
            selectionLayer.path=path.isEmpty ? nil : path
        } else {
            selectionLayer.path=nil
        }
        CATransaction.commit()
        syncBoxLayer()
    }
    // Single entry point for every visual selection update. Drag frames,
    // double/triple clicks, find-owned clears and atomic commits all land here,
    // bumping a monotonic revision so stale debounced callbacks are discarded.
    private func applySelection(_ selection: PDFSelection?, text: String?, parts: [(page: PDFPage, rect: CGRect)], emit: Bool){
        selecting?.cancel();selecting=nil
        var finalParts=parts
        if finalParts.isEmpty, let selection=selection { finalParts=Self.normalizedParts(selection) }
        let rawText=text ?? selection?.string ?? ""
        let clean=rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let selection=selection, !clean.isEmpty, !finalParts.isEmpty else {
            if model != nil {
                selectionRevision += 1
                model=nil
                syncSelectionLayer()
            }
            if emit { emitSelectionNow() }
            return
        }
        let dicts:[Dict]=finalParts.map{["num":pageNo($0.page),"x":$0.rect.minX,"y":$0.rect.minY,"w":$0.rect.width,"h":$0.rect.height]}
        let sig=markSignature(["quote":text ?? selection.string ?? "","parts":dicts])
        if !emit, model?.signature == sig { return }
        selectionRevision += 1
        findSelectionActive=false
        selection.color=NSColor.clear
        model=SelectionModel(selection:selection,text:text,parts:finalParts,signature:sig)
        if super.currentSelection != nil {
            suppressNativeClear=true
            super.clearSelection()
            suppressNativeClear=false
        }
        syncSelectionLayer()
        if emit { emitSelectionNow() }
    }
    // Background imports and live selections both persist final line bands (geom 2).
    nonisolated static func normalizedParts(_ selection: PDFSelection) -> [(page: PDFPage, rect: CGRect)] {
        var order=[PDFPage]()
        var byPage=[ObjectIdentifier:[CGRect]]()
        for line in selection.selectionsByLine() {
            for p in line.pages {
                let r=line.bounds(for:p)
                guard r.width>0.01, r.height>0.01, r.width.isFinite, r.height.isFinite else{continue}
                let key=ObjectIdentifier(p)
                if byPage[key] == nil { order.append(p); byPage[key]=[] }
                byPage[key]!.append(r)
            }
        }
        var out=[(page: PDFPage, rect: CGRect)]()
        for p in order {
            for r in normalizeLineRects(byPage[ObjectIdentifier(p)] ?? []) { out.append((p,r)) }
        }
        return out
    }
    nonisolated static func normalizeLineRects(_ rects:[CGRect])->[CGRect]{
        bandRects(mergeLineRects(rects))
    }
    private func clearSelectionSilently(){
        selecting?.cancel();selecting=nil
        selectionRevision += 1
        findSelectionActive=false
        selectionEmitted=false
        lastEmittedSignature=""
        model=nil
        if super.currentSelection != nil {
            suppressNativeClear=true
            super.clearSelection()
            suppressNativeClear=false
        }
        CATransaction.begin();CATransaction.setDisableActions(true)
        selectionLayer.path=nil
        CATransaction.commit()
    }
    func emitSelectionNow(){
        selecting?.cancel();selecting=nil
        guard !isHidden else{return}
        if ["box","textbox","erase","ink"].contains(styleMode) || styleMode.hasPrefix("symbol-") {return}
        if let selection=selectedMark() {
            let sig=markSignature(selection)
            if selectionEmitted && sig == lastEmittedSignature { return }
            selectionEmitted=true
            lastEmittedSignature=sig
            handle("selection",selection)
        } else if selectionEmitted {
            selectionEmitted=false
            lastEmittedSignature=""
            handle("cancel")
        }
    }
    func flushSelectionIfNeeded(){
        guard !isHidden,!selectionEmitted else{return}
        if ["box","textbox","erase","ink"].contains(styleMode) || styleMode.hasPrefix("symbol-") {return}
        if let selection=selectedMark() {
            selecting?.cancel();selecting=nil
            selectionEmitted=true
            lastEmittedSignature=markSignature(selection)
            handle("selection",selection)
        }
    }
    func finishNativeSelectionIfReady(){
        guard NSEvent.pressedMouseButtons & 1 == 0 else{return}
        if hasActiveSelection && !selectionEmitted {
            emitSelectionNow()
        } else if !hasActiveSelection && selectionEmitted {
            emitSelectionNow()
        }
    }
    private func nativeSelectionChanged(){
        guard !suppressNativeClear else{return}
        if model != nil {
            // Only a non-empty PDFKit selection means the native path took over.
            if let native=super.currentSelection,
               !(native.string ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                clearModelOnly()
                selectionRevision += 1
            } else {
                return
            }
        }
        if findSelectionActive { return }
        scheduleNativeEmit()
    }
    private func scheduleNativeEmit(){
        selecting?.cancel();selecting=nil
        selectionEmitted=false
        if selectingMark {return}
        let dragging = NSEvent.pressedMouseButtons & 1 != 0
        if dragging && !bubble.isHidden { bubble.isHidden=true }
        let rev=selectionRevision
        let next=DispatchWorkItem{[weak self] in
            guard let self=self, !self.isHidden, self.selectionRevision == rev else{return}
            if ["box","textbox","erase","ink"].contains(self.styleMode) || self.styleMode.hasPrefix("symbol-") {return}
            if self.selectingMark {return}
            if NSEvent.pressedMouseButtons & 1 != 0 {
                if !self.bubble.isHidden { self.bubble.isHidden=true }
                self.scheduleNativeEmit()
                return
            }
            self.emitSelectionNow()
        }
        selecting=next
        DispatchQueue.main.asyncAfter(deadline:.now()+(dragging ? 0.04:0.008),execute:next)
    }
    func closeDoc(){
        visualRows=nil
        model=nil;selectionRevision += 1;findSelectionActive=false;lastEmittedSignature=""
        commitInlineEdit()
        cancelTextDrag();cancelGesture();symbolCenters.removeAll()
        for view in inkPreviews.values {view.removeFromSuperview()};inkPreviews.removeAll()
        endPreview(commit:false);bubble.isHidden=true
        pending?.cancel();selecting?.cancel();selecting=nil
        selectionEmitted=false;lastCrossPageTime=0
        CATransaction.begin();CATransaction.setDisableActions(true)
        selectionLayer.path=nil
        CATransaction.commit()
        watch.forEach{NotificationCenter.default.removeObserver($0)}
        watch=[];targets=[];searchMatches=[];searchIndex = -1;searchTerm="";highlightedSelections=nil
        pulseWork?.cancel();pulseWork=nil;pulseLayer.removeAllAnimations();pulseLayer.path=nil;pulseLayer.opacity=0
        startBox=nil;boxPage=nil;boxPageRect=nil;boxLayer.path=nil
        clozeMode=false;revealedClozeIDs.removeAll();jumpStack.removeAll()
        regions=[];docID="";concealed=false;isHidden=true;document=nil
    }
    func outline(_ node: PDFOutline?,_ depth:Int = 0) -> [Dict] {
        guard let node=node,depth<40 else {return []}
        var rows:[Dict]=[]
        for i in 0..<node.numberOfChildren {
            guard let child=node.child(at:i) else{continue}
            if let dest=child.destination ?? (child.action as? PDFActionGoTo)?.destination {
                rows.append(["title":child.label ?? "章节","num":pageNo(dest.page),"level":depth,"idx":targets.count])
                targets.append(dest)
            }
            rows += outline(child,depth+1)
        }
        return rows
    }
    func setMode(_ mode:String){
        displayMode = mode=="single" ? .singlePage : (mode=="two" ? .twoUpContinuous : .singlePageContinuous)
        layoutDocumentView()
        configureScrollBars()
        syncSelectionLayer()
    }
    func place(_ m:Dict){
        guard let parent=superview, let width=scalar(m["w"]),let height=scalar(m["h"]) else{return}
        let y=parent.bounds.height-(scalar(m["y"]) ?? 0)-height
        let box=CGRect(x:scalar(m["x"]) ?? 0,y:y,width:width,height:height).integral
        if frame != box {
            let saved=state()
            frame=box
            if document != nil {
                fit(fitMode)
                locate(saved)
            }
            syncSelectionLayer()
        }
    }
    func fit(_ mode:String){
        guard let page=currentPage ?? document?.page(at:0) else{return}
        fitMode=mode
        let b=page.bounds(for:displayBox)
        let rotate=abs(page.rotation)%180==90
        let w=rotate ? b.height:b.width,h=rotate ? b.width:b.height
        let width=(bounds.width-56)/(max(1,w)*(displayMode == .twoUpContinuous ? 2:1))
        if mode=="width" {scaleFactor=width}
        if mode=="page" {scaleFactor=min(width,(bounds.height-26)/max(1,h))}
        layoutDocumentView()
        configureScrollBars()
        syncSelectionLayer()
    }
    // Keep the document point under the cursor fixed, including horizontal scroll.
    func zoom(_ value:CGFloat,at pivot:CGPoint?=nil){
        fitMode="manual"
        let p=pivot ?? CGPoint(x:bounds.midX,y:bounds.midY)
        guard let page=page(for:p,nearest:true) else{return}
        let loc=convert(p,to:page)
        scaleFactor=max(0.2,min(32,value));layoutDocumentView()
        move(convert(loc,from:page),to:p)
        configureScrollBars()
        syncSelectionLayer()
    }
    // One raster of the visible spread per gesture. Keep PDFKit at its original
    // scale during the burst, then perform one anchored vector layout.
    // Pure GPU layer transform during pinch/wheel zoom: 0ms start, 0 CPU redraw,
    // then one atomic vector commit when the gesture settles.
    private var settle:DispatchWorkItem?
    private var targetScale:CGFloat?,pivot=CGPoint.zero,pivotDoc=CGPoint.zero,originalScale:CGFloat=1
    private var lastLiveScaleEmit:CFTimeInterval=0
    var liveScale:CGFloat {targetScale ?? scaleFactor}
    func emitLiveScaleIfNeeded(force:Bool=false){
        let now=CACurrentMediaTime()
        if !force && now - lastLiveScaleEmit < 0.05 { return }
        lastLiveScaleEmit=now
        handle("liveScale",["scale":liveScale])
    }
    func previewZoom(_ value:CGFloat, at point:CGPoint, phase:NSEvent.Phase=[]){
        if (phase == .ended || phase == .cancelled), targetScale != nil {
            endPreview()
            return
        }
        let next=max(0.2,min(32,value))
        guard abs(next-liveScale)>0.00001,document != nil else{return}
        guard let sc=scroll, let dv=sc.documentView else{ zoom(next,at:point); return }
        dv.wantsLayer=true
        sc.contentView.wantsLayer=true
        guard let dl=dv.layer else{ zoom(next,at:point); return }
        if targetScale==nil {
            bubble.isHidden=true
            selectionLayer.isHidden=true
            boxLayer.isHidden=true
            originalScale=scaleFactor
            pivot=point
            pivotDoc=dv.convert(point, from:self)
        }
        targetScale=next
        let ratio=next/max(originalScale, 0.01)
        let lb=dl.bounds
        let ap=dl.anchorPoint
        let cx=lb.origin.x + ap.x * lb.size.width
        let cy=lb.origin.y + ap.y * lb.size.height
        let px=pivotDoc.x
        let py=(dv.isFlipped != dl.isGeometryFlipped) ? (lb.origin.y + lb.size.height - (pivotDoc.y - lb.origin.y)) : pivotDoc.y
        var t=CATransform3DIdentity
        t=CATransform3DTranslate(t, (px-cx)*(1-ratio), (py-cy)*(1-ratio), 0)
        t=CATransform3DScale(t, ratio, ratio, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dl.transform=t
        CATransaction.commit()
        settle?.cancel()
        let work=DispatchWorkItem{[weak self] in self?.endPreview()}
        settle=work
        let delay:TimeInterval = (phase == .began || phase == .changed) ? 0.35 : 0.16
        DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:work)
    }
    func endPreview(commit:Bool=true, instant:Bool=false){
        settle?.cancel();settle=nil
        let resetDocLayer = { [weak self] in
            if let dl=self?.scroll?.documentView?.layer, !CATransform3DIsIdentity(dl.transform) {
                dl.transform=CATransform3DIdentity
            }
        }
        guard let scale=targetScale else{
            CATransaction.begin();CATransaction.setDisableActions(true)
            resetDocLayer()
            CATransaction.commit()
            selectionLayer.isHidden=false
            boxLayer.isHidden=false
            syncSelectionLayer()
            return
        }
        targetScale=nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        resetDocLayer()
        if commit { zoom(scale, at:pivot) }
        CATransaction.commit()
        selectionLayer.isHidden=false
        boxLayer.isHidden=false
        syncSelectionLayer()
        if commit { queue() }
    }
    func scrollBy(dx:CGFloat=0, dy:CGFloat=0)->Bool {
        guard let content=scroll?.contentView else { return false }
        endPreview(instant:true)
        var rect=content.bounds
        let old=rect.origin
        rect.origin.x += dx
        rect.origin.y += (content.isFlipped ? dy : -dy)
        let clamped=content.constrainBoundsRect(rect).origin
        guard abs(clamped.x-old.x) > 0.5 || abs(clamped.y-old.y) > 0.5 else { return false }
        content.scroll(to:clamped)
        scroll?.reflectScrolledClipView(content)
        configureScrollBars()
        syncSelectionLayer()
        queue()
        return true
    }
    func handleNavigationKey(_ keyCode:UInt16, mods:NSEvent.ModifierFlags)->Bool {
        guard document != nil, !isHidden, !isEditingText else { return false }
        if !mods.intersection([.command,.control,.option]).isEmpty { return false }
        let single = displayMode == .singlePage
        let stepH = max(120, bounds.height * 0.84)
        switch keyCode {
        case 49: // Space / Shift+Space
            let up = mods.contains(.shift)
            if !scrollBy(dy: up ? -stepH : stepH), single {
                if up { if canGoToPreviousPage { goToPreviousPage(nil) } }
                else { if canGoToNextPage { goToNextPage(nil) } }
            }
            return true
        case 116: // PageUp
            if !scrollBy(dy: -stepH), canGoToPreviousPage { goToPreviousPage(nil) }
            return true
        case 121: // PageDown
            if !scrollBy(dy: stepH), canGoToNextPage { goToNextPage(nil) }
            return true
        case 115: // Home
            if let first=document?.page(at:0) { go(to:first); locate(["num":1,"top":0,"left":0]); queue() }
            return true
        case 119: // End
            if count > 0, let last=document?.page(at:count-1) { go(to:last); queue() }
            return true
        case 126: // ArrowUp
            if !scrollBy(dy: -58), single, canGoToPreviousPage { goToPreviousPage(nil) }
            return true
        case 125: // ArrowDown
            if !scrollBy(dy: 58), single, canGoToNextPage { goToNextPage(nil) }
            return true
        case 123: // ArrowLeft
            if mods.contains(.shift) { _ = scrollBy(dx: -58) }
            else { _ = stepPagePreservingViewport(delta: -1) }
            return true
        case 124: // ArrowRight
            if mods.contains(.shift) { _ = scrollBy(dx: 58) }
            else { _ = stepPagePreservingViewport(delta: 1) }
            return true
        default:
            return false
        }
    }
    func stepPagePreservingViewport(delta:Int)->Bool {
        guard let doc=document, doc.pageCount > 0 else { return false }
        let viewCenter=CGPoint(x:bounds.midX, y:bounds.midY)
        guard let cur=page(for:viewCenter, nearest:true) ?? currentPage else { return false }
        let curIdx=doc.index(for:cur)
        let curRect=convert(cur.bounds(for:displayBox), from:cur)
        var step=delta
        if (displayMode == .twoUp || displayMode == .twoUpContinuous), abs(delta) == 1 {
            let probeIdx=curIdx + delta
            if probeIdx >= 0 && probeIdx < doc.pageCount, let probe=doc.page(at:probeIdx) {
                let probeRect=convert(probe.bounds(for:displayBox), from:probe)
                if abs(probeRect.midY - curRect.midY) < max(curRect.height, probeRect.height) * 0.45 {
                    step = delta * 2
                }
            }
        }
        let targetIdx=max(0, min(doc.pageCount - 1, curIdx + step))
        guard targetIdx != curIdx, let target=doc.page(at:targetIdx) else { return false }
        endPreview(instant:true)
        let relX=min(1, max(0, (viewCenter.x - curRect.minX) / max(curRect.width, 1)))
        let relY=min(1, max(0, (viewCenter.y - curRect.minY) / max(curRect.height, 1)))
        if displayMode == .singlePage || displayMode == .twoUp {
            go(to:target)
            layoutDocumentView()
        }
        var targetRect=convert(target.bounds(for:displayBox), from:target)
        if targetRect.width <= 0 || targetRect.height <= 0 {
            go(to:target)
            layoutDocumentView()
            targetRect=convert(target.bounds(for:displayBox), from:target)
        }
        let anchor=CGPoint(
            x:targetRect.minX + relX * targetRect.width,
            y:targetRect.minY + relY * targetRect.height
        )
        move(anchor, to:viewCenter)
        syncSelectionLayer()
        queue()
        return true
    }
    func move(_ p:CGPoint,to target:CGPoint){
        guard let content=scroll?.contentView else{return}
        let a=content.convert(p,from:self), b=content.convert(target,from:self)
        var rect=content.bounds
        rect.origin.x += a.x-b.x;rect.origin.y += a.y-b.y
        content.scroll(to:content.constrainBoundsRect(rect).origin)
        scroll?.reflectScrolledClipView(content)
        configureScrollBars()
        syncSelectionLayer()
    }
    func state()->Dict {
        guard let p=currentPage else{return [:]}
        let b=convert(p.bounds(for:displayBox),from:p)
        let n=pageNo(p)
        return ["num":n,"scale":liveScale,"fit":fitMode,"label":"第 \(n) 页",
                "mode":displayMode == .twoUpContinuous ? "two":displayMode == .singlePage ? "single":"flow",
                "top":(b.maxY-bounds.maxY)/max(b.height,1),"left":(bounds.minX-b.minX)/max(b.width,1),
                "back":!jumpStack.isEmpty || canGoBack,"forward":canGoForward,
                "returnLabel":jumpStack.last?.label ?? "","count":count]
    }
    func pushJumpOrigin(){
        guard document != nil, let p=currentPage else { return }
        let snap=state()
        let lbl="第 \(pageNo(p)) 页"
        if let last=jumpStack.last, (last.pos["num"] as? Int) == (snap["num"] as? Int),
           abs((scalar(last.pos["top"]) ?? 0) - (scalar(snap["top"]) ?? 0)) < 0.08 { return }
        jumpStack.append(JumpRecord(pos:snap,label:lbl))
        if jumpStack.count > 24 { jumpStack.removeFirst() }
    }
    private func isClozeTarget(_ a:PDFAnnotation)->Bool {
        guard let h=a as? SmoothHighlightAnnotation else { return false }
        return !h.isBox && h.colorIndex == clozeColor
    }
    func invalidateClozeRegions(){
        var dirty=CGRect.null
        for (p,a,_) in regions {
            if let h=a as? SmoothHighlightAnnotation, !h.isBox {
                dirty=dirty.union(dirtyViewRect(for:a,on:p))
            }
        }
        if !dirty.isNull { invalidateViewRect(dirty) }
        needsDisplay=true
    }
    func setAllClozeRevealed(_ reveal:Bool){
        guard clozeMode else { return }
        if reveal {
            for (_,a,uid) in regions {
                if isClozeTarget(a) {
                    revealedClozeIDs.insert(uid)
                }
            }
        } else {
            revealedClozeIDs.removeAll()
        }
        invalidateClozeRegions()
    }
    func toggleClozeReveal(_ id:String){
        if revealedClozeIDs.contains(id) { revealedClozeIDs.remove(id) }
        else { revealedClozeIDs.insert(id) }
        var dirty=CGRect.null
        for (p,a,uid) in regions where uid == id {
            dirty=dirty.union(dirtyViewRect(for:a,on:p))
        }
        if !dirty.isNull { invalidateViewRect(dirty) } else { needsDisplay=true }
    }
    func applyPaperTheme(_ theme:String){
        paperTheme=theme
        bubble.darkTheme=(theme == "dark")
        bubble.needsDisplay=true
        switch theme {
        case "sepia":
            selectionLayer.fillColor=NSColor(srgbRed:0.0,green:0.45,blue:0.92,alpha:0.22).cgColor
            backgroundColor=NSColor(calibratedRed:0.898,green:0.867,blue:0.796,alpha:1)
            if let cv=scroll?.contentView, let f=CIFilter(name:"CIColorMatrix") {
                cv.wantsLayer=true
                f.setDefaults()
                f.setValue(CIVector(x:0.965,y:0,z:0,w:0),forKey:"inputRVector")
                f.setValue(CIVector(x:0,y:0.940,z:0,w:0),forKey:"inputGVector")
                f.setValue(CIVector(x:0,y:0,z:0.875,w:0),forKey:"inputBVector")
                cv.contentFilters=[f]
            }
        case "dark":
            selectionLayer.fillColor=NSColor(srgbRed:0.26,green:0.58,blue:1.0,alpha:0.30).cgColor
            backgroundColor=NSColor(calibratedRed:0.078,green:0.078,blue:0.086,alpha:1)
            if let cv=scroll?.contentView,
               let inv=CIFilter(name:"CIColorInvert"),
               let hue=CIFilter(name:"CIHueAdjust"),
               let mat=CIFilter(name:"CIColorMatrix") {
                cv.wantsLayer=true
                inv.setDefaults()
                hue.setDefaults();hue.setValue( CGFloat.pi, forKey:kCIInputAngleKey)
                mat.setDefaults()
                mat.setValue(CIVector(x:0.90,y:0,z:0,w:0),forKey:"inputRVector")
                mat.setValue(CIVector(x:0,y:0.90,z:0,w:0),forKey:"inputGVector")
                mat.setValue(CIVector(x:0,y:0,z:0.90,w:0),forKey:"inputBVector")
                mat.setValue(CIVector(x:0.075,y:0.075,z:0.080,w:0),forKey:"inputBiasVector")
                cv.contentFilters=[inv,hue,mat]
            }
        default:
            selectionLayer.fillColor=NSColor(srgbRed:0.0,green:0.48,blue:1.0,alpha:0.22).cgColor
            backgroundColor=NSColor(calibratedRed:0.902,green:0.910,blue:0.925,alpha:1)
            scroll?.contentView.contentFilters=[]
        }
        needsDisplay=true
    }
    func tryJumpCitation(at pt:CGPoint, on page:PDFPage)->Bool {
        guard let doc=document, doc.pageCount >= 1,
              let raw=page.string, !raw.isEmpty else { return false }
        let ns=raw as NSString
        guard ns.length == page.numberOfCharacters else { return false }
        var idx=page.characterIndex(at:pt)
        if idx < 0 || idx >= ns.length {
            if let word=page.selectionForWord(at:pt), word.numberOfTextRanges(on:page) > 0 {
                idx=word.range(at:0,on:page).location
            }
        }
        guard idx >= 0 && idx < ns.length else { return false }
        let lo=max(0,idx-14), hi=min(ns.length,idx+15)
        let windowRange=NSRange(location:lo,length:hi-lo)
        let snippet=ns.substring(with:windowRange)
        guard let rx=try? NSRegularExpression(pattern:#"\[(\d{1,3})(?:\s*[,，–\-]\s*\d{1,3})*\]"#) else { return false }
        let localIdx=idx-lo
        var citeNum:String?
        for m in rx.matches(in:snippet,range:NSRange(location:0,length:(snippet as NSString).length)) {
            if localIdx >= max(0,m.range.location-1) && localIdx <= NSMaxRange(m.range) {
                let inside=(snippet as NSString).substring(with:m.range)
                if let numRx=try? NSRegularExpression(pattern:#"\d{1,3}"#) {
                    let nums=numRx.matches(in:inside,range:NSRange(location:0,length:(inside as NSString).length))
                    let rel=localIdx-m.range.location
                    if let hit=nums.min(by:{abs($0.range.location-rel) < abs($1.range.location-rel)}) {
                        citeNum=(inside as NSString).substring(with:hit.range)
                    }
                }
                if citeNum == nil, m.numberOfRanges > 1 {
                    citeNum=(snippet as NSString).substring(with:m.range(at:1))
                }
                break
            }
        }
        guard let numStr=citeNum else { return false }
        let curPageIdx=doc.index(for:page)
        let refPattern=#"(?:^|\n)\s*(?:\[\#(numStr)\]|(?<!\d)\#(numStr)\.)\s+\S"#
        guard let refRx=try? NSRegularExpression(pattern:refPattern) else { return false }
        let pageIndices=Array(stride(from:doc.pageCount-1,through:curPageIdx,by:-1))
        for pi in pageIndices {
            guard let rp=doc.page(at:pi), let rStr=rp.string, !rStr.isEmpty else { continue }
            let rNS=rStr as NSString
            guard rNS.length == rp.numberOfCharacters else { continue }
            let matches=refRx.matches(in:rStr,range:NSRange(location:0,length:rNS.length))
            guard let hit=matches.last else { continue }
            let trimRange=NSRange(location:hit.range.location,length:min(rNS.length-hit.range.location,48))
            guard let sel=rp.selection(for:trimRange) else { continue }
            let destBounds=sel.bounds(for:rp)
            if pi == curPageIdx && hypot(destBounds.midX-pt.x,destBounds.midY-pt.y) < 36 { continue }
            pushJumpOrigin()
            go(to:destBounds.insetBy(dx:-10,dy:-36),on:rp)
            let b=convert(destBounds,from:rp)
            move(CGPoint(x:b.midX,y:b.midY),to:CGPoint(x:bounds.midX,y:bounds.midY))
            flashTarget(convert(destBounds,from:rp))
            queue()
            return true
        }
        return false
    }
    func detectBoxCaption(on p:PDFPage, pageBox:CGRect)->String? {
        let pb=p.bounds(for:displayBox)
        let probe=CGRect(x:max(pb.minX,pageBox.minX-18),
                         y:max(pb.minY,pageBox.minY-52),
                         width:min(pb.width,pageBox.width+36),
                         height:min(pb.height,pageBox.height+86))
        guard let raw=p.selection(for:probe)?.string else { return nil }
        let pattern=#"^(?:Fig(?:ure)?\.?|Table|图|表)\s*[0-9A-Za-z.\-—–]+[^\n]*"#
        for line in raw.components(separatedBy:.newlines) {
            let trimmed=line.trimmingCharacters(in:.whitespacesAndNewlines)
            if trimmed.count >= 3,
               trimmed.range(of:pattern,options:[.regularExpression,.caseInsensitive]) != nil {
                return String(trimmed.prefix(140))
            }
        }
        return nil
    }
    func locate(_ pos:Dict){
        let n=pos["num"] as? Int ?? 1
        guard let p=document?.page(at:max(0,min(count-1,n-1))) else{return}
        if currentPage !== p {go(to:p)}
        layoutDocumentView()
        let b=convert(p.bounds(for:displayBox),from:p)
        let y=scalar(pos["top"]) ?? 0
        let x=scalar(pos["left"]) ?? 0
        move(CGPoint(x:b.minX+x*b.width,y:b.maxY-y*b.height),to:CGPoint(x:bounds.minX,y:bounds.maxY))
        syncSelectionLayer()
    }
    func selectedMark() -> Dict? {
        guard let selection=currentSelection,let quote=selectedText,!quote.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return nil}
        var parts:[Dict]=[]
        if let model=model {
            for (p,r) in model.parts {
                parts.append(["num":pageNo(p),"x":r.minX,"y":r.minY,"w":r.width,"h":r.height])
            }
        } else {
            for (p,r) in Self.normalizedParts(selection) {
                parts.append(["num":pageNo(p),"x":r.minX,"y":r.minY,"w":r.width,"h":r.height])
            }
        }
        guard let n=parts.first?["num"] as? Int else{return nil}
        return ["num":n,"quote":String(quote.prefix(2500)),"parts":parts,"label":"第 \(n) 页","geom":2]
    }
    // Merge fragmented same-line rects (e.g. LaTeX math superscripts/subscripts)
    // into smooth line bands without fusing distinct adjacent text lines.
    nonisolated static func mergeLineRects(_ rects:[CGRect])->[CGRect]{
        guard rects.count > 1 else { return rects }
        func isMathScript(_ aMinY:CGFloat,_ aMaxY:CGFloat,_ aW:CGFloat,_ bMinY:CGFloat,_ bMaxY:CGFloat,_ bW:CGFloat,_ gapX:CGFloat)->Bool{
            let aH=max(1,aMaxY-aMinY), bH=max(1,bMaxY-bMinY)
            let minH=min(aH,bH), maxH=max(aH,bH)
            let overlapY=min(aMaxY,bMaxY)-max(aMinY,bMinY)
            let unionH=max(aMaxY,bMaxY)-min(aMinY,bMinY)
            let smallW = aH <= bH ? aW : bW
            return minH <= maxH*0.78
                && unionH <= maxH*1.38
                && (overlapY > 0 || -overlapY <= max(2.0, minH*0.15))
                && (overlapY >= minH*0.25 || smallW <= maxH*2.5)
                && gapX <= maxH*1.15
                && abs((aMinY+aMaxY)*0.5 - (bMinY+bMaxY)*0.5) <= maxH*0.68
        }
        // Seed lines by largest area first so baseline runs establish core height
        // before small superscript/subscript glyph fragments attach.
        let seeded=rects.sorted {
            let a=$0.width*$0.height, b=$1.width*$1.height
            return abs(a-b) > 1 ? a > b : $0.minX < $1.minX
        }
        struct Line { var bounds:CGRect; var coreMinY:CGFloat; var coreMaxY:CGFloat }
        var lines:[Line]=[]
        for r in seeded {
            var bestIdx:Int?
            var bestScore:CGFloat = -1
            for (idx,line) in lines.enumerated() {
                let coreH=max(1,line.coreMaxY-line.coreMinY)
                let minH=min(coreH,r.height), maxH=max(coreH,r.height)
                let overlapY=min(line.coreMaxY,r.maxY)-max(line.coreMinY,r.minY)
                let gapX=max(0,max(r.minX-line.bounds.maxX,line.bounds.minX-r.maxX))
                if gapX > maxH*3.5 { continue }
                let sameBand = overlapY >= minH*0.38
                let isScript = isMathScript(line.coreMinY,line.coreMaxY,line.bounds.width,r.minY,r.maxY,r.width,gapX)
                if sameBand || isScript {
                    let score = overlapY - gapX*0.1
                    if score > bestScore { bestScore=score; bestIdx=idx }
                }
            }
            if let idx=bestIdx {
                var line=lines[idx]
                let prevW=line.bounds.width
                line.bounds=line.bounds.union(r)
                if r.width > prevW*0.45 && r.height >= (line.coreMaxY-line.coreMinY)*0.82 {
                    line.coreMinY=min(line.coreMinY,r.minY)
                    line.coreMaxY=max(line.coreMaxY,r.maxY)
                }
                lines[idx]=line
            } else {
                lines.append(Line(bounds:r,coreMinY:r.minY,coreMaxY:r.maxY))
            }
        }
        var merged=lines.map(\.bounds)
        var changed=true
        while changed && merged.count > 1 {
            changed=false
            outer: for i in 0..<merged.count {
                for j in (i+1)..<merged.count {
                    let a=merged[i], b=merged[j]
                    let minH=min(a.height,b.height), maxH=max(a.height,b.height)
                    let overlapY=min(a.maxY,b.maxY)-max(a.minY,b.minY)
                    let gapX=max(0,max(b.minX-a.maxX,a.minX-b.maxX))
                    if gapX > maxH*3.5 { continue }
                    let sameBand = overlapY >= minH*0.38
                    let isScript = isMathScript(a.minY,a.maxY,a.width,b.minY,b.maxY,b.width,gapX)
                    if sameBand || isScript {
                        merged[i]=a.union(b)
                        merged.remove(at:j)
                        changed=true
                        break outer
                    }
                }
            }
        }
        return merged.sorted {
            abs($0.midY - $1.midY) > 2 ? $0.midY > $1.midY : $0.minX < $1.minX
        }
    }
    // While dragging, only move a lightweight label. Commit a single page
    // coordinate on release so one Undo restores both position and page.
    private struct TextDrag {
        let id:String, annotation:PDFAnnotation, start:CGPoint, offset:CGPoint
        let originBox:CGRect, resizing:Bool
        var target:PDFPage, box:CGRect, moved=false
    }
    private var textDrag:TextDrag?
    var draggingText:Bool { textDrag != nil }
    private struct EditingBox {
        let id:String, page:PDFPage, annotation:PDFAnnotation
        var box:CGRect
        var dragStart:CGPoint?
        var dragOrigin:CGRect?
    }
    private var editingBox:EditingBox?
    var isEditingText:Bool { editingBox != nil }
    private lazy var inlineEditor:InlineTextBox = {
        let box=InlineTextBox(frame:.zero)
        box.isHidden=true
        box.onMove={ [weak self] ev, done in self?.moveInlineEdit(with:ev, finish:done) }
        box.onResize={ [weak self] axis, ev, done in self?.resizeInlineEdit(axis:axis, with:ev, finish:done) }
        box.onTextChange={ [weak self] in self?.autoGrowInlineEdit() }
        box.onCommit={ [weak self] in self?.commitInlineEdit() }
        addSubview(box,positioned:.above,relativeTo:nil)
        return box
    }()
    func editorContains(_ windowPoint:CGPoint)->Bool {
        guard isEditingText else{return false}
        return inlineEditor.frame.insetBy(dx:-10,dy:-10).contains(convert(windowPoint,from:nil))
    }
    func beginInlineEdit(id:String){
        commitInlineEdit()
        guard !concealed,let (page,a,_) = regions.last(where:{$0.2==id && $0.1.type=="FreeText" && symbolCenters[id]==nil}) else{return}
        bubble.isHidden=true;clearSelectionSilently()
        a.shouldDisplay=false
        editingBox=EditingBox(id:id,page:page,annotation:a,box:a.bounds)
        let viewFrame=convert(a.bounds,from:page)
        inlineEditor.frame=viewFrame
        inlineEditor.textView.font = .systemFont(ofSize:max(10,12*scaleFactor))
        inlineEditor.textView.string = a.contents ?? ""
        inlineEditor.isHidden=false
        inlineEditor.needsLayout=true
        inlineEditor.layoutSubtreeIfNeeded()
        window?.makeFirstResponder(inlineEditor.textView)
        let end=(inlineEditor.textView.string as NSString).length
        inlineEditor.textView.setSelectedRange(NSRange(location:end,length:0))
    }
    private func moveInlineEdit(with event:NSEvent, finish:Bool){
        guard var edit=editingBox else{return}
        draggingInline = !finish
        let pos=convert(event.locationInWindow,from:nil)
        let loc=convert(pos,to:edit.page)
        if edit.dragStart == nil {
            edit.dragStart=loc
            edit.dragOrigin=edit.box
        }
        guard let start=edit.dragStart, let orig=edit.dragOrigin else{return}
        let b=edit.page.bounds(for:displayBox)
        let nx=max(b.minX,min(orig.minX+(loc.x-start.x),b.maxX-edit.box.width))
        let ny=max(b.minY,min(orig.minY+(loc.y-start.y),b.maxY-edit.box.height))
        edit.box=CGRect(x:nx,y:ny,width:edit.box.width,height:edit.box.height)
        if finish { edit.dragStart=nil; edit.dragOrigin=nil }
        editingBox=edit
        inlineEditor.frame=convert(edit.box,from:edit.page)
        inlineEditor.needsLayout=true
        inlineEditor.layoutSubtreeIfNeeded()
        if finish { window?.makeFirstResponder(inlineEditor.textView) }
    }
    private func resizeInlineEdit(axis:ResizeAxis, with event:NSEvent, finish:Bool){
        guard var edit=editingBox else{return}
        draggingInline = !finish
        let pos=convert(event.locationInWindow,from:nil)
        let loc=convert(pos,to:edit.page)
        if edit.dragStart == nil {
            edit.dragStart=loc
            edit.dragOrigin=edit.box
        }
        guard let start=edit.dragStart, let orig=edit.dragOrigin else{return}
        let b=edit.page.bounds(for:displayBox)
        let dx=loc.x-start.x, dy=start.y-loc.y
        let w=(axis == .bottom) ? orig.width : min(b.width,520,max(64,orig.width+dx))
        let h=(axis == .right) ? orig.height : min(b.height,480,max(28,orig.height+dy))
        let topY=orig.maxY
        edit.box=CGRect(x:max(b.minX,min(orig.minX,b.maxX-w)),y:max(b.minY,min(topY-h,b.maxY-h)),width:w,height:h)
        if finish { edit.dragStart=nil; edit.dragOrigin=nil }
        editingBox=edit
        inlineEditor.frame=convert(edit.box,from:edit.page)
        inlineEditor.needsLayout=true
        inlineEditor.layoutSubtreeIfNeeded()
        if finish { window?.makeFirstResponder(inlineEditor.textView) }
    }
    private func autoGrowInlineEdit(){
        guard var edit=editingBox else{return}
        let text=inlineEditor.textView.string
        let font=NSFont.systemFont(ofSize:12)
        let limit=CGSize(width:max(1,edit.box.width-12),height:edit.page.bounds(for:displayBox).height)
        let needed=ceil((text as NSString).boundingRect(with:limit,options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font]).height)+18
        guard needed > edit.box.height + 1 else{return}
        let b=edit.page.bounds(for:displayBox)
        let h=min(b.height,480,needed)
        edit.box=CGRect(x:edit.box.minX,y:max(b.minY,edit.box.maxY-h),width:edit.box.width,height:h)
        editingBox=edit
        inlineEditor.frame=convert(edit.box,from:edit.page)
        inlineEditor.needsLayout=true
        inlineEditor.layoutSubtreeIfNeeded()
    }
    func cancelInlineEdit(){
        guard let edit=editingBox else{return}
        editingBox=nil;draggingInline=false
        inlineEditor.isHidden=true
        if window?.firstResponder === inlineEditor.textView { window?.makeFirstResponder(self) }
        edit.annotation.shouldDisplay=true
    }
    func commitInlineEdit(){
        guard let edit=editingBox else{return}
        editingBox=nil;draggingInline=false
        let text=inlineEditor.textView.string
        let w=edit.box.width, h=edit.box.height
        inlineEditor.isHidden=true
        if window?.firstResponder === inlineEditor.textView { window?.makeFirstResponder(self) }
        edit.annotation.shouldDisplay=true
        needsDisplay=true
        handle("commitText",["id":edit.id,"text":text,"pos":["x":edit.box.minX,"y":edit.box.maxY],"size":["w":w,"h":h]])
    }
    private lazy var dragLabel:NSTextField = {
        let label=NSTextField(wrappingLabelWithString:"")
        label.isSelectable=false;label.drawsBackground=true;label.textColor = .black
        label.backgroundColor=NSColor(calibratedRed:1,green:0.98,blue:0.88,alpha:0.76)
        label.wantsLayer=true;label.layer?.borderColor=NSColor(calibratedRed:0.73,green:0.62,blue:0.28,alpha:0.7).cgColor;label.layer?.borderWidth=1
        label.isHidden=true;addSubview(label);return label
    }()
    func startTextDrag(_ point:CGPoint)->Bool {
        guard !concealed,styleMode == "select",let p=page(for:point,nearest:false) else{return false}
        let loc=convert(point,to:p)
        guard let (_,a,id)=regions.last(where:{$0.0===p && $0.1.type=="FreeText" && $0.1.bounds.contains(loc)}) else{return false}
        let isSymbol=symbolCenters[id] != nil
        let viewRect=convert(a.bounds,from:p)
        let resizeZone=CGRect(x:viewRect.maxX-14,y:viewRect.minY,width:14,height:14)
        let resizing = !isSymbol && resizeZone.contains(point)
        let delta=CGPoint(x:loc.x-a.bounds.minX,y:loc.y-a.bounds.minY)
        textDrag=TextDrag(id:id,annotation:a,start:point,offset:delta,originBox:a.bounds,resizing:resizing,target:p,box:a.bounds)
        bubble.isHidden=true;clearSelectionSilently();return true
    }
    func updateTextDrag(_ point:CGPoint) {
        guard var drag=textDrag,let page=drag.resizing ? drag.target : page(for:point,nearest:true) else{return}
        if !drag.moved {
            guard hypot(point.x-drag.start.x,point.y-drag.start.y)>=4 else{return}
            drag.moved=true;drag.annotation.shouldDisplay=false
            dragLabel.stringValue=drag.annotation.contents ?? ""
            let symbol=symbolCenters[drag.id] != nil
            dragLabel.drawsBackground = !symbol;dragLabel.layer?.borderWidth = symbol ? 0:1
            dragLabel.textColor = symbol ? (drag.annotation.fontColor ?? .black) : .black
            let baseSize = symbol ? (drag.annotation.font?.pointSize ?? 16) : 12
            dragLabel.font = .systemFont(ofSize:baseSize*scaleFactor,weight:symbol ? .bold : .regular)
            dragLabel.isHidden=false
        }
        let loc=convert(point,to:page),b=page.bounds(for:displayBox)
        if drag.resizing {
            let startLoc=convert(drag.start,to:page)
            let w=min(b.width,520,max(64,drag.originBox.width+(loc.x-startLoc.x)))
            let h=min(b.height,480,max(28,drag.originBox.height+(startLoc.y-loc.y)))
            drag.box=CGRect(x:max(b.minX,min(drag.originBox.minX,b.maxX-w)),y:max(b.minY,min(drag.originBox.maxY-h,b.maxY-h)),width:w,height:h)
        } else {
            drag.target=page
            drag.box.origin.x=max(b.minX,min(loc.x-drag.offset.x,b.maxX-drag.box.width))
            drag.box.origin.y=max(b.minY,min(loc.y-drag.offset.y,b.maxY-drag.box.height))
        }
        dragLabel.frame=convert(drag.box,from:page);textDrag=drag
        (drag.resizing ? NSCursor.crosshair : NSCursor.closedHand).set()
    }
    func cancelTextDrag(){
        guard let drag=textDrag else{return}
        if drag.moved {drag.annotation.shouldDisplay=true;dragLabel.isHidden=true}
        textDrag=nil
    }
    func finishTextDrag(_ point:CGPoint){
        updateTextDrag(point)
        guard let drag=textDrag else{return}
        cancelTextDrag()
        if !drag.moved {handle("hit",["id":drag.id]);return}
        if drag.resizing {
            handle("resizeText",["id":drag.id,"w":drag.box.width,"h":drag.box.height])
            return
        }
        let num=pageNo(drag.target)
        let pos:Dict=["num":num,"label":"第 \(num) 页","pagePoint":true,
                      "frame":["x":symbolCenters[drag.id] == nil ? drag.box.minX:drag.box.midX,"y":symbolCenters[drag.id] == nil ? drag.box.maxY:drag.box.midY]]
        handle("moveText",["id":drag.id,"position":pos])
    }
    func beginBoxSelection(at pos:CGPoint)->Bool {
        guard let page=page(for:pos,nearest:false) else{return false}
        bubble.isHidden=true
        clearSelectionSilently()
        ensureOverlayLayerOrder()
        startBox=pos;boxPage=page;boxPageRect=nil
        CATransaction.begin();CATransaction.setDisableActions(true)
        boxLayer.path=nil
        CATransaction.commit()
        return true
    }
    private static func smoothInkPath(_ pts:[CGPoint])->NSBezierPath {
        let path=NSBezierPath()
        guard let first=pts.first else { return path }
        path.move(to:first)
        if pts.count == 1 {
            path.line(to:CGPoint(x:first.x+0.1,y:first.y))
            return path
        }
        if pts.count == 2 {
            path.line(to:pts[1])
            return path
        }
        var p0=first
        for i in 1..<(pts.count-1) {
            let c=pts[i]
            let mid=CGPoint(x:(c.x+pts[i+1].x)*0.5,y:(c.y+pts[i+1].y)*0.5)
            let cp1=CGPoint(x:p0.x+(c.x-p0.x)*(2.0/3.0),y:p0.y+(c.y-p0.y)*(2.0/3.0))
            let cp2=CGPoint(x:mid.x+(c.x-mid.x)*(2.0/3.0),y:mid.y+(c.y-mid.y)*(2.0/3.0))
            path.curve(to:mid,controlPoint1:cp1,controlPoint2:cp2)
            p0=mid
        }
        if let last=pts.last { path.line(to:last) }
        return path
    }
    private var trailPoints=[CGPoint]()
    override func mouseDown(with event:NSEvent){
        let pos=convert(event.locationInWindow,from:nil)
        if let page=page(for:pos,nearest:false){
            let point=convert(pos,to:page)
            if styleMode=="textbox" {
                let n=pageNo(page)
                handle("placeText",["num":n,"label":"第 \(n) 页","frame":["x":point.x,"y":point.y],"pagePoint":true]);return
            }
            if styleMode.hasPrefix("symbol-") {
                let n=pageNo(page)
                handle("placeSymbol",["position":["num":n,"label":"第 \(n) 页","frame":["x":point.x,"y":point.y],"pagePoint":true],
                       "symbol":activeSymbol]);return
            }
            if styleMode=="ink" {
                inkPage=page;inkPoints=[point];trailPoints=[pos];inkToken=UUID().uuidString
                trail.reset();trail.color=inkColors[penColor].withAlphaComponent(penAlpha);trail.stroke.lineWidth=penWidth*scaleFactor
                trail.stroke.move(to:pos);trail.stroke.line(to:CGPoint(x:pos.x+0.1,y:pos.y));trail.needsDisplay=true;return
            }
            if styleMode=="box" {
                _ = beginBoxSelection(at:pos);return
            }
            if styleMode=="erase" {erasing=true;rubberCursor.set();erasePoint(pos,"start");return}
            if beginMarkedSelection(pos,clicks:event.clickCount){return}
            if styleMode=="select", page.annotations.contains(where:{$0.type=="Link" && $0.bounds.contains(point) && ($0.destination != nil || $0.action is PDFActionGoTo)}) {
                pushJumpOrigin()
            }
            if model != nil {
                let wasEmitted=selectionEmitted
                clearSelectionSilently()
                if wasEmitted { handle("cancel") }
            }
        }
        super.mouseDown(with:event)
    }
    func box(_ pos:CGPoint)->CGRect {
        guard let start=startBox,let page=boxPage else{return .zero}
        let rect=CGRect(x:min(start.x,pos.x),y:min(start.y,pos.y),width:abs(start.x-pos.x),height:abs(start.y-pos.y))
        return rect.intersection(convert(page.bounds(for:displayBox),from:page))
    }
    override func mouseDragged(with e:NSEvent){
        let pos=convert(e.locationInWindow,from:nil)
        if erasing {rubberCursor.set();erasePoint(pos,"move");return}
        if selectingMark {dragMarked(pos,finish:false,event:e);return}
        if styleMode=="ink", let page=inkPage {
            let point=convert(pos,to:page)
            if let prev=inkPoints.last, hypot(point.x-prev.x,point.y-prev.y) < 0.42/max(scaleFactor,0.5) { return }
            inkPoints.append(point)
            let prevPos=trailPoints.last ?? pos
            let prev2Pos=trailPoints.count >= 2 ? trailPoints[trailPoints.count-2] : prevPos
            trailPoints.append(pos)
            let lw=trail.stroke.lineWidth
            trail.stroke.removeAllPoints()
            trail.stroke.append(Self.smoothInkPath(trailPoints))
            trail.stroke.lineWidth=lw
            let pad=max(4,penWidth*scaleFactor)+4
            let minX=min(prev2Pos.x,prevPos.x,pos.x), maxX=max(prev2Pos.x,prevPos.x,pos.x)
            let minY=min(prev2Pos.y,prevPos.y,pos.y), maxY=max(prev2Pos.y,prevPos.y,pos.y)
            trail.setNeedsDisplay(CGRect(x:minX,y:minY,width:maxX-minX,height:maxY-minY).insetBy(dx:-pad,dy:-pad))
            return
        }
        guard startBox != nil else {super.mouseDragged(with:e);return}
        ensureOverlayLayerOrder()
        let r=box(convert(e.locationInWindow,from:nil))
        CATransaction.begin();CATransaction.setDisableActions(true)
        boxLayer.path = r.isEmpty ? nil : CGPath(roundedRect:r,cornerWidth:3,cornerHeight:3,transform:nil)
        CATransaction.commit()
    }
    override func mouseUp(with e:NSEvent){
        let pos=convert(e.locationInWindow,from:nil)
        if erasing {erasePoint(pos,"move");erasing=false;lastErasePoint=nil;handle("eraseEnd");return}
        if selectingMark {dragMarked(pos,finish:true,event:e);return}
        if styleMode=="ink", let page=inkPage {
            let point=convert(pos,to:page)
            if inkPoints.count == 1 || (inkPoints.last.map { hypot(point.x-$0.x,point.y-$0.y) >= 0.05 } ?? true) {
                inkPoints.append(point)
                trailPoints.append(pos)
            }
            let pts=inkPoints.map { ["x":$0.x,"y":$0.y] as Dict }
            inkPage=nil;inkPoints=[]
            let smoothed=Self.smoothInkPath(trailPoints);trailPoints=[]
            let preview=InkPreview(frame:bounds);preview.color=trail.color;preview.stroke.append(smoothed);preview.stroke.lineWidth=trail.stroke.lineWidth
            let token=inkToken;addSubview(preview);inkPreviews[token]=preview;trail.reset()
            DispatchQueue.main.asyncAfter(deadline:.now()+1){[weak self] in self?.inkPreviews.removeValue(forKey:token)?.removeFromSuperview()}
            guard pts.count > 1 else{return}
            let n=pageNo(page)
            handle("placeInk",["position":["num":n,"label":"第 \(n) 页","id":inkToken,"pagePoint":true],
                   "stroke":pts]);return
        }
        guard let p=boxPage,startBox != nil else{super.mouseUp(with:e);return}
        let r=box(convert(e.locationInWindow,from:nil))
        startBox=nil;boxPage=nil
        guard r.width>3 && r.height>3 else{boxPageRect=nil;boxLayer.path=nil;return}
        boxPageRect=(p,convert(r,to:p))
        syncBoxLayer()
        let b=convert(p.bounds(for:displayBox),from:p)
        let a:Dict=["x":(r.minX-b.minX)/b.width,"y":(b.maxY-r.maxY)/b.height,"w":r.width/b.width,"h":r.height/b.height]
        let n=pageNo(p)
        let quote=detectBoxCaption(on:p,pageBox:convert(r,to:p)) ?? "框选区域"
        handle("selection",["num":n,"label":"第 \(n) 页","quote":quote,"box":a])
    }
    func onPage(_ box:Dict,_ p:PDFPage)->CGRect{
        let b=convert(p.bounds(for:displayBox),from:p)
        let h=(scalar(box["h"]) ?? 0)*b.height
        let rect=CGRect(x:b.minX+(scalar(box["x"]) ?? 0)*b.width,y:b.maxY-(scalar(box["y"]) ?? 0)*b.height-h,width:(scalar(box["w"]) ?? 0)*b.width,height:h)
        return convert(rect,to:p)
    }
    func cropPageBox(_ m:Dict) throws -> Data {
        let num=max(1,min(count,m["num"] as? Int ?? 1))
        guard let p=document?.page(at:num-1),let box=m["box"] as? Dict else { throw fail("框选参数无效") }
        var hidden:[PDFAnnotation]=[]
        for (pg,a,_) in regions where pg===p && a.shouldDisplay {
            a.shouldDisplay=false
            hidden.append(a)
        }
        defer { for a in hidden { a.shouldDisplay = !concealed } }
        return try renderPDFBox(box, on: p, displayBox: displayBox).png
    }
    private let inkColors=[
        NSColor(srgbRed:0.97,green:0.82,blue:0.22,alpha:1),
        NSColor(srgbRed:0.26,green:0.79,blue:0.47,alpha:1),
        NSColor(srgbRed:0.32,green:0.66,blue:0.97,alpha:1),
        NSColor(srgbRed:0.96,green:0.47,blue:0.66,alpha:1),
        NSColor(srgbRed:0.95,green:0.24,blue:0.24,alpha:1),
        NSColor(srgbRed:0.97,green:0.58,blue:0.18,alpha:1),
        NSColor(srgbRed:0.64,green:0.47,blue:0.96,alpha:1),
        NSColor(srgbRed:0.22,green:0.78,blue:0.74,alpha:1)
    ]
    private let inkColorNames=["黄色","绿色","蓝色","粉色","红色","橙色","紫色","青色"]
    private var inkButtons=[NSButton]()
    private func updateInk(_ selected:Int){
        guard selected != lastBubbleColor || clozeColor != lastBubbleClozeColor else { return }
        lastBubbleColor = selected
        lastBubbleClozeColor = clozeColor
        for (i,button) in inkButtons.enumerated(){
            let ink=inkColors[i].blended(withFraction:0.26,of:.white) ?? inkColors[i]
            let isCloze = (i == clozeColor)
            let name = inkColorNames[i] + (isCloze ? "高亮（遮挡专用）" : "高亮")
            button.toolTip = name
            button.setAccessibilityLabel(name)
            button.image=NSImage(size:NSSize(width:22,height:22),flipped:false){_ in
                if isCloze {
                    let ring=NSBezierPath(ovalIn:NSRect(x:1.0,y:1.0,width:20.0,height:20.0))
                    let pattern:[CGFloat]=[2.4,1.8]
                    ring.setLineDash(pattern,count:2,phase:0)
                    ring.lineWidth=1.2
                    NSColor(calibratedRed:0.0,green:0.44,blue:0.89,alpha:0.85).setStroke()
                    ring.stroke()
                }
                let disc=NSBezierPath(ovalIn:NSRect(x:3.0,y:3.0,width:16,height:16))
                ink.setFill();disc.fill();NSColor.black.withAlphaComponent(0.14).setStroke();disc.lineWidth=0.8;disc.stroke()
                if selected==i {
                    let check=NSBezierPath();check.move(to:NSPoint(x:7,y:11));check.line(to:NSPoint(x:10,y:8));check.line(to:NSPoint(x:15,y:14))
                    check.lineWidth=1.7;check.lineCapStyle = .round;check.lineJoinStyle = .round
                    NSColor(white:0.12,alpha:1).setStroke();check.stroke()
                }
                return true
            }
        }
    }
    lazy var bubble:BubbleStackView = {
        let bar=BubbleStackView();bar.orientation = .horizontal;bar.spacing=2
        bar.edgeInsets=NSEdgeInsets(top:9,left:8,bottom:9,right:8)
        bar.wantsLayer=true
        let sh=NSShadow();sh.shadowColor=NSColor.black.withAlphaComponent(0.16);sh.shadowOffset=NSSize(width:0,height:-3);sh.shadowBlurRadius=14
        bar.shadow=sh
        let symbols:[String:String]=["highlight":"highlighter","underline":"underline","strike":"strikethrough","note":"square.and.pencil","tag":"tag","textbox":"character.textbox"]
        for (key,title) in [("highlight","高亮"),("underline","下划线"),("strike","删除线"),("note","批注"),("tag","标签"),("textbox","文本框")] {
            let button=NSButton(title:title,target:self,action:#selector(pick(_:)))
            button.isBordered=false;button.wantsLayer=true;button.layer?.cornerRadius=6
            button.identifier=NSUserInterfaceItemIdentifier(key)
            button.toolTip=title;button.setAccessibilityLabel(title)
            if let sf=symbols[key], let img=NSImage(systemSymbolName:sf,accessibilityDescription:title) {
                button.image=img.withSymbolConfiguration(.init(pointSize:11.5,weight:.medium))
                button.imagePosition = .imageLeading
            }
            button.font=NSFont.systemFont(ofSize:12.5,weight:.semibold)
            button.contentTintColor=NSColor(calibratedRed:0.114,green:0.114,blue:0.122,alpha:1)
            button.heightAnchor.constraint(equalToConstant:26).isActive=true
            bar.addArrangedSubview(button)
            if key=="highlight" {
                for (i,name) in ["黄色","绿色","蓝色","粉色","红色","橙色","紫色","青色"].enumerated(){
                    let swatch=NSButton(title:"",target:self,action:#selector(pickInk(_:)))
                    swatch.tag=i;swatch.isBordered=false;swatch.imagePosition = .imageOnly
                    swatch.toolTip=name+"高亮";swatch.setAccessibilityLabel(name+"高亮")
                    swatch.widthAnchor.constraint(equalToConstant:24).isActive=true
                    swatch.heightAnchor.constraint(equalToConstant:26).isActive=true
                    inkButtons.append(swatch);bar.addArrangedSubview(swatch)
                }
                bar.setCustomSpacing(6,after:inkButtons.last!)
            }
        }
        bar.wantsLayer=true
        bar.layer?.zPosition=50
        bar.isHidden=true;addSubview(bar);return bar
    }()
    @objc private func pick(_ b:NSButton){handle("pick",["action":b.identifier!.rawValue])}
    @objc private func pickInk(_ b:NSButton){handle("pick",["action":"highlight","color":b.tag])}
    func showMenu(_ selection:Dict,color:Int=0){
        _=bubble;updateInk(color)
        bubble.darkTheme=(paperTheme == "dark")
        let tint = bubble.darkTheme ? NSColor(calibratedRed:0.96,green:0.96,blue:0.97,alpha:1)
                                    : NSColor(calibratedRed:0.114,green:0.114,blue:0.122,alpha:1)
        for sub in bubble.arrangedSubviews {
            if let btn=sub as? NSButton, btn.identifier != nil { btn.contentTintColor=tint }
        }
        let parts=selection["parts"] as? [Dict] ?? [selection]
        var hits=[CGRect]()
        for part in parts {
            guard let i=part["num"] as? Int,let p=document?.page(at:i-1),let r=rect(part,p) else{continue}
            let hit=convert(r,from:p).intersection(bounds)
            if !hit.isEmpty { hits.append(hit) }
        }
        guard !hits.isEmpty else { return }
        let topHit=hits.max(by:{$0.maxY < $1.maxY})!
        let bottomHit=hits.min(by:{$0.minY < $1.minY})!
        let size=bubble.fittingSize
        let anchorHit:CGRect
        let y:CGFloat
        let caretTop:Bool
        if topHit.maxY+size.height+8 < bounds.height {
            anchorHit=topHit
            y=topHit.maxY+4
            caretTop=false
        } else if bottomHit.minY-size.height-4 >= 4 {
            anchorHit=bottomHit
            y=bottomHit.minY-size.height-4
            caretTop=true
        } else {
            anchorHit=bottomHit
            y=max(4,min(bounds.height-size.height-4,bottomHit.minY-size.height-4))
            caretTop=true
        }
        let x=max(4,min(bounds.width-size.width-4,anchorHit.midX-size.width/2))
        bubble.caretX=anchorHit.midX-x
        bubble.caretOnTop=caretTop
        bubble.frame=CGRect(origin:CGPoint(x:x,y:y),size:size)
        bubble.needsDisplay=true
        bubble.isHidden=false
    }
    func rect(_ part:Dict,_ p:PDFPage)->CGRect? {
        if let box=part["box"] as? Dict {return onPage(box,p)}
        guard let x=scalar(part["x"]),let y=scalar(part["y"]),let w=scalar(part["w"]),let h=scalar(part["h"]) else{return nil}
        return CGRect(x:x,y:y,width:w,height:h)
    }
    // Keep notes independent for undo and erasing. Subtract newer paint only
    // from the visible geometry, never from the stored text or page coordinates.
    func subtract(_ cut:CGRect,from r:CGRect)->[CGRect]{
        let i=r.intersection(cut);if i.isEmpty{return [r]}
        return [CGRect(x:r.minX,y:r.minY,width:r.width,height:i.minY-r.minY),
                CGRect(x:r.minX,y:i.maxY,width:r.width,height:r.maxY-i.maxY),
                CGRect(x:r.minX,y:i.minY,width:i.minX-r.minX,height:i.height),
                CGRect(x:i.maxX,y:i.minY,width:r.maxX-i.maxX,height:i.height)].filter{$0.width>0.01 && $0.height>0.01}
    }
    func attach(_ p:PDFPage,_ a:PDFAnnotation,_ id:String){
        a.shouldDisplay = !concealed;a.shouldPrint=true;p.addAnnotation(a);regions.append((p,a,id))
    }
    private func dirtyViewRect(for a:PDFAnnotation,on p:PDFPage)->CGRect {
        convert(a.bounds,from:p).insetBy(dx:-8,dy:-8)
    }
    private func invalidateViewRect(_ dirty:CGRect){
        guard !dirty.isNull,!dirty.isEmpty else{return}
        setNeedsDisplay(dirty)
        if let dv=documentView { dv.setNeedsDisplay(dv.convert(dirty,from:self)) }
    }
    func render(_ notes:[Dict],append:Bool=false,extraDirty:CGRect = .null){
        var dirty=extraDirty
        if !append {selectingMark=false;markStart=nil;span=nil;boxPageRect=nil;boxLayer.path=nil;symbolCenters.removeAll();cancelTextDrag();for (p,a,_) in regions{p.removeAnnotation(a)};regions=[]}
        let colors=inkColors
        var legacyRows=[Int:VisualRows]()
        for n in notes.reversed() {
            guard n["style"] as? String != "none",let uid=n["id"] as? String else {continue}
            // Appending the same note id again is an idempotent replacement:
            // drop its previous annotations first, then add the full new set
            // so multi-part notes never clip or duplicate their own siblings.
            if append {
                for j in self.regions.indices.reversed() {
                    let (page,old,oldID)=self.regions[j]
                    guard oldID == uid else {continue}
                    dirty=dirty.union(self.dirtyViewRect(for:old,on:page))
                    page.removeAnnotation(old)
                    self.regions.remove(at:j)
                }
            }
            let rawParts=n["parts"] as? [Dict] ?? [n]
            let style=n["style"] as? String ?? "highlight"
            let isTextMarkup = style != "ink" && style != "symbol" && !(n["symbol"]==nil && n["frame"] is Dict && n["text"] is String)
            if isTextMarkup {
                var byPage:[Int:[CGRect]]=[:]
                var pageOrder:[Int]=[]
                var boxItems:[(PDFPage,CGRect)]=[]
                for r in rawParts {
                    guard let i=r["num"] as? Int,i>0,i<=count,let p=document?.page(at:i-1),let area=rect(r,p),!area.isEmpty else{continue}
                    if r["box"] != nil {
                        boxItems.append((p,area))
                    } else {
                        if byPage[i] == nil { pageOrder.append(i) }
                        byPage[i,default:[]].append(area)
                    }
                }
                let kind:PDFAnnotationSubtype=style=="underline" ? .underline : style=="strike" ? .strikeOut : .highlight
                let colorIdx=max(0,min(colors.count-1,n["color"] as? Int ?? 0))
                let color=colors[colorIdx]
                let geomFinal = (n["geom"] as? Int ?? 0) >= 2
                let applyMarkup:(PDFPage,CGRect,Bool)->Void = { p, rawArea, isBox in
                    let area=rawArea
                    if kind == .highlight {
                        // `area` is already the shared band geometry: for new notes
                        // (geom >= 2) it is stored final, for legacy notes it was
                        // normalised above. Never inset a second time here.
                        for j in self.regions.indices.reversed() {
                            let (page,old,oldID)=self.regions[j]
                            guard oldID != uid, page===p, old.type=="Highlight" else{continue}
                            let overlap=old.bounds.intersection(area)
                            guard overlap.width>0.01, overlap.height>0.01 else{continue}
                            if append { dirty=dirty.union(self.dirtyViewRect(for:old,on:page)) }
                            let oldSmooth=old as? SmoothHighlightAnnotation
                            let oldIsBox=oldSmooth?.isBox ?? false
                            let oldColorIdx=oldSmooth?.colorIndex ?? 0
                            let pieces=self.subtract(area,from:old.bounds)
                            p.removeAnnotation(old);self.regions.remove(at:j)
                            for piece in pieces {
                                let fragment=SmoothHighlightAnnotation(bounds:piece,uid:oldID,isBox:oldIsBox,colorIndex:oldColorIdx,owner:self)
                                fragment.color=old.color;self.attach(p,fragment,oldID)
                                if append { dirty=dirty.union(self.dirtyViewRect(for:fragment,on:p)) }
                            }
                        }
                    }
                    let a:PDFAnnotation = kind == .highlight
                        ? SmoothHighlightAnnotation(bounds:area,uid:uid,isBox:isBox,colorIndex:colorIdx,owner:self)
                        : PDFAnnotation(bounds:area,forType:kind,withProperties:nil)
                    a.color=color.withAlphaComponent(kind == .highlight ? (isBox ? 0.28 : 0.38) : 0.92)
                    self.attach(p,a,uid)
                    if append { dirty=dirty.union(self.dirtyViewRect(for:a,on:p)) }
                }
                for num in pageOrder {
                    guard let p=document?.page(at:num-1) else{continue}
                    let raw=byPage[num] ?? []
                    let areas:[CGRect]
                    if geomFinal {
                        areas=raw
                    } else {
                        let rows:VisualRows
                        if let cached=legacyRows[num] {
                            rows=cached
                        } else {
                            rows=VisualRows(p)
                            legacyRows[num]=rows
                        }
                        let merged=Self.mergeLineRects(raw)
                        if rows.isUsable {
                            var snapped=[CGRect]()
                            var allMatched=true
                            for r in merged {
                                if let band=rows.snapBand(for:r) { snapped.append(band) }
                                else { allMatched=false; break }
                            }
                            areas=allMatched ? snapped : bandRects(merged)
                        } else {
                            areas=bandRects(merged)
                        }
                    }
                    for area in areas { applyMarkup(p,area,false) }
                }
                for (p,area) in boxItems { applyMarkup(p,area,true) }
                continue
            }
            for r in rawParts {
                guard let i=r["num"] as? Int,i>0,i<=count,let p=document?.page(at:i-1) else{continue}
                if n["style"] as? String == "ink", let raw=n["stroke"] as? [Dict], raw.count > 1 {
                    let pts=raw.map { CGPoint(x:scalar($0["x"]) ?? 0, y:scalar($0["y"]) ?? 0) }
                    let path=Self.smoothInkPath(pts)
                    let lw=max(1,min(20,scalar(n["width"]) ?? 2))
                    let alpha=max(0.15,min(1,scalar(n["alpha"]) ?? 0.9))
                    let bounds=path.bounds.insetBy(dx:-max(2,lw),dy:-max(2,lw))
                    var transform=AffineTransform();transform.translate(x:-bounds.minX,y:-bounds.minY)
                    path.transform(using:transform)
                    let a=PDFAnnotation(bounds:bounds,forType:.ink,withProperties:nil)
                    inkPreviews.removeValue(forKey:uid)?.removeFromSuperview()
                    a.add(path)
                    a.color=colors[max(0,min(colors.count-1,n["color"] as? Int ?? 0))].withAlphaComponent(alpha)
                    let border=PDFBorder();border.lineWidth=lw;a.border=border
                    attach(p,a,uid)
                    if append { dirty=dirty.union(dirtyViewRect(for:a,on:p)) }
                    continue
                }
                if n["symbol"]==nil,let f=n["frame"] as? Dict,let text=n["text"] as? String {
                    let b=p.bounds(for:displayBox),font=NSFont.systemFont(ofSize:12)
                    let pt=n["pagePoint"] as? Bool == true ? CGPoint(x:scalar(f["x"]) ?? b.minX,y:scalar(f["y"]) ?? b.maxY):onPage(f,p).origin
                    let measured=ceil((text as NSString).size(withAttributes:[.font:font]).width)+16
                    let width=min(b.width,520,max(64,scalar(f["w"]) ?? (text.isEmpty ? 96:min(210,max(64,measured)))))
                    let limit=CGSize(width:max(1,width-12),height:b.height)
                    let measuredHeight=ceil((text as NSString).boundingRect(with:limit,options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font]).height)+12
                    let height=min(b.height,480,max(scalar(f["h"]) ?? 28,measuredHeight))
                    let frame=CGRect(x:max(b.minX,min(pt.x,b.maxX-width)),y:max(b.minY,min(pt.y-height,b.maxY-height)),width:width,height:height)
                    let a=PDFAnnotation(bounds:frame,forType:.freeText,withProperties:nil)
                    a.contents=text;a.font=font;a.fontColor = .black;a.color=NSColor(calibratedRed:1,green:0.98,blue:0.88,alpha:0.58)
                    let border=PDFBorder();border.lineWidth=0;a.border=border
                    attach(p,a,uid)
                    if append { dirty=dirty.union(dirtyViewRect(for:a,on:p)) }
                    continue
                }
                if n["style"] as? String == "symbol", let symbol=n["symbol"] as? String {
                    let b=p.bounds(for:displayBox), f=n["frame"] as? Dict
                    let x=scalar(f?["x"]) ?? b.midX, y=scalar(f?["y"]) ?? b.midY
                    let pt=CGPoint(x:x,y:y);symbolCenters[uid]=pt
                    let displayStr = symbol == "？" ? "?" : symbol
                    let fontSize = max(10,min(48,scalar(n["symbolSize"]) ?? 16))
                    let fallbackIdx = symbol == "★" ? 0 : 4
                    let colorIdx = max(0,min(symbolColors.count-1,(n["symbolColor"] as? Int) ?? fallbackIdx))
                    let a=PDFAnnotation(bounds:CGRect(x:x,y:y,width:24,height:24),forType:.freeText,withProperties:nil)
                    a.contents=displayStr;adjustSymbol(a,p,pt,fontSize:fontSize,displayStr:displayStr)
                    a.fontColor=symbolColors[colorIdx]
                    a.color = .clear
                    let border=PDFBorder();border.lineWidth=0;a.border=border
                    attach(p,a,uid)
                    if append { dirty=dirty.union(dirtyViewRect(for:a,on:p)) }
                    continue
                }
            }
        }
        if append && !dirty.isNull {
            invalidateViewRect(dirty)
        } else {
            needsDisplay=true
        }
    }
    func locations(_ id:String?=nil)->[String:[CGFloat]] {
        var result=[String:[CGFloat]]()
        for (p,a,uid) in regions.reversed() {
            if let id=id,uid != id {continue}
            let page=convert(p.bounds(for:displayBox),from:p), r=convert(a.bounds,from:p)
            let loc=[CGFloat(pageNo(p)),(page.maxY-r.maxY)/scaleFactor,(r.minX-page.minX)/scaleFactor]
            if let old=result[uid], !loc.lexicographicallyPrecedes(old){continue}
            result[uid]=loc
            if id != nil {break}
        }
        return result
    }
    func command(_ m:Dict)throws -> Any {
        let op=m["op"] as? String ?? ""
        if op=="open" {
            closeDoc()
            let id=m["id"] as? String ?? ""
            let url=try source(id)
            guard let file=PDFDocument(url:url),file.pageCount>0,!file.isLocked else{throw fail("PDF 无法打开")}
            docID=id;styleMode="select";place(m)
            let pos=m["pos"] as? Dict ?? [:]
            isHidden=false;document=file;minScaleFactor=0.2;maxScaleFactor=32
            setMode(pos["mode"] as? String ?? "flow")
            if let scale=scalar(pos["scale"]) {scaleFactor=scale}
            fit(pos["fit"] as? String ?? "width")
            if let c=m["clozeColor"] as? Int, (0..<inkColors.count).contains(c) { clozeColor=c }
            locate(pos);render(m["notes"] as? [Dict] ?? [])
            applyPaperTheme(m["theme"] as? String ?? paperTheme)
            observe()
            configureScrollBars()
            ensureOverlayLayerOrder()
            var s=state();s["outline"]=outline(file.outlineRoot);s["locations"]=locations();return s
        }
        guard document != nil,m["id"] as? String == docID else{return false}
        let value=m["value"] as? String ?? ""
        if !["zoom","liveZoom","menu","style","clear","state","editText","paint","inkDelta","focus","cropBox","theme","cloze","clozeAll","clozeColor"].contains(op){commitInlineEdit();endPreview()}
        switch op{
        case "cropBox":return try cropPageBox(m)
        case "theme":applyPaperTheme(value.isEmpty ? "light" : value);return true
        case "cloze":
            if let c=m["color"] as? Int, (0..<inkColors.count).contains(c) { clozeColor=c }
            clozeMode=m["enabled"] as? Bool ?? false
            revealedClozeIDs.removeAll()
            if clozeMode { bubble.isHidden=true; clearSelectionSilently() }
            invalidateClozeRegions()
            return true
        case "clozeColor":
            if let c=m["color"] as? Int, (0..<inkColors.count).contains(c) {
                clozeColor=c
                revealedClozeIDs.removeAll()
                invalidateClozeRegions()
            }
            return true
        case "clozeAll":
            setAllClozeRevealed(m["reveal"] as? Bool ?? false)
            return true
        case "focus":
            if !isHidden, !isEditingText { window?.makeFirstResponder(self) }
            return true
        case "navKey":
            if let code=m["keyCode"] as? Int {
                let shift = (m["shift"] as? Bool == true) ? NSEvent.ModifierFlags.shift : []
                _ = handleNavigationKey(UInt16(code), mods: shift)
            }
            return state()
        case "editText":if let noteID=m["noteID"] as? String {beginInlineEdit(id:noteID)};return true
        case "menu":
            if let c=m["clozeColor"] as? Int, (0..<inkColors.count).contains(c) { clozeColor=c }
            if m["show"] as? Bool==true,let data=m["selection"] as? Dict {showMenu(data,color:m["color"] as? Int ?? 0)}else{bubble.isHidden=true}
            return true
        case "append":
            var extraDirty=CGRect.null
            if let replaceID=m["replace"] as? String,!replaceID.isEmpty {
                regions.removeAll { p,a,id in
                    guard id == replaceID else { return false }
                    extraDirty=extraDirty.union(dirtyViewRect(for:a,on:p))
                    p.removeAnnotation(a)
                    return true
                }
            }
            // Clear the live selection first (overlay, model, bubble) so the
            // commit is atomic and no stale ghost can outlive the new note.
            if m["clear"] as? Bool == true {
                bubble.isHidden=true;boxPageRect=nil;boxLayer.path=nil;clearSelectionSilently()
            }
            if let note=m["note"] as? Dict {
                render([note],append:true,extraDirty:extraDirty)
                return ["locations":locations(note["id"] as? String)]
            } else if !extraDirty.isNull {
                invalidateViewRect(extraDirty)
            }
            return true
        case "liveZoom":commitInlineEdit();previewZoom(scalar(m["scale"]) ?? 1,at:CGPoint(x:bounds.midX,y:bounds.midY));return true
        case "conceal":
            concealed=m["hidden"] as? Bool ?? false
            for (_,a,_) in regions {a.shouldDisplay = !concealed}
            needsDisplay=true;return true
        case "hide":
            isHidden=m["hide"] as? Bool ?? false
            syncSelectionLayer()
        case "close":closeDoc();return true
        case "geometry":place(m)
        case "fit":fit(value)
        case "mode":let p=state();setMode(value);fit(fitMode);locate(p)
        case "style":
            commitInlineEdit()
            if value != styleMode {
                cancelGesture()
                clearSelectionSilently()
            }
            styleMode=value
            penColor=min(7,max(0,m["color"] as? Int ?? penColor))
            if let pw=scalar(m["penWidth"]) { penWidth=max(1,min(20,pw)) }
            if let pa=scalar(m["penAlpha"]) { penAlpha=max(0.15,min(1,pa)) }
            if let es=scalar(m["eraserSize"]) { eraserSize=max(6,min(40,es)) }
            if let sym=m["symbol"] as? String, !sym.isEmpty { activeSymbol=sym }
            window?.invalidateCursorRects(for:self)
            if let window=window { refreshCursor(window.mouseLocationOutsideOfEventStream) }
            return true
        case "inkDelta":
            let gone=Set(m["remove"] as? [String] ?? [])
            regions.removeAll { p,a,id in if gone.contains(id) {p.removeAnnotation(a);return true};return false }
            render(m["notes"] as? [Dict] ?? [],append:true);return true
        case "zoom":endPreview(commit:false);zoom(scalar(m["scale"]) ?? 1)
        case "index":
            if let i=m["idx"] as? Int,targets.indices.contains(i){
                pushJumpOrigin()
                go(to:targets[i])
            }
        case "back":
            if let prev=jumpStack.popLast() {
                locate(prev.pos)
                flashTarget(CGRect(x:bounds.midX-70,y:bounds.midY-18,width:140,height:36))
            } else if canGoBack {
                goBack(nil)
            }
        case "forward":if canGoForward{goForward(nil)}
        case "jump":
            if let note=m["note"] as? Dict {
                if let uid=note["id"] as? String,let (p,a,_)=regions.first(where:{$0.2==uid}){
                    go(to:a.bounds.insetBy(dx:-10,dy:-40),on:p)
                    let b=convert(a.bounds,from:p)
                    move(CGPoint(x:b.midX,y:b.midY),to:CGPoint(x:bounds.midX,y:bounds.midY))
                    flashTarget(convert(a.bounds,from:p))
                }else{locate(note)}
            }
        case "page":
            if let num=m["num"] as? Int,let p=document?.page(at:max(0,min(count-1,num-1))){go(to:p)}
        case "find":
            guard !value.isEmpty else {
                searchMatches=[];searchIndex = -1;searchTerm="";highlightedSelections=nil
                bubble.isHidden=true;clearSelectionSilently()
                var s=state();s["match"]=["index":0,"total":0];return s
            }
            let reverse = m["reverse"] as? Bool == true
            if value != searchTerm {
                searchTerm=value
                searchMatches=fastFindMatches(value)
                searchIndex = -1
            }
            guard !searchMatches.isEmpty else {
                highlightedSelections=nil;bubble.isHidden=true;clearSelectionSilently()
                handle("miss")
                var s=state();s["match"]=["index":0,"total":0];return s
            }
            if searchIndex < 0 {
                let curPage = currentPage.flatMap { document?.index(for: $0) } ?? 0
                let curTopInPage: CGFloat? = currentPage.map { convert(CGPoint(x: bounds.minX, y: bounds.maxY), to: $0).y + 8 }
                if reverse {
                    searchIndex = searchMatches.lastIndex { sel in
                        guard let p = sel.pages.first, let idx = document?.index(for: p) else { return false }
                        if idx < curPage { return true }
                        if idx == curPage, let topY = curTopInPage { return sel.bounds(for: p).minY <= topY }
                        return false
                    } ?? (searchMatches.count - 1)
                } else {
                    searchIndex = searchMatches.firstIndex { sel in
                        guard let p = sel.pages.first, let idx = document?.index(for: p) else { return false }
                        if idx > curPage { return true }
                        if idx == curPage, let topY = curTopInPage { return sel.bounds(for: p).maxY <= topY }
                        return idx >= curPage
                    } ?? (searchMatches.firstIndex { sel in
                        guard let p = sel.pages.first, let idx = document?.index(for: p) else { return false }
                        return idx >= curPage
                    } ?? 0)
                }
            } else {
                searchIndex = (searchIndex + (reverse ? -1 : 1) + searchMatches.count) % searchMatches.count
            }
            highlightedSelections = nil
            let result = searchMatches[searchIndex]
            go(to: result)
            if let p = result.pages.first {
                let b = convert(result.bounds(for: p), from: p)
                if !bounds.insetBy(dx: 24, dy: 60).contains(CGPoint(x: b.midX, y: b.midY)) {
                    move(CGPoint(x: b.midX, y: b.midY), to: CGPoint(x: bounds.midX, y: bounds.midY))
                }
            }
            selecting?.cancel();selecting=nil;selectionEmitted=false;lastEmittedSignature="";bubble.isHidden=true
            findSelectionActive=true
            setCurrentSelection(result, animate: true)
            var s=state();s["match"]=["index":searchIndex+1,"total":searchMatches.count];return s
        case "clear":bubble.isHidden=true;boxPageRect=nil;boxLayer.path=nil;clearSelectionSilently();return true
        case "paint":cancelInlineEdit();endPreview();render(m["notes"] as? [Dict] ?? []);return ["locations":locations()]
        case "state":endPreview()
        default:throw fail("无法执行阅读操作")
        }
        return state()
    }
    private func fastFindMatches(_ query:String)->[PDFSelection] {
        guard let doc=document, !query.isEmpty else { return [] }
        var all=[PDFSelection]()
        let opts:NSString.CompareOptions=[.caseInsensitive,.widthInsensitive]
        for i in 0..<doc.pageCount {
            guard let page=doc.page(at:i), let raw=page.string, !raw.isEmpty else { continue }
            let ns=raw as NSString
            guard ns.range(of:query,options:opts).location != NSNotFound else { continue }
            guard ns.length == page.numberOfCharacters else {
                return doc.findString(query,withOptions:[.caseInsensitive])
            }
            var pageHits=[(PDFSelection,CGRect)]()
            var searchRange=NSRange(location:0,length:ns.length)
            while searchRange.length > 0 {
                let r=ns.range(of:query,options:opts,range:searchRange)
                if r.location == NSNotFound { break }
                if let sel=page.selection(for:r) {
                    let b=sel.bounds(for:page)
                    if !b.isEmpty { pageHits.append((sel,b)) }
                }
                let next=r.location+max(1,r.length)
                if next >= ns.length { break }
                searchRange=NSRange(location:next,length:ns.length-next)
            }
            if pageHits.count > 1 {
                let rows = visualRows?.page === page ? visualRows : VisualRows(page)
                if let mid = rows?.columnDivider {
                    let topCut = (rows?.columnTopY ?? .infinity) + 4
                    func rank(_ r:CGRect)->Int {
                        if r.minX < mid && r.maxX > mid { return r.midY > topCut - 20 ? 0 : 3 }
                        if r.midY > topCut { return 0 }
                        return r.midX < mid ? 1 : 2
                    }
                    pageHits.sort {
                        let ra=rank($0.1), rb=rank($1.1)
                        if ra != rb { return ra < rb }
                        return abs($0.1.midY-$1.1.midY) > 3 ? $0.1.midY > $1.1.midY : $0.1.minX < $1.1.minX
                    }
                } else {
                    pageHits.sort {
                        abs($0.1.midY-$1.1.midY) > 3 ? $0.1.midY > $1.1.midY : $0.1.minX < $1.1.minX
                    }
                }
            }
            all.append(contentsOf:pageHits.map(\.0))
        }
        return all
    }
    override func draw(_ page: PDFPage, to context: CGContext) {
        super.draw(page, to: context)
        guard paperTheme != "dark" else { return }
        let box = page.bounds(for: displayBox)
        let lw = max(0.75, 1.0 / max(0.2, scaleFactor))
        context.saveGState()
        context.setStrokeColor(NSColor(white: 0.0, alpha: 0.16).cgColor)
        context.setLineWidth(lw)
        context.stroke(box.insetBy(dx: lw * 0.5, dy: lw * 0.5))
        context.restoreGState()
    }
}
final class BubbleStackView: NSStackView {
    var caretX: CGFloat = 0
    var caretOnTop: Bool = false
    var darkTheme: Bool = false
    override func draw(_ dirtyRect: NSRect) {
        let insetRect = bounds.insetBy(dx: 0.6, dy: 4.5)
        let bg = darkTheme ? NSColor(calibratedRed: 0.13, green: 0.13, blue: 0.14, alpha: 0.98)
                           : NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.98)
        let stroke = darkTheme ? NSColor(white: 1.0, alpha: 0.16)
                               : NSColor(white: 0.0, alpha: 0.12)
        let card = NSBezierPath(roundedRect: insetRect, xRadius: 11, yRadius: 11)
        bg.setFill(); card.fill()
        stroke.setStroke(); card.lineWidth = 1; card.stroke()
        if caretX > 16 && caretX < bounds.width - 16 {
            let tip = NSBezierPath()
            if caretOnTop {
                tip.move(to: CGPoint(x: caretX - 5.5, y: insetRect.maxY - 0.8))
                tip.line(to: CGPoint(x: caretX, y: bounds.maxY - 0.4))
                tip.line(to: CGPoint(x: caretX + 5.5, y: insetRect.maxY - 0.8))
            } else {
                tip.move(to: CGPoint(x: caretX - 5.5, y: insetRect.minY + 0.8))
                tip.line(to: CGPoint(x: caretX, y: bounds.minY + 0.4))
                tip.line(to: CGPoint(x: caretX + 5.5, y: insetRect.minY + 0.8))
            }
            bg.setFill(); tip.fill()
            let edge = NSBezierPath()
            if caretOnTop {
                edge.move(to: CGPoint(x: caretX - 5.5, y: insetRect.maxY - 0.2))
                edge.line(to: CGPoint(x: caretX, y: bounds.maxY - 0.4))
                edge.line(to: CGPoint(x: caretX + 5.5, y: insetRect.maxY - 0.2))
            } else {
                edge.move(to: CGPoint(x: caretX - 5.5, y: insetRect.minY + 0.2))
                edge.line(to: CGPoint(x: caretX, y: bounds.minY + 0.4))
                edge.line(to: CGPoint(x: caretX + 5.5, y: insetRect.minY + 0.2))
            }
            stroke.setStroke(); edge.lineWidth = 1; edge.stroke()
        }
    }
}
private final class SmoothHighlightAnnotation: PDFAnnotation {
    weak var owner: StudyPDF?
    var uid: String = ""
    var isBox: Bool = false
    var colorIndex: Int = 0
    init(bounds: CGRect, uid: String, isBox: Bool, colorIndex: Int, owner: StudyPDF) {
        self.uid = uid
        self.isBox = isBox
        self.colorIndex = colorIndex
        self.owner = owner
        super.init(bounds: bounds, forType: .highlight, withProperties: nil)
    }
    required init?(coder: NSCoder) { super.init(coder: coder) }
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard shouldDisplay else { return }
        context.saveGState()
        let r = isBox ? min(4.0, min(bounds.width, bounds.height) * 0.12)
                      : min(2.4, min(bounds.height * 0.22, bounds.width * 0.22))
        let path = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        if owner?.clozeMode == true && !isBox && colorIndex == owner?.clozeColor {
            if owner?.revealedClozeIDs.contains(uid) == true {
                context.setBlendMode(.multiply)
                context.addPath(path)
                context.setFillColor(color.withAlphaComponent(0.24).cgColor)
                context.fillPath()
                context.setBlendMode(.normal)
                context.addPath(path)
                context.setStrokeColor(NSColor(calibratedRed: 0.0, green: 0.44, blue: 0.89, alpha: 0.50).cgColor)
                context.setLineWidth(0.85)
                context.strokePath()
            } else {
                context.setBlendMode(.normal)
                context.addPath(path)
                context.setFillColor(NSColor(calibratedRed: 0.15, green: 0.21, blue: 0.28, alpha: 0.98).cgColor)
                context.fillPath()
            }
        } else {
            context.setBlendMode(.multiply)
            context.addPath(path)
            context.setFillColor(color.cgColor)
            context.fillPath()
        }
        context.restoreGState()
    }
}
final class LinkHandler:NSObject,PDFViewDelegate {
    func pdfViewWillClick(onLink sender:PDFView,with url:URL){
        guard ["https","http","mailto"].contains(url.scheme?.lowercased() ?? "") else{return}
        NSWorkspace.shared.open(url)
    }
}
// Pure state machine for standalone modifier taps (Option / Control / Shift / combos).
// Ignores .function because macOS arrow/page/F-keys always attach .function on keyDown
// without emitting a matching flagsChanged release.
struct ModifierTapTracker {
    private static let tracked: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    var peak: NSEvent.ModifierFlags = []
    var dirty = false
    var dragStartedWithMod = false

    mutating func reset() {
        peak = []
        dirty = false
        dragStartedWithMod = false
    }

    mutating func handle(
        type: NSEvent.EventType,
        modifierFlags: NSEvent.ModifierFlags,
        boxActive: Bool = false,
        significantScroll: Bool = false
    ) -> String? {
        let active = modifierFlags.intersection(.deviceIndependentFlagsMask).intersection(Self.tracked)
        switch type {
        case .flagsChanged:
            if active.contains(.command) {
                dirty = true
                peak = []
                return nil
            }
            if !active.isEmpty {
                if !dirty { peak.formUnion(active) }
                return nil
            }
            let triggered: String?
            if !dirty && !peak.isEmpty {
                var parts = [String]()
                if peak.contains(.control) { parts.append("Control") }
                if peak.contains(.option) { parts.append("Option") }
                if peak.contains(.shift) { parts.append("Shift") }
                triggered = parts.isEmpty ? nil : parts.joined(separator: "+")
            } else {
                triggered = nil
            }
            peak = []
            dirty = false
            return triggered
        case .keyDown, .rightMouseDown, .magnify:
            peak = []
            dirty = !active.isEmpty
        case .leftMouseDown:
            dragStartedWithMod = !active.isEmpty
            peak = []
            dirty = !active.isEmpty
        case .leftMouseDragged:
            if dragStartedWithMod || boxActive {
                peak = []
                if !active.isEmpty { dirty = true }
            }
        case .leftMouseUp:
            dragStartedWithMod = false
            if active.isEmpty {
                peak = []
                dirty = false
            }
        case .scrollWheel:
            if significantScroll {
                peak = []
                dirty = !active.isEmpty
            }
        default:
            break
        }
        return nil
    }
}

