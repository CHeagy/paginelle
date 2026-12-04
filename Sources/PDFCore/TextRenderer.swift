import Foundation
import CoreText
import CoreGraphics

/// Turns a string into PDF text operators in a given installed font by letting
/// Core Graphics typeset and embed it, then reading back what it wrote. This
/// gives a properly subsetted, embedded font for any font macOS can draw, with
/// kerning and font fallback for characters the font lacks.
struct RenderedText {
    struct Segment {
        /// The font object in `file`.
        var fontObject: PDFObject
        /// Horizontal offset from the start of the text, in ems.
        var offsetEm: Double
        /// TJ operand: strings already encoded for that font, plus kerning numbers.
        var items: [PDFObject]
    }
    let file: PDFFile
    let segments: [Segment]
    /// Width of the whole string in ems.
    let advanceEm: Double

    init(text: String, font: CTFont) throws {
        let size = CTFontGetSize(font)
        let attr = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ])
        let line = CTLineCreateWithAttributedString(attr)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        advanceEm = width / Double(size)

        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: max(200, width + 100), height: Double(size) * 3 + 50)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw PDFError.unsupported("cannot create text renderer")
        }
        let originX = 20.0
        ctx.beginPDFPage(nil)
        ctx.textPosition = CGPoint(x: originX, y: Double(size) + 20)
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
        ctx.closePDF()

        file = try PDFFile(data: data as Data)
        guard let page = file.pages().first else { throw PDFError.malformed("renderer produced no page") }
        let ops = ContentParser.parse(file.contentBytes(of: page))
        let fonts = file.resolveDict(page.resources["Font"]) ?? PDFDict()
        var segs: [Segment] = []
        var tm = CGAffineTransform.identity
        var tfName: String? = nil
        var tfSize = 1.0
        var ctm = CGAffineTransform.identity
        var stack: [CGAffineTransform] = []
        for op in ops {
            let n = op.operands.compactMap { $0.doubleValue }
            switch op.op {
            case "q": stack.append(ctm)
            case "Q": ctm = stack.popLast() ?? .identity
            case "cm": if n.count == 6 { ctm = CGAffineTransform(n).concatenating(ctm) }
            case "BT": tm = .identity
            case "Tm": if n.count == 6 { tm = CGAffineTransform(n) }
            case "Td": if n.count == 2 { tm = CGAffineTransform(translationX: n[0], y: n[1]).concatenating(tm) }
            case "Tf":
                tfName = op.operands.first?.nameValue
                tfSize = op.operands.count > 1 ? (op.operands[1].doubleValue ?? 1) : 1
            case "Tj", "TJ":
                guard let name = tfName, let fontObj = fonts[name] else { continue }
                let m = tm.concatenating(ctm)
                let eff = tfSize * hypot(m.c, m.d)
                guard eff > 0 else { continue }
                let items = op.op == "TJ" ? (op.operands.first?.arrayValue ?? []) : Array(op.operands.suffix(1))
                segs.append(Segment(fontObject: fontObj, offsetEm: (m.tx - originX) / eff, items: items))
                // Advance past this segment in case the next one has no Tm of its own.
                if let fd = file.resolveDict(fontObj) {
                    let pf = PDFFont(resourceName: name, ref: fontObj.refValue, dict: fd, file: file)
                    var tx = 0.0
                    for item in items {
                        if let k = item.doubleValue { tx -= k / 1000 * tfSize; continue }
                        guard let b = item.stringBytes else { continue }
                        for g in pf.decode(b) { tx += g.width / 1000 * tfSize }
                    }
                    tm = CGAffineTransform(translationX: tx, y: 0).concatenating(tm)
                }
            default: break
            }
        }
        segments = segs
    }
}
