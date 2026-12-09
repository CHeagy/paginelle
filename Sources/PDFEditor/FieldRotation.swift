import AppKit
import PDFKit
import ObjectiveC

// Turned text fields.
//
// A form field turns in quarter turns, set by /MK /R in the file. Acrobat and
// browsers draw the field turned, and keep it turned when someone types in it.
// PDFKit keeps the setting but draws the field upright, squeezing the text
// into the turned shape. So the app draws turned text fields itself (PDFKit's
// own upright look, turned), and on saving gives each one an appearance that
// draws it turned, for apps that show the file's appearance.

extension PDFAnnotation {
    /// Quarter turns of a field, in degrees anticlockwise: 0, 90, 180 or 270.
    var fieldTurn: Int {
        let r = (value(forAnnotationKey: .widgetAppearanceDictionary) as? PDFAppearanceCharacteristics)?.rotation ?? 0
        return ((r / 90) % 4 + 4) % 4 * 90
    }

    /// Text fields can be turned (in quarter turns).
    var canTurnField: Bool { isWidget && widgetFieldType == .text }

    /// The field's box before turning: its rectangle, with width and height
    /// swapped when it lies on its side.
    var unturnedFieldBox: CGRect {
        let b = bounds
        guard (fieldTurn / 90) % 2 != 0 else { return b }
        return CGRect(x: b.midX - b.height / 2, y: b.midY - b.width / 2, width: b.height, height: b.width)
    }

    /// Sets /MK /R, keeping the field's other appearance settings.
    func setFieldTurn(_ degrees: Int) {
        let mk = (value(forAnnotationKey: .widgetAppearanceDictionary) as? PDFAppearanceCharacteristics) ?? PDFAppearanceCharacteristics()
        mk.rotation = ((degrees / 90) % 4 + 4) % 4 * 90
        setValue(mk, forAnnotationKey: .widgetAppearanceDictionary)
    }

    /// An upright stand-in for a turned text field: the same field, the size
    /// of its unturned box, without the file's own (turned) appearance.
    fileprivate func uprightFieldCopy() -> PDFAnnotation? {
        guard let copy = copy() as? PDFAnnotation else { return nil }
        copy.bounds = unturnedFieldBox
        copy.removeValue(forAnnotationKey: PDFAnnotationKey(rawValue: "/AP"))
        copy.removeValue(forAnnotationKey: PDFAnnotationKey(rawValue: "/AS"))
        copy.setFieldTurn(0)
        return copy
    }

    /// Draws a turned text field (see `FieldRotation.install`).
    @objc fileprivate func pe_turnedFieldDraw(with box: PDFDisplayBox, in context: CGContext) {
        // After the swap this name runs PDFKit's own drawing.
        guard canTurnField, fieldTurn != 0, let upright = uprightFieldCopy() else {
            return pe_turnedFieldDraw(with: box, in: context)
        }
        let b = bounds
        context.saveGState()
        context.translateBy(x: b.midX, y: b.midY)
        context.rotate(by: CGFloat(fieldTurn) * .pi / 180)
        context.translateBy(x: -b.midX, y: -b.midY)
        upright.pe_turnedFieldDraw(with: box, in: context)
        context.restoreGState()
    }

    /// A one-page PDF the size of the unturned field that draws it upright.
    fileprivate func uprightFieldPDF() -> Data? {
        guard let upright = uprightFieldCopy() else { return nil }
        let r = upright.bounds
        var media = CGRect(origin: .zero, size: r.size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &media, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        upright.pe_turnedFieldDraw(with: .mediaBox, in: ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }
}

enum FieldRotation {
    /// Routes PDFKit's annotation drawing through `pe_turnedFieldDraw`, which
    /// turns quarter-turned text fields and leaves everything else to PDFKit.
    static let install: Void = {
        guard let original = class_getInstanceMethod(PDFAnnotation.self, #selector(PDFAnnotation.draw(with:in:))),
              let turned = class_getInstanceMethod(PDFAnnotation.self, #selector(PDFAnnotation.pe_turnedFieldDraw(with:in:))) else { return }
        method_exchangeImplementations(original, turned)
    }()

    /// Gives every turned box and field a saved identity, unique in the
    /// document (a copied field would otherwise share its original's), so the
    /// save pass can find it in what PDFKit writes.
    static func prepareForSave(_ pdf: PDFDocument) {
        var seen = Set<String>()
        for i in 0..<pdf.pageCount {
            for a in pdf.page(at: i)?.annotations ?? [] where a is TurnedTextBox || (a.canTurnField && a.fieldTurn != 0) {
                var id = a.value(forAnnotationKey: .editorID) as? String
                if id == nil || seen.contains(id!) {
                    id = UUID().uuidString
                    a.setValue(id! as NSString, forAnnotationKey: .editorID)
                }
                seen.insert(id!)
            }
        }
    }

    /// Appearances for every turned text field, for `PDFFile.settingAppearances`.
    static func appearances(in pdf: PDFDocument) -> [String: (pdf: Data, matrix: CGAffineTransform)] {
        var out: [String: (pdf: Data, matrix: CGAffineTransform)] = [:]
        for i in 0..<pdf.pageCount {
            for a in pdf.page(at: i)?.annotations ?? [] where a.canTurnField && a.fieldTurn != 0 {
                guard let id = a.value(forAnnotationKey: .editorID) as? String, let data = a.uprightFieldPDF() else { continue }
                out[id] = (data, CGAffineTransform(rotationAngle: CGFloat(a.fieldTurn) * .pi / 180))
            }
        }
        return out
    }
}

extension EditorController {
    /// Turns a text field by a number of quarter turns (`degrees` is rounded
    /// to one), about its middle.
    func turnField(_ a: PDFAnnotation, by degrees: Int) {
        let quarters = Int((Double(degrees) / 90).rounded())
        guard a.canTurnField, quarters % 4 != 0 else { return }
        let b = a.bounds
        let box = quarters % 2 != 0
            ? CGRect(x: b.midX - b.height / 2, y: b.midY - b.width / 2, width: b.height, height: b.width)
            : b
        setFieldGeometry(a, turn: a.fieldTurn + quarters * 90, bounds: box)
    }

    private func setFieldGeometry(_ a: PDFAnnotation, turn: Int, bounds: CGRect) {
        let oldTurn = a.fieldTurn, oldBounds = a.bounds
        a.setFieldTurn(turn)
        a.bounds = bounds
        undoManager?.registerUndo(withTarget: self) { $0.setFieldGeometry(a, turn: oldTurn, bounds: oldBounds) }
        undoManager?.setActionName("Rotate Field")
        if let page = a.page { pdfView?.annotationsChanged(on: page) }
        changed()
    }
}
