import AppKit
import PDFKit

/// Builds new annotations and form fields with sensible defaults.
enum AnnotationFactory {
    static func make(_ tool: Tool, in rect: CGRect, controller c: EditorController) -> PDFAnnotation? {
        switch tool {
        case .textBox:
            let a = PDFAnnotation(bounds: rect, forType: .freeText, withProperties: nil)
            a.font = NSFont(name: "Helvetica", size: c.textBoxFontSize) ?? .systemFont(ofSize: c.textBoxFontSize)
            a.fontColor = .black
            a.color = .clear
            a.contents = ""
            a.alignment = .left
            let b = PDFBorder(); b.lineWidth = 0
            a.border = b
            return a
        case .rectangle, .oval:
            let a = PDFAnnotation(bounds: rect, forType: tool == .rectangle ? .square : .circle, withProperties: nil)
            a.color = c.strokeColor
            a.interiorColor = c.fillColor
            let b = PDFBorder(); b.lineWidth = c.lineWidth
            a.border = b
            return a
        case .link:
            let a = PDFAnnotation(bounds: rect, forType: .link, withProperties: nil)
            a.url = URL(string: "https://")
            let b = PDFBorder(); b.lineWidth = 0
            a.border = b
            return a
        case .textField, .textArea:
            let a = widget(rect, .text, name: c.uniqueFieldName("Text"))
            a.widgetStringValue = ""
            a.isMultiline = tool == .textArea
            let size = tool == .textArea ? 11 : max(8, min(12, rect.height * 0.6))
            a.font = NSFont(name: "Helvetica", size: size) ?? .systemFont(ofSize: size)
            a.fontColor = .black
            a.alignment = .left
            return a
        case .checkbox:
            let a = widget(rect, .button, name: c.uniqueFieldName("Checkbox"))
            a.widgetControlType = .checkBoxControl
            a.buttonWidgetStateString = "Yes"
            a.buttonWidgetState = .offState
            return a
        case .radio:
            let a = widget(rect, .button, name: c.uniqueFieldName("Radio Group"))
            a.widgetControlType = .radioButtonControl
            a.buttonWidgetStateString = "Choice1"
            a.buttonWidgetState = .offState
            return a
        case .dropdown, .listBox:
            let a = widget(rect, .choice, name: c.uniqueFieldName(tool == .dropdown ? "Dropdown" : "List"))
            a.isListChoice = tool == .listBox
            a.choices = ["Option 1", "Option 2", "Option 3"]
            a.widgetStringValue = "Option 1"
            a.font = NSFont(name: "Helvetica", size: 11) ?? .systemFont(ofSize: 11)
            a.fontColor = .black
            return a
        case .button:
            let a = widget(rect, .button, name: c.uniqueFieldName("Button"))
            a.widgetControlType = .pushButtonControl
            a.caption = "Button"
            a.backgroundColor = NSColor(white: 0.88, alpha: 1)
            a.font = NSFont(name: "Helvetica", size: 11) ?? .systemFont(ofSize: 11)
            a.fontColor = .black
            return a
        default:
            return nil
        }
    }

    private static func widget(_ rect: CGRect, _ type: PDFAnnotationWidgetSubtype, name: String) -> PDFAnnotation {
        let a = PDFAnnotation(bounds: rect, forType: .widget, withProperties: nil)
        a.widgetFieldType = type
        a.fieldName = name
        a.backgroundColor = NSColor(calibratedRed: 0.86, green: 0.91, blue: 1, alpha: 1)
        a.color = NSColor(white: 0.45, alpha: 1)
        let b = PDFBorder(); b.lineWidth = 1
        a.border = b
        return a
    }

    static func line(from a: CGPoint, to b: CGPoint, arrow: Bool, controller c: EditorController) -> PDFAnnotation {
        let ann = PDFAnnotation(bounds: .zero, forType: .line, withProperties: nil)
        ann.color = c.strokeColor
        ann.interiorColor = c.strokeColor
        let border = PDFBorder(); border.lineWidth = c.lineWidth
        ann.border = border
        ann.startLineStyle = .none
        ann.endLineStyle = arrow ? .closedArrow : .none
        ann.setAbsoluteLinePoints(a, b)
        return ann
    }

    static func ink(points: [CGPoint], controller c: EditorController) -> PDFAnnotation? {
        guard points.count > 1 else { return nil }
        let pad = c.lineWidth * 2 + 2
        let r = CGRect.enclosing(points).insetBy(dx: -pad, dy: -pad)
        let a = PDFAnnotation(bounds: r, forType: .ink, withProperties: nil)
        a.color = c.strokeColor
        let border = PDFBorder(); border.lineWidth = c.lineWidth
        a.border = border
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: CGPoint(x: points[0].x - r.minX, y: points[0].y - r.minY))
        for p in points.dropFirst() { path.line(to: CGPoint(x: p.x - r.minX, y: p.y - r.minY)) }
        a.add(path)
        return a
    }

    /// A copy of an ink annotation with its paths scaled into a new rectangle.
    static func scaledInk(_ a: PDFAnnotation, to r: CGRect) -> PDFAnnotation {
        let old = a.bounds
        let n = PDFAnnotation(bounds: r, forType: .ink, withProperties: nil)
        n.color = a.color
        n.border = a.border
        n.contents = a.contents
        let sx = r.width / max(old.width, 0.01), sy = r.height / max(old.height, 0.01)
        for p in a.paths ?? [] {
            let copy = p.copy() as! NSBezierPath
            copy.transform(using: AffineTransform(scaleByX: sx, byY: sy))
            n.add(copy)
        }
        return n
    }

    static func note(at p: CGPoint) -> PDFAnnotation {
        let a = PDFAnnotation(bounds: CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20), forType: .text, withProperties: nil)
        a.iconType = .comment
        a.color = .systemYellow
        a.contents = ""
        return a
    }

    static func markup(_ tool: Tool, selection: PDFSelection, page: PDFPage, controller c: EditorController) -> PDFAnnotation? {
        let lines = selection.selectionsByLine().map { $0.bounds(for: page) }.filter { $0.width > 0.5 && $0.height > 0.5 }
        guard !lines.isEmpty else { return nil }
        let union = lines.reduce(CGRect.null) { $0.union($1) }
        let type: PDFAnnotationSubtype = tool == .highlight ? .highlight : (tool == .underline ? .underline : .strikeOut)
        let a = PDFAnnotation(bounds: union, forType: type, withProperties: nil)
        a.color = tool == .highlight ? c.highlightColor : c.strokeColor
        var quads: [NSValue] = []
        for l in lines {
            let r = l.offsetBy(dx: -union.minX, dy: -union.minY)
            quads.append(NSValue(point: CGPoint(x: r.minX, y: r.maxY)))
            quads.append(NSValue(point: CGPoint(x: r.maxX, y: r.maxY)))
            quads.append(NSValue(point: CGPoint(x: r.minX, y: r.minY)))
            quads.append(NSValue(point: CGPoint(x: r.maxX, y: r.minY)))
        }
        a.quadrilateralPoints = quads
        return a
    }
}

extension CGRect {
    static func enclosing(_ pts: [CGPoint]) -> CGRect {
        guard let f = pts.first else { return .null }
        var r = CGRect(origin: f, size: .zero)
        for p in pts { r = r.union(CGRect(origin: p, size: .zero)) }
        return r
    }

    static func spanning(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
