// Draws the lyrics. LyricsPainter works out where everything goes and paints it into any
// drawing context, so the widget, the settings preview and the theme cards all look the same.

import AppKit
import CoreText

private let otherScale: CGFloat = 0.62    // size of the other lines relative to the current one
private let paddingX: CGFloat = 28
private let paddingY: CGFloat = 12

func color(_ hex: String, opacity: CGFloat = 1) -> CGColor {
    let c = rgb(hex)
    return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: opacity)
}

@MainActor
extension Look {
    func font(size: CGFloat, bold: Bool) -> NSFont {
        if fontFamily != systemFontName,
           let regular = NSFontManager.shared.font(withFamily: fontFamily, traits: [], weight: 5, size: size) {
            return bold ? NSFontManager.shared.convert(regular, toHaveTrait: .boldFontMask) : regular
        }
        return NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    }

    /// Heights of the current row and of any other row, gap included, at full size.
    var rowHeights: (current: CGFloat, other: CGFloat) {
        let line = lineHeight(font(size: fontSize, bold: true))
        return (line, line * otherScale + 0.22 * fontSize)
    }

    /// Height at which the floating box shows all its lines at full size.
    var naturalHeight: CGFloat {
        let row = rowHeights
        return 2 * (paddingY + borderSize) + row.current + (linesBefore + linesAfter) * row.other
    }
}

private func lineHeight(_ font: NSFont) -> CGFloat {
    font.ascender - font.descender + font.leading
}

// MARK: - Text

private struct TextLine {
    var line: CTLine
    var width: CGFloat

    init(_ line: CTLine) {
        self.line = line
        width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
    }

    /// The letters as shapes, to draw an outline with round corners.
    func shapes() -> CGPath {
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let value = attributes[kCTFontAttributeName as String] else { continue }
            let font = value as! CTFont
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            for i in 0..<count {
                if let shape = CTFontCreatePathForGlyph(font, glyphs[i], nil) {
                    path.addPath(shape, transform: CGAffineTransform(translationX: positions[i].x, y: positions[i].y))
                }
            }
        }
        return path
    }
}

/// One lyric line, wrapped over several text lines if it has to be.
private struct TextBlock {
    var lines: [TextLine]
    var ascent: CGFloat
    var lineHeight: CGFloat
    var height: CGFloat { CGFloat(lines.count) * lineHeight }
    var width: CGFloat { lines.map(\.width).max() ?? 0 }
}

/// Without a width the text stays on one line. What doesn't fit in `maxLines` ends in "…".
private func typeset(_ text: String, _ font: NSFont, width: CGFloat? = nil, maxLines: Int = .max) -> TextBlock {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        // The color comes from the drawing context, so one layout serves every color.
        NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
    ]
    let string = NSAttributedString(string: text, attributes: attributes)
    var block = TextBlock(lines: [TextLine(CTLineCreateWithAttributedString(string))],
                          ascent: font.ascender, lineHeight: lineHeight(font))
    guard let width = width, block.width > width else { return block }

    let typesetter = CTTypesetterCreateWithAttributedString(string)
    block.lines = []
    var start = 0
    while start < string.length {
        if block.lines.count == maxLines - 1 {
            let rest = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: string.length - start))
            let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attributes))
            block.lines.append(TextLine(CTLineCreateTruncatedLine(rest, Double(width), .end, dots) ?? rest))
            break
        }
        let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
        block.lines.append(TextLine(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))))
        start += count
    }
    return block
}

// MARK: - Painter

struct LyricsPainter {
    private struct Row {
        var index: Int
        var top: CGFloat    // measured downwards from the top of the text area
        var block: TextBlock
        var shapes: [CGPath] = []
    }

    let look: Look
    let mode: Mode
    let display: Display
    let size: CGSize
    /// Middle of each row on show, by its index in the texts.
    let centers: [Int: CGFloat]
    private let area: CGRect
    private let rows: [Row]

    @MainActor
    init(look: Look, mode: Mode, display: Display, size: CGSize) {
        self.look = look
        self.mode = mode
        self.display = display
        self.size = size
        let border = mode == .floating ? look.borderSize : 0
        area = CGRect(x: paddingX + border, y: paddingY + border,
                      width: size.width - 2 * (paddingX + border), height: size.height - 2 * (paddingY + border))

        var rows: [Row] = []
        if size.width > 2 * (paddingX + border) && size.height > 2 * (paddingY + border) && display.texts.indices.contains(display.index) {
            rows = mode == .floating
                ? Self.fixedRows(look, display, area.size)
                : Self.flowingRows(look, display, area.size)
        }
        if look.outlineSize > 0 {
            for i in rows.indices { rows[i].shapes = rows[i].block.lines.map { $0.shapes() } }
        }
        self.rows = rows
        centers = Dictionary(uniqueKeysWithValues: rows.map { ($0.index, $0.top + $0.block.height / 2) })
    }

    /// Floating: a fixed number of equal rows, so nothing jumps from line to line.
    /// If the box is too small all rows shrink alike; a line that is too long shrinks on its own.
    @MainActor
    private static func fixedRows(_ look: Look, _ display: Display, _ size: CGSize) -> [Row] {
        let before = display.isMessage ? 0 : Int(look.linesBefore)
        let after = display.isMessage ? 1 : Int(look.linesAfter)
        let heights = look.rowHeights
        let natural = heights.current + CGFloat(before + after) * heights.other
        let scale = min(1, size.height / natural)

        var rows: [Row] = []
        var y = (size.height - natural * scale) / 2
        for step in -before...after {
            let isCurrent = step == 0
            let rowHeight = scale * (isCurrent ? heights.current : heights.other)
            let index = display.index + step
            if display.texts.indices.contains(index) {
                let text = display.texts[index]
                let fontSize = look.fontSize * scale * (isCurrent ? 1 : otherScale)
                var block = typeset(text, look.font(size: fontSize, bold: isCurrent))
                let excess = block.width / size.width
                if excess > 1 {
                    // Up to twice too long: one smaller line. Beyond that: two lines at half size.
                    let smaller = look.font(size: fontSize * max(0.5, 0.98 / excess), bold: isCurrent)
                    block = typeset(text, smaller, width: size.width, maxLines: excess < 1.96 ? 1 : 2)
                }
                rows.append(Row(index: index, top: y + (rowHeight - block.height) / 2, block: block))
            }
            y += rowHeight
        }
        return rows
    }

    /// Window: full-size text that wraps, current line in the middle, as many others as fit.
    @MainActor
    private static func flowingRows(_ look: Look, _ display: Display, _ size: CGSize) -> [Row] {
        let gap = 0.5 * look.fontSize
        let otherFont = look.font(size: look.fontSize * otherScale, bold: false)
        let current = typeset(display.texts[display.index], look.font(size: look.fontSize, bold: true), width: size.width)
        let middle = (size.height - current.height) / 2
        var rows = [Row(index: display.index, top: middle, block: current)]

        var y = middle
        var index = display.index - 1
        while index >= 0 && y > 0 {
            let block = typeset(display.texts[index], otherFont, width: size.width)
            y -= gap + block.height
            rows.append(Row(index: index, top: y, block: block))
            index -= 1
        }
        y = middle + current.height + gap
        index = display.index + 1
        while index < display.texts.count && y < size.height {
            let block = typeset(display.texts[index], otherFont, width: size.width)
            rows.append(Row(index: index, top: y, block: block))
            y += block.height + gap
            index += 1
        }
        return rows
    }

    /// `slide` moves the text down. `scale` is how much the context is enlarged: shadows don't follow by themselves.
    func paint(in context: CGContext, slide: CGFloat = 0, scale: CGFloat = 1) {
        context.saveGState()
        defer { context.restoreGState() }
        let bounds = CGRect(origin: .zero, size: size)
        context.clip(to: bounds)

        if mode == .floating {
            context.addPath(roundedPath(bounds, radius: look.cornerRadius))
            context.setFillColor(color(look.backColor, opacity: look.backOpacity / 100))
            context.fillPath()
            if look.borderSize > 0 {
                let half = look.borderSize / 2
                context.addPath(roundedPath(bounds.insetBy(dx: half, dy: half), radius: look.cornerRadius - half))
                context.setStrokeColor(color(look.borderColor))
                context.setLineWidth(look.borderSize)
                context.strokePath()
            }
        }

        if look.shadowSize > 0 {
            let drop = 0.18 * look.shadowSize * scale
            context.setShadow(offset: CGSize(width: drop, height: -drop), blur: look.shadowSize * scale, color: color(look.shadowColor))
        }
        // As one layer, so the shadow falls behind all the text instead of onto the line before.
        if look.shadowSize > 0 { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        for row in rows { paint(row, in: context, slide: slide) }
        if look.shadowSize > 0 { context.endTransparencyLayer() }
    }

    private func paint(_ row: Row, in context: CGContext, slide: CGFloat) {
        let distance = abs(row.index - display.index)
        context.saveGState()
        defer { context.restoreGState() }
        // Lines further from the current one fade out.
        context.setAlpha(max(0.35, 1 - 0.13 * CGFloat(max(0, distance - 1))))
        // Faded letters would let their own outline show through, so fade the two as one.
        let isLayered = distance > 1 && !row.shapes.isEmpty
        if isLayered { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        defer { if isLayered { context.endTransparencyLayer() } }

        func origin(_ n: Int) -> CGPoint {
            let down = area.minY + row.top + slide + CGFloat(n) * row.block.lineHeight + row.block.ascent
            return CGPoint(x: area.minX + (area.width - row.block.lines[n].width) / 2, y: size.height - down)
        }

        if !row.shapes.isEmpty {
            context.setStrokeColor(color(look.outlineColor))
            context.setLineJoin(.round)
            // Half of a stroke is hidden behind the letters, so draw it twice as wide.
            context.setLineWidth(2 * look.outlineSize * (distance == 0 ? 1 : otherScale))
            for (n, shape) in row.shapes.enumerated() {
                let start = origin(n)
                let path = CGMutablePath()
                path.addPath(shape, transform: CGAffineTransform(translationX: start.x, y: start.y))
                context.addPath(path)
                context.strokePath()
            }
        }

        context.setFillColor(color(distance == 0 ? look.textColor : look.nextColor))
        context.textMatrix = .identity
        for (n, text) in row.block.lines.enumerated() {
            context.textPosition = origin(n)
            CTLineDraw(text.line, context)
        }
    }
}

/// CGPath stops the app if the corners are larger than the box, so limit them.
func roundedPath(_ box: CGRect, radius: CGFloat) -> CGPath {
    if box.isNull || box.width <= 0 || box.height <= 0 { return CGMutablePath() }
    let corner = max(0, min(radius, box.width / 2, box.height / 2))
    return CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil)
}

// MARK: - The view in the lyrics window

@MainActor
final class LyricsView: NSView {
    let mode: Mode
    private(set) var painter: LyricsPainter
    /// Called on every redraw, so the settings preview can follow.
    var onRedraw: () -> Void = {}
    /// Called when a drag has moved or resized the floating widget.
    var onDragged: () -> Void = {}
    /// Called with 1 or -1 to make the text larger or smaller.
    var onZoom: (CGFloat) -> Void = { _ in }

    private let fade = CAGradientLayer()
    private var isHovered = false
    private var slideDistance: CGFloat = 0
    private var slideStart = 0.0
    private var slideTimer: Timer?
    private var drag: (edges: Edges, mouse: CGPoint, frame: CGRect)?
    private var pinch: CGFloat = 0

    init(mode: Mode, look: Look, display: Display) {
        self.mode = mode
        painter = LyricsPainter(look: look, mode: mode, display: display, size: .zero)
        super.init(frame: .zero)
        wantsLayer = true
        // Window mode: lines dissolve towards the top and bottom edges.
        let clear = CGColor(gray: 0, alpha: 0), solid = CGColor(gray: 0, alpha: 1)
        fade.colors = [clear, solid, solid, clear]
        fade.locations = [0, 0.14, 0.86, 1]
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Showing

    private func rebuild(look: Look? = nil, display: Display? = nil) {
        painter = LyricsPainter(look: look ?? painter.look, mode: mode, display: display ?? painter.display, size: bounds.size)
        redraw()
    }

    private func redraw() {
        needsDisplay = true
        onRedraw()
    }

    func apply(_ look: Look) {
        if look != painter.look { rebuild(look: look) }
    }

    func show(_ display: Display) {
        let old = painter
        if display == old.display { return }
        rebuild(display: display)

        // Scroll to the new line instead of jumping, unless the Mac is set to reduce motion.
        if display.texts == old.display.texts, let from = old.centers[display.index], let to = painter.centers[display.index],
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            slideDistance = from - to
            slideStart = ProcessInfo.processInfo.systemUptime
            slideTimer?.invalidate()
            let timer = Timer(timeInterval: 1 / 60, target: self, selector: #selector(slideStep), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            slideTimer = timer
        }
    }

    /// How far the text still is from its place, slowing down towards the end.
    var slide: CGFloat {
        let left = 1 - CGFloat((ProcessInfo.processInfo.systemUptime - slideStart) / 0.28)
        return left > 0 ? slideDistance * left * left * left : 0
    }

    @objc private func slideStep() {
        redraw()
        if slide == 0 {
            slideTimer?.invalidate()
            slideTimer = nil
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeFade()
        rebuild()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        placeFade()
        if window == nil { slideTimer?.invalidate() }
    }

    private func placeFade() {
        if mode != .window { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        layer?.mask = fade
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        painter.paint(in: context, slide: slide)
        if isHovered { drawFrame(in: context) }
    }

    // MARK: Floating: frame, moving and resizing

    /// Checked by the app's timer: nothing is drawn around the text unless the pointer is over the widget.
    func updateHover() {
        guard mode == .floating, let window = window, NSEvent.pressedMouseButtons == 0 else { return }
        let inside = window.frame.contains(NSEvent.mouseLocation)
        if inside != isHovered {
            isHovered = inside
            needsDisplay = true
        }
    }

    private func drawFrame(in context: CGContext) {
        // Barely there, but enough for macOS to count the whole box as clickable.
        context.setFillColor(CGColor(gray: 0, alpha: 0.02))
        context.fill(bounds)
        context.setLineWidth(1)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.5))
        context.stroke(bounds.insetBy(dx: 0.5, dy: 0.5))
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.7))
        context.stroke(bounds.insetBy(dx: 1.5, dy: 1.5))
        // Handles, because a window of an app in the background can't change the pointer.
        for x in [bounds.minX + 5, bounds.maxX - 5] {
            for y in [bounds.minY + 5, bounds.maxY - 5] {
                let handle = CGRect(x: x - 4, y: y - 4, width: 8, height: 8)
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(handle)
                context.setStrokeColor(CGColor(gray: 0, alpha: 0.6))
                context.stroke(handle)
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard mode == .floating, let window = window else { return }
        let point = convert(event.locationInWindow, from: nil)
        drag = (edges(at: point, in: bounds.size), NSEvent.mouseLocation, window.frame)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag = drag, let window = window else { return }
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - drag.mouse.x, dy = mouse.y - drag.mouse.y
        if drag.edges.isEmpty {
            window.setFrameOrigin(CGPoint(x: drag.frame.minX + dx, y: drag.frame.minY + dy))
        } else {
            window.setFrame(resized(drag.frame, pulling: drag.edges, dx: dx, dy: dy), display: true)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if drag == nil { return }
        drag = nil
        onDragged()
    }

    // MARK: Text size

    /// Mouse wheels only: a two-finger swipe across the widget should not change it.
    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas || event.scrollingDeltaY == 0 { return }
        let isUp = (event.scrollingDeltaY > 0) != event.isDirectionInvertedFromDevice
        onZoom(isUp ? 1 : -1)
    }

    override func magnify(with event: NSEvent) {
        if event.phase == .began { pinch = 0 }
        pinch += event.magnification
        if abs(pinch) >= 0.06 {
            onZoom(pinch > 0 ? 1 : -1)
            pinch = 0
        }
    }
}
