import Foundation
import CoreGraphics
import CoreText

/// Lines of page text that read as one block: rows of the same size and
/// angle, evenly spaced one under another, overlapping side to side.
/// Editing it rewrites the whole block, wrapping the new text to the
/// block's width in the block's own font and line spacing.
public struct TextParagraph {
    /// Rows from top to bottom; each row's lines in reading order.
    public let rows: [[TextLine]]
    /// The text, with a newline where a row ends early (a hard break) and
    /// a space where the text wrapped.
    public let text: String
    /// Distance between baselines, in page space.
    public let leading: Double
    /// Where wrapped lines start and how far they may run, measured along
    /// the baseline from the first line's start.
    public let lineStart: Double
    public let wrapWidth: Double

    public var lines: [TextLine] { rows.flatMap { $0 } }
    public var first: TextLine { rows[0][0] }
    public var bounds: CGRect { lines.map(\.bounds).reduce(CGRect.null) { $0.union($1) } }
    /// Whether there is more than the one line.
    public var isBlock: Bool { lines.count > 1 }
    public var visualFontSize: Double { first.visualFontSize }
    public var angle: Double { first.angle }
}

extension EditablePage {
    /// The block of text `line` belongs to. A line on its own is a block of one.
    public func paragraph(around line: TextLine) -> TextParagraph {
        let frame = Frame(line)
        let size = max(line.visualFontSize, 1)
        let candidates = lines.filter {
            $0.notEditableReason == nil
                && $0.font.baseFont == line.font.baseFont
                && abs($0.visualFontSize - line.visualFontSize) <= max(0.05, line.visualFontSize * 0.03)
                && abs(TextFrameMath.angleDelta($0.angle, line.angle)) < 1
        }
        let placed = candidates.map { Placed(line: $0, frame: frame) }

        /// Lines on the baseline `across`, chained side to side from `seed`
        /// (or from whatever overlaps `range`).
        func row(at across: Double, overlapping range: ClosedRange<Double>?, seed: Int?) -> [Placed] {
            let same = placed.filter { abs($0.across - across) < size * 0.3 }.sorted { $0.start < $1.start }
            var picked: [Placed]
            if let seed {
                picked = same.filter { $0.line.id == seed }
            } else if let range {
                picked = same.filter { $0.start < range.upperBound && $0.end > range.lowerBound }
            } else { picked = [] }
            guard !picked.isEmpty else { return [] }
            // Grow left and right while the gap to the next line is a word space or so.
            var lo = picked.map(\.start).min()!, hi = picked.map(\.end).max()!
            var changed = true
            while changed {
                changed = false
                for p in same where !picked.contains(where: { $0.line.id == p.line.id }) {
                    if p.start < hi + size && p.end > lo - size {
                        picked.append(p)
                        lo = min(lo, p.start); hi = max(hi, p.end)
                        changed = true
                    }
                }
            }
            return picked.sorted { $0.start < $1.start }
        }

        let seedRow = row(at: 0, overlapping: nil, seed: line.id)
        var rows: [[Placed]] = [seedRow]
        var range = seedRow.map(\.start).min()!...seedRow.map(\.end).max()!
        var leading: Double?

        /// The next row one line further in `direction` (-1 down, +1 up).
        func step(from across: Double, direction: Double) -> [Placed]? {
            let targets = placed.filter {
                let d = ($0.across - across) * direction
                return d > size * 0.8 && d < size * 2.2 && $0.start < range.upperBound && $0.end > range.lowerBound
            }
            guard let nearest = targets.min(by: { abs($0.across - across) < abs($1.across - across) }) else { return nil }
            let d = abs(nearest.across - across)
            if let l = leading, abs(d - l) > size * 0.15 { return nil }
            // Something else (a heading, a label) between the rows ends the block.
            let between = lines.contains { other in
                let p = Placed(line: other, frame: frame)
                let x = (p.across - across) * direction
                return x > size * 0.3 && x < d - size * 0.3 && p.start < range.upperBound && p.end > range.lowerBound
            }
            if between { return nil }
            let r = row(at: nearest.across, overlapping: range, seed: nil)
            if r.isEmpty { return nil }
            if leading == nil { leading = d }
            return r
        }

        var across = 0.0
        while let r = step(from: across, direction: -1) {
            rows.append(r)
            across = r[0].across
            range = min(range.lowerBound, r.map(\.start).min()!)...max(range.upperBound, r.map(\.end).max()!)
        }
        across = 0
        while let r = step(from: across, direction: 1) {
            rows.insert(r, at: 0)
            across = r[0].across
            range = min(range.lowerBound, r.map(\.start).min()!)...max(range.upperBound, r.map(\.end).max()!)
        }

        // Start from the top row, so the frame runs from the block's first line.
        let top = rows[0][0].line
        let topFrame = Frame(top)
        let shift = Placed(line: top, frame: frame).start
        let lineStart = range.lowerBound - shift
        let blockEnd = range.upperBound - shift

        let measurer = Measurer(page: self, line: top)
        let rowTexts = rows.map { r -> String in
            var s = ""
            var lastEnd: Double?
            for p in r {
                if let e = lastEnd, p.start - e > size * 0.15, !s.hasSuffix(" ") { s += " " }
                s += p.line.text
                lastEnd = p.end
            }
            return s.trimmingCharacters(in: .whitespaces)
        }
        var text = rowTexts.first ?? ""
        for i in 1..<max(1, rows.count) {
            let prevEnd = rows[i - 1].map(\.end).max()! - shift
            let next = rowTexts[i]
            let firstWord = String(next.prefix { $0 != " " })
            let fits = prevEnd + measurer.width(" " + firstWord) < blockEnd - 0.5
            if text.hasSuffix("-") || text.hasSuffix("/") {
                // Broken after a hyphen or slash: "23-00-" / "01." (which
                // would otherwise pass for a numbered item).
                text += next
            } else if Self.startsListItem(next) {
                text += "\n" + next
            } else if fits {
                text += "\n" + next
            } else {
                text += " " + next
            }
        }

        var wrap = rows.count > 1 ? blockEnd - lineStart : .infinity
        if let right = cellRight(around: rows.flatMap { $0 }.map(\.line), top: top, frame: topFrame, size: size) {
            wrap = max(right - lineStart, rows.count > 1 ? blockEnd - lineStart : 0)
        }
        return TextParagraph(rows: rows.map { $0.map(\.line) }, text: text,
                             leading: leading ?? size * 1.2, lineStart: lineStart, wrapWidth: wrap)
    }

    /// Replaces a block with `text`, wrapped to the block's width. Newlines
    /// in `text` start new lines.
    public func apply(text: String, to paragraph: TextParagraph) throws -> Data {
        let all = paragraph.lines
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let ctx = EditContext(page: self)
            for l in all { for r in l.runs { ctx.replace(r, with: removal(for: r)) } }
            return try ctx.finish()
        }
        let first = paragraph.first
        if let reason = first.notEditableReason { throw PDFError.notEditable(reason) }
        let measurer = Measurer(page: self, line: first)
        let flat = text.replacingOccurrences(of: "\n", with: "")
        let useOwnFont = first.font.encode(flat) != nil
        let width: (String) -> Double = { measurer.width($0, ownFont: useOwnFont) }

        var out: [String] = []
        for para in text.components(separatedBy: "\n") {
            var cur = ""
            for word in para.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
                let candidate = cur.isEmpty ? word : cur + " " + word
                if cur.isEmpty || width(candidate) <= paragraph.wrapWidth + 0.5 {
                    cur = candidate
                    continue
                }
                // Break after a hyphen in the word if its first part fits.
                var rest = word
                let hyphens = word.indices.filter { word[$0] == "-" && $0 != word.indices.last }
                if let cut = hyphens.reversed().first(where: {
                    width(cur + " " + word[...$0]) <= paragraph.wrapWidth + 0.5
                }) {
                    out.append(cur + " " + word[...cut])
                    rest = String(word[word.index(after: cut)...])
                } else {
                    out.append(cur)
                }
                cur = rest
            }
            out.append(cur)
        }

        let a = first.angle * .pi / 180
        let u = CGVector(dx: cos(a), dy: sin(a)), n = CGVector(dx: -sin(a), dy: cos(a))
        let ctx = EditContext(page: self)
        let template = first.runs[0]
        var s = ""
        for (i, lineText) in out.enumerated() where !lineText.isEmpty {
            let along = i == 0 ? 0 : paragraph.lineStart
            let down = Double(i) * paragraph.leading
            let off = CGSize(width: u.dx * along - n.dx * down, height: u.dy * along - n.dy * down)
            let edit = TextEdit(text: lineText, offset: off == .zero ? nil : off)
            s += try replacement(for: template, line: first, edit: edit, ctx: ctx, forceStandIn: !useOwnFont) + "\n"
        }
        ctx.replace(template, with: s)
        for l in all {
            for r in l.runs where !(l.id == first.id && r.id == template.id) {
                ctx.replace(r, with: removal(for: r))
            }
        }
        return try ctx.finish()
    }

    static func startsListItem(_ s: String) -> Bool {
        guard let c = s.first else { return false }
        if "•·◦▪▫‣⁃–—*-".contains(c) { return true }
        // "1." "2)" "a." "(3)"
        let head = s.prefix(5)
        if let r = head.range(of: #"^\(?[0-9A-Za-z]{1,2}[.)]\s"#, options: .regularExpression), !r.isEmpty { return true }
        return false
    }

    /// The right edge of the table cell (or box) holding the lines, from the
    /// page's drawn rules, measured along the first line from its start.
    private func cellRight(around lines: [TextLine], top: TextLine, frame: Frame, size: Double) -> Double? {
        // Only for level text, where the rules are upright lines.
        guard abs(frame.angle) < 0.5 else { return nil }
        let y = top.bounds.midY
        let right = lines.map(\.bounds.maxX).max()!
        var best: Double?
        for p in paths {
            let b = p.bounds
            guard b.minY <= y, b.maxY >= y, b.height > size * 0.8 else { continue }
            let edges: [Double] = b.width < 3 ? [Double(b.midX)] : [Double(b.minX), Double(b.maxX)]
            for x in edges where x > Double(right) - 0.5 {
                best = min(best ?? .infinity, x)
            }
        }
        guard let edge = best else { return nil }
        // Keep the same space from the right edge as the text keeps from the
        // left one (within reason).
        let left = lines.map(\.bounds.minX).min()!
        var leftEdge: Double?
        for p in paths {
            let b = p.bounds
            guard b.minY <= y, b.maxY >= y, b.height > size * 0.8 else { continue }
            let edges: [Double] = b.width < 3 ? [Double(b.midX)] : [Double(b.minX), Double(b.maxX)]
            for x in edges where x < Double(left) + 0.5 { leftEdge = max(leftEdge ?? -.infinity, x) }
        }
        let pad = min(max(Double(left) - (leftEdge ?? Double(left) - 2), 1), size)
        return edge - pad - Double(frame.origin.x)
    }
}

enum TextFrameMath {
    static func angleDelta(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return d
    }
}

/// Coordinates along and across a line's baseline, from its start.
struct Frame {
    let origin: CGPoint
    let u: CGVector
    let n: CGVector
    let angle: Double
    init(_ line: TextLine) {
        origin = line.baselineStart
        angle = line.angle
        let a = angle * .pi / 180
        u = CGVector(dx: cos(a), dy: sin(a))
        n = CGVector(dx: -sin(a), dy: cos(a))
    }
}

struct Placed {
    let line: TextLine
    let start: Double
    let end: Double
    let across: Double
    init(line: TextLine, frame f: Frame) {
        self.line = line
        let p = line.baselineStart
        let dx = Double(p.x - f.origin.x), dy = Double(p.y - f.origin.y)
        start = dx * Double(f.u.dx) + dy * Double(f.u.dy)
        across = dx * Double(f.n.dx) + dy * Double(f.n.dy)
        let q = line.quad
        let len = Double(q[1].x - q[0].x) * Double(f.u.dx) + Double(q[1].y - q[0].y) * Double(f.u.dy)
        end = start + len
    }
}

/// Widths of text set like a given line, in page space.
struct Measurer {
    let run: TextRun
    let standIn: CTFont
    let scale: Double

    init(page: EditablePage, line: TextLine) {
        run = line.runs[0]
        let m = run.startMatrix
        scale = hypot(Double(m.a), Double(m.b))
        standIn = FontMatcher.ctFont(forPDFName: run.font.baseFont, flags: run.font.flags, size: CGFloat(max(1, line.visualFontSize)))
    }

    func width(_ s: String, ownFont: Bool = true) -> Double {
        let t = run.state.text
        if ownFont, let codes = run.font.encode(s) {
            var w = 0.0
            for c in codes {
                w += run.font.width(c.code, length: c.length) / 1000 * t.fontSize + t.charSpacing
                if c.length == 1, c.code == 32 { w += t.wordSpacing }
            }
            return w * t.hScale * scale
        }
        let attr = NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): standIn])
        let ctLine = CTLineCreateWithAttributedString(attr)
        let m = run.startMatrix
        let squash = hypot(Double(m.a), Double(m.b)) / max(hypot(Double(m.c), Double(m.d)), 1e-9)
        return Double(CTLineGetTypographicBounds(ctLine, nil, nil, nil)) * t.hScale * squash
    }
}
