import AppKit
import PDFKit
import PDFCore

// Turned text boxes.
//
// PDF text boxes (FreeText annotations) have no standard way to say they are
// turned by any angle, or for line spacing; viewers draw whatever appearance stream the file
// gives them. So a turned box keeps its angle and unturned size in private
// keys, the app draws it itself, and on saving each one gets an appearance
// that draws it turned. Its /Rect is the box around the turned shape. Other
// apps show it turned; one that rewrites the box (by editing its text) draws
// it upright again.

extension PDFAnnotationKey {
    static let editorAngle = PDFAnnotationKey(rawValue: "/PDFEditorAngle")
    static let editorSize = PDFAnnotationKey(rawValue: "/PDFEditorSize")
    static let editorID = PDFAnnotationKey(rawValue: "/PDFEditorID")
    /// Line height as a multiple of the font's own (1 is single spacing).
    static let editorLineSpacing = PDFAnnotationKey(rawValue: "/PDFEditorLineSpacing")
}

extension PDFAnnotation {
    /// Degrees anticlockwise (in page space) that a text box is turned.
    var turn: CGFloat {
        (value(forAnnotationKey: .editorAngle) as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    }

    /// The box before turning, centred where the turned box is.
    var unturnedBox: CGRect {
        guard let a = value(forAnnotationKey: .editorSize) as? [NSNumber], a.count == 2 else { return bounds }
        let w = CGFloat(a[0].doubleValue), h = CGFloat(a[1].doubleValue)
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    /// Corners as drawn: bottom-left, bottom-right, top-right, top-left of the unturned box.
    var drawnCorners: [CGPoint] {
        TurnGeometry.corners(of: unturnedBox, turnedBy: turn)
    }

    var canTurn: Bool { type == "FreeText" }

    /// A text box's line spacing, as a multiple of single spacing.
    var lineSpacing: CGFloat {
        (value(forAnnotationKey: .editorLineSpacing) as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1
    }

    /// Whether the app draws this text box itself: it's turned, or spaced
    /// in a way PDFKit can't draw.
    var needsOwnDrawing: Bool {
        type == "FreeText" && (value(forAnnotationKey: .editorAngle) != nil || value(forAnnotationKey: .editorLineSpacing) != nil)
    }

    /// Whether the annotation has a colour (/C) of its own.
    var hasBackground: Bool {
        annotationKeyValues.keys.contains { "\($0)" == "/C" || "\($0)" == "C" }
    }
}

enum TurnGeometry {
    static func rotate(_ p: CGPoint, about c: CGPoint, by degrees: CGFloat) -> CGPoint {
        let a = degrees * .pi / 180
        let dx = p.x - c.x, dy = p.y - c.y
        return CGPoint(x: c.x + dx * cos(a) - dy * sin(a), y: c.y + dx * sin(a) + dy * cos(a))
    }

    static func corners(of r: CGRect, turnedBy degrees: CGFloat) -> [CGPoint] {
        let c = CGPoint(x: r.midX, y: r.midY)
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map { rotate($0, about: c, by: degrees) }
    }

    static func boundingBox(_ pts: [CGPoint]) -> CGRect {
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// An angle brought into -180...180.
    static func normalised(_ degrees: CGFloat) -> CGFloat {
        var a = degrees.truncatingRemainder(dividingBy: 360)
        if a > 180 { a -= 360 }
        if a <= -180 { a += 360 }
        return a
    }

    static func contains(_ pts: [CGPoint], _ p: CGPoint) -> Bool {
        var inside = false
        var j = pts.count - 1
        for i in 0..<pts.count {
            let a = pts[i], b = pts[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
}

/// A text box the app draws itself, so it can be turned.
final class TurnedTextBox: PDFAnnotation {
    /// A copy of `a` (a text box) with the given unturned box and angle, and
    /// a new identity.
    init(copying a: PDFAnnotation, box: CGRect, angle: CGFloat) {
        super.init(bounds: TurnGeometry.boundingBox(TurnGeometry.corners(of: box, turnedBy: angle)), forType: .freeText, withProperties: nil)
        contents = a.contents
        font = a.font
        fontColor = a.fontColor
        // A clear background is stored as no /C at all, and PDFKit then hands
        // back a colour that can't be copied; a new box would keep the
        // default yellow.
        color = a.hasBackground ? a.color : .clear
        alignment = a.alignment
        if let b = a.border {
            let nb = PDFBorder()
            nb.lineWidth = b.lineWidth
            nb.style = b.style
            nb.dashPattern = b.dashPattern
            border = nb
        }
        if let s = a.value(forAnnotationKey: .editorLineSpacing) as? NSNumber {
            setValue(s, forAnnotationKey: .editorLineSpacing)
        }
        setValue(UUID().uuidString as NSString, forAnnotationKey: .editorID)
        setGeometry(box: box, angle: angle)
    }

    /// An upright box's size follows its bounds, so moving or resizing it
    /// like any other text box keeps the two in step.
    override var bounds: CGRect {
        get { super.bounds }
        set {
            super.bounds = newValue
            if turn == 0 {
                setValue([NSNumber(value: Double(newValue.width)), NSNumber(value: Double(newValue.height))] as NSArray, forAnnotationKey: .editorSize)
            }
        }
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    /// Sets the unturned box and angle; the annotation's bounds become the
    /// box around the turned shape.
    func setGeometry(box: CGRect, angle: CGFloat) {
        bounds = TurnGeometry.boundingBox(TurnGeometry.corners(of: box, turnedBy: angle))
        setValue(NSNumber(value: Double(angle)), forAnnotationKey: .editorAngle)
        setValue([NSNumber(value: Double(box.width)), NSNumber(value: Double(box.height))] as NSArray, forAnnotationKey: .editorSize)
    }

    var editorID: String {
        if let s = value(forAnnotationKey: .editorID) as? String { return s }
        let id = UUID().uuidString
        setValue(id as NSString, forAnnotationKey: .editorID)
        return id
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let r = unturnedBox
        context.saveGState()
        context.translateBy(x: r.midX, y: r.midY)
        context.rotate(by: turn * .pi / 180)
        context.translateBy(x: -r.width / 2, y: -r.height / 2)
        TextBoxArt.draw(self, size: r.size, in: context)
        context.restoreGState()
    }

    /// A one-page PDF the size of the unturned box that draws it.
    func appearancePDF() -> Data {
        var box = CGRect(origin: .zero, size: unturnedBox.size)
        let data = NSMutableData()
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        TextBoxArt.draw(self, size: box.size, in: ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    /// Replaces each text box in `pdf` that the app turned (it has the
    /// private angle key) with a `TurnedTextBox`, keeping the page's
    /// annotation order.
    static func adoptTurnedBoxes(in pdf: PDFDocument) {
        for i in 0..<pdf.pageCount {
            guard let page = pdf.page(at: i) else { continue }
            let all = page.annotations
            guard let first = all.firstIndex(where: { !($0 is TurnedTextBox) && $0.needsOwnDrawing }) else { continue }
            let tail = Array(all[first...])
            for a in tail { page.removeAnnotation(a) }
            for a in tail {
                if !(a is TurnedTextBox), a.needsOwnDrawing {
                    page.addAnnotation(TurnedTextBox(copying: a, box: a.unturnedBox, angle: a.turn))
                } else {
                    page.addAnnotation(a)
                }
            }
        }
    }

    /// Appearances for every turned box in `pdf`, for `PDFFile.settingAppearances`.
    static func appearances(in pdf: PDFDocument) -> [String: (pdf: Data, matrix: CGAffineTransform)] {
        var out: [String: (pdf: Data, matrix: CGAffineTransform)] = [:]
        for i in 0..<pdf.pageCount {
            for case let a as TurnedTextBox in pdf.page(at: i)?.annotations ?? [] {
                out[a.editorID] = (a.appearancePDF(), CGAffineTransform(rotationAngle: a.turn * .pi / 180))
            }
        }
        return out
    }
}

/// Draws a text box's background, border and text into a box of `size` at the origin.
enum TextBoxArt {
    static func draw(_ a: PDFAnnotation, size: CGSize, in ctx: CGContext) {
        let r = CGRect(origin: .zero, size: size)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if a.hasBackground, let bg = a.color.usingColorSpace(.deviceRGB), bg.alphaComponent > 0 {
            ctx.setFillColor(bg.cgColor)
            ctx.fill(r)
        }
        let bw = a.border?.lineWidth ?? 0
        if bw > 0 {
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(bw)
            if a.border?.style == .dashed { ctx.setLineDash(phase: 0, lengths: [4 * bw, 3 * bw]) }
            ctx.stroke(r.insetBy(dx: bw / 2, dy: bw / 2))
        }
        guard let text = a.contents, !text.isEmpty else { return }
        let para = NSMutableParagraphStyle()
        para.alignment = a.alignment
        para.lineHeightMultiple = a.lineSpacing
        let attrs: [NSAttributedString.Key: Any] = [
            .font: a.font ?? NSFont(name: "Helvetica", size: 12) ?? .systemFont(ofSize: 12),
            .foregroundColor: a.fontColor ?? .black,
            .paragraphStyle: para,
        ]
        let setter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        // The same insets PDFKit uses for an upright box.
        let textRect = CGRect(x: 2, y: 0, width: max(1, size.width - 4), height: max(1, size.height - 3))
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: textRect, transform: nil), nil)
        ctx.textMatrix = .identity
        CTFrameDraw(frame, ctx)
    }
}

extension EditorController {
    /// Turns a text box to `angle` degrees (anticlockwise, page space) about
    /// its middle. An ordinary text box becomes a `TurnedTextBox` first.
    func turnTextBox(_ a: PDFAnnotation, to angle: CGFloat) {
        let angle = TurnGeometry.normalised(angle)
        if let t = a as? TurnedTextBox {
            setTurnedGeometry(t, box: t.unturnedBox, angle: angle, actionName: "Rotate")
        } else if angle != 0 {
            let t = TurnedTextBox(copying: a, box: a.bounds, angle: angle)
            replace(a, with: t, actionName: "Rotate")
            selectedAnnotation = t
        }
    }

    /// Sets a text box's line spacing. An ordinary text box becomes one the
    /// app draws itself (a `TurnedTextBox` that isn't turned), since PDFKit
    /// can't space lines.
    func setLineSpacing(_ a: PDFAnnotation, to value: CGFloat) {
        let v = max(0.5, min(4, (value * 100).rounded() / 100))
        guard abs(v - a.lineSpacing) > 0.001 else { return }
        if let t = a as? TurnedTextBox {
            let old = t.lineSpacing
            t.setValue(NSNumber(value: Double(v)), forAnnotationKey: .editorLineSpacing)
            undoManager?.registerUndo(withTarget: self) { $0.setLineSpacing(t, to: old) }
            undoManager?.setActionName("Line Spacing")
            if let page = t.page { pdfView?.annotationsChanged(on: page) }
            changed()
        } else {
            let t = TurnedTextBox(copying: a, box: a.bounds, angle: 0)
            t.setValue(NSNumber(value: Double(v)), forAnnotationKey: .editorLineSpacing)
            replace(a, with: t, actionName: "Line Spacing")
            selectedAnnotation = t
        }
    }

    /// Sets a turned box's unturned box and angle, with undo.
    func setTurnedGeometry(_ a: TurnedTextBox, box: CGRect, angle: CGFloat, actionName: String) {
        let oldBox = a.unturnedBox, oldAngle = a.turn
        guard oldBox != box || oldAngle != angle else { return }
        a.setGeometry(box: box, angle: angle)
        undoManager?.registerUndo(withTarget: self) { $0.setTurnedGeometry(a, box: oldBox, angle: oldAngle, actionName: actionName) }
        undoManager?.setActionName(actionName)
        if let page = a.page { pdfView?.annotationsChanged(on: page) }
        changed()
    }
}
