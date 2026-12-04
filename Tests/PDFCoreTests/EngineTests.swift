import Testing
import Foundation
import PDFKit
import CoreText
import AppKit
@testable import PDFCore

// MARK: - Fixtures

/// A two-line page typeset by Core Text, the way most Mac apps make PDFs
/// (subsetted TrueType fonts that contain only the glyphs used).
func makeCoreTextPDF() -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    func draw(_ s: String, _ font: String, _ size: CGFloat, _ y: CGFloat) {
        let attr = NSAttributedString(string: s, attributes: [.font: NSFont(name: font, size: size)!])
        ctx.textPosition = CGPoint(x: 72, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
    }
    draw("Hello World quick brown", "Times-Roman", 24, 700)
    draw("Second line in Avenir", "Avenir-Book", 14, 650)
    draw("Total: $1,234.56", "Helvetica", 12, 600)
    ctx.endPDFPage()
    ctx.closePDF()
    return data as Data
}

/// A hand-written PDF with unembedded standard fonts, Td/T*/'/" operators,
/// text inside a form XObject and an uncompressed content stream.
func makeHandWrittenPDF() -> Data {
    let content = """
    BT /F1 18 Tf 72 720 Td 20 TL (Invoice number 1001) Tj T* (Second row) Tj ET
    BT /F1 12 Tf 72 600 Td [(Kern)-120(ed )-30(text)] TJ ET
    BT /F1 12 Tf 14 TL 72 560 Td (Quoted line) ' 2 0.5 (Double quoted) " ET
    q 1 0 0 1 300 400 cm /X1 Do Q
    q 50 0 0 50 400 100 cm /Im1 Do Q
    BT /F1 10 Tf 72 300 Td (After everything) Tj ET
    """
    let form = "BT /F1 11 Tf 0 0 Td (Inside a form) Tj ET"
    var objs: [String] = []
    objs.append("<< /Type /Catalog /Pages 2 0 R >>")
    objs.append("<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> /XObject << /X1 6 0 R /Im1 7 0 R >> >> >>")
    objs.append("<< /Type /Page /Parent 2 0 R /Contents 4 0 R >>")
    objs.append("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream")
    objs.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    objs.append("<< /Type /XObject /Subtype /Form /BBox [0 0 200 50] /Resources << /Font << /F1 5 0 R >> >> /Length \(form.utf8.count) >>\nstream\n\(form)\nendstream")
    objs.append("<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Length 4 >>\nstream\n\u{0}\u{7F}\u{7F}\u{0}\nendstream")
    var out = "%PDF-1.4\n"
    var offsets: [Int] = []
    for (i, o) in objs.enumerated() {
        offsets.append(out.utf8.count)
        out += "\(i + 1) 0 obj\n\(o)\nendobj\n"
    }
    let xref = out.utf8.count
    out += "xref\n0 \(objs.count + 1)\n0000000000 65535 f \n"
    for o in offsets { out += String(format: "%010d 00000 n \n", o) }
    out += "trailer\n<< /Size \(objs.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    return out.data(using: .isoLatin1)!
}

/// The app edits a page by saving it alone through PDFKit; do the same here.
func isolate(_ data: Data, page index: Int = 0) -> Data {
    let doc = PDFDocument(data: data)!
    let copy = doc.page(at: index)!.copy() as! PDFPage
    for a in copy.annotations { copy.removeAnnotation(a) }
    let single = PDFDocument()
    single.insert(copy, at: 0)
    return single.dataRepresentation()!
}

func pageText(_ data: Data) -> String {
    PDFDocument(data: data)?.page(at: 0)?.string ?? ""
}

// MARK: - Parsing

@Test func parsesCoreTextLines() throws {
    let page = try EditablePage(data: isolate(makeCoreTextPDF()))
    let texts = page.lines.map(\.text)
    #expect(texts == ["Hello World quick brown", "Second line in Avenir", "Total: $1,234.56"])
    #expect(abs(page.lines[0].visualFontSize - 24) < 0.01)
    #expect(abs(page.lines[1].visualFontSize - 14) < 0.01)
    let b = page.lines[0].bounds
    #expect(abs(b.minX - 72) < 0.5)
    #expect(b.minY < 700 && b.maxY > 700 + 12)
}

@Test func parsesHandWrittenOperators() throws {
    let page = try EditablePage(data: makeHandWrittenPDF())
    let texts = page.lines.map(\.text)
    #expect(texts.contains("Invoice number 1001"))
    #expect(texts.contains("Second row"))
    #expect(texts.contains("Kern ed text") || texts.contains("Kerned text"))
    #expect(texts.contains("Quoted line"))
    #expect(texts.contains("Double quoted"))
    #expect(texts.contains("Inside a form"))
    #expect(texts.contains("After everything"))
    #expect(page.images.count == 1)
    let form = page.lines.first { $0.text == "Inside a form" }!
    #expect(abs(form.bounds.minX - 300) < 0.5)
    #expect(abs(page.images[0].bounds.minX - 400) < 0.01)
    #expect(abs(page.images[0].bounds.width - 50) < 0.01)
}

// MARK: - Editing

@Test func editWithGlyphsAlreadyInFont() throws {
    let page = try EditablePage(data: isolate(makeCoreTextPDF()))
    let other = page.lines[1].bounds
    let out = try page.apply(TextEdit(text: "Hello brown World"), to: page.lines[0])
    let text = pageText(out)
    #expect(text.contains("Hello brown World"))
    #expect(!text.contains("quick"))
    // The original subset font was reused: no new font resource added.
    let reread = try EditablePage(data: out)
    #expect(reread.lines[0].text == "Hello brown World")
    #expect(reread.lines[0].font.baseFont == "Times-Roman")
    #expect(!PDFSerializer.string(.dict(reread.page.resources)).contains("FEd"))
    // Later content did not move.
    #expect(reread.lines[1].text == "Second line in Avenir")
    #expect(abs(reread.lines[1].bounds.minX - other.minX) < 0.01)
    #expect(abs(reread.lines[1].bounds.minY - other.minY) < 0.01)
}

@Test func editNeedingNewGlyphsEmbedsMatchingFont() throws {
    let page = try EditablePage(data: isolate(makeCoreTextPDF()))
    let out = try page.apply(TextEdit(text: "Quarterly Zebra Jump — naïve café"), to: page.lines[1])
    let text = pageText(out)
    #expect(text.contains("Quarterly Zebra Jump"))
    #expect(text.contains("café"), "\(text.debugDescription)")
    #expect(!text.contains("Second line"))
    let reread = try EditablePage(data: out)
    let line = reread.lines.first { $0.text.contains("Zebra") }!
    #expect(line.font.baseFont == "Avenir-Book")
    #expect(abs(line.visualFontSize - 14) < 0.01)
    #expect(abs(line.bounds.minX - 72) < 0.5)
    // Survives a PDFKit save, as it will in the app.
    let resaved = PDFDocument(data: out)!.dataRepresentation()!
    #expect(pageText(resaved).contains("Zebra"))
}

@Test func editStyleMoveAndDelete() throws {
    let page = try EditablePage(data: isolate(makeCoreTextPDF()))
    let line = page.lines[2]
    let before = line.bounds
    var edit = TextEdit()
    edit.visualFontSize = 20
    edit.color = RGBColor(r: 1, g: 0, b: 0)
    edit.offset = CGSize(width: 100, height: -50)
    let out = try page.apply(edit, to: line)
    let reread = try EditablePage(data: out)
    let moved = reread.lines.first { $0.text == "Total: $1,234.56" }!
    #expect(abs(moved.visualFontSize - 20) < 0.01)
    #expect(moved.color == RGBColor(r: 1, g: 0, b: 0))
    #expect(abs(moved.baselineStart.x - (line.baselineStart.x + 100)) < 0.01)
    #expect(abs(moved.baselineStart.y - (line.baselineStart.y - 50)) < 0.01)
    #expect(before != moved.bounds)
    // Other lines keep their colour.
    #expect(reread.lines[0].color == .black)

    let deleted = try reread.delete(moved)
    #expect(!pageText(deleted).contains("Total"))
    #expect(pageText(deleted).contains("Hello World"))
}

@Test func editHandWrittenKeepsFollowingTextInPlace() throws {
    let page = try EditablePage(data: makeHandWrittenPDF())
    let positions = Dictionary(uniqueKeysWithValues: page.lines.map { ($0.text, $0.baselineStart) })
    for target in ["Invoice number 1001", "Quoted line", "Double quoted", "Inside a form"] {
        let line = page.lines.first { $0.text == target }!
        let out = try page.apply(TextEdit(text: "Changed é \(target.count)"), to: line)
        let reread = try EditablePage(data: out)
        #expect(reread.lines.contains { $0.text == "Changed é \(target.count)" }, "edit of \(target)")
        for l in reread.lines where !l.text.hasPrefix("Changed") {
            let p = positions[l.text]
            #expect(p != nil, "unexpected line \(l.text)")
            if let p {
                #expect(abs(p.x - l.baselineStart.x) < 0.01 && abs(p.y - l.baselineStart.y) < 0.01, "\(l.text) moved after editing \(target)")
            }
        }
    }
}

@Test func addTextAndImages() throws {
    let page = try EditablePage(data: isolate(makeCoreTextPDF()))
    let out = try page.addText("Brand new line\nand a second one", at: CGPoint(x: 100, y: 400),
                               fontName: "Georgia", size: 16, color: RGBColor(r: 0, g: 0, b: 1))
    let reread = try EditablePage(data: out)
    let added = reread.lines.first { $0.text == "Brand new line" }
    #expect(added != nil)
    #expect(abs((added?.baselineStart.x ?? 0) - 100) < 0.01)
    #expect(reread.lines.contains { $0.text == "and a second one" })

    // Text added at an angle keeps its start point, reads at that angle, and
    // its second line steps sideways across the page rather than down it.
    let angled = try EditablePage(data: page.addText("Upright\nNext", at: CGPoint(x: 300, y: 200),
        fontName: "Helvetica", size: 12, color: RGBColor(r: 0, g: 0, b: 0), angle: 90))
    let first = angled.lines.first { $0.text == "Upright" }
    #expect(abs((first?.angle ?? 0) - 90) < 0.01)
    #expect(abs((first?.baselineStart.x ?? 0) - 300) < 0.01 && abs((first?.baselineStart.y ?? 0) - 200) < 0.01)
    let second = angled.lines.first { $0.text == "Next" }
    #expect(abs((second?.baselineStart.x ?? 0) - 314.4) < 0.01 && abs((second?.baselineStart.y ?? 0) - 200) < 0.01)

    // A PNG with transparency.
    let img = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { r in
        NSColor.red.withAlphaComponent(0.5).setFill(); r.fill(); return true
    }
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    let png = rep.representation(using: .png, properties: [:])!
    let withImage = try reread.addImage(png, in: CGRect(x: 200, y: 200, width: 80, height: 60))
    let p2 = try EditablePage(data: withImage)
    #expect(p2.images.count == 1)
    #expect(abs(p2.images[0].bounds.minX - 200) < 0.01)

    let moved = try p2.transform(p2.images[0], to: CGRect(x: 10, y: 20, width: 40, height: 30))
    let p3 = try EditablePage(data: moved)
    #expect(abs(p3.images[0].bounds.minX - 10) < 0.01)
    #expect(abs(p3.images[0].bounds.height - 30) < 0.01)
    #expect(PDFDocument(data: moved) != nil)

    let gone = try p3.delete(p3.images[0])
    #expect(try EditablePage(data: gone).images.isEmpty)

    // On a page shown a quarter turn clockwise, the image is drawn a quarter
    // turn anticlockwise so it reads upright: its page-space box is the
    // given rect, and its x axis now runs up the page.
    let turned = try EditablePage(data: try reread.addImage(png, in: CGRect(x: 300, y: 100, width: 60, height: 80), pageRotation: 90))
    let t = turned.images[0]
    #expect(abs(t.bounds.minX - 300) < 0.01 && abs(t.bounds.minY - 100) < 0.01)
    #expect(abs(t.bounds.width - 60) < 0.01 && abs(t.bounds.height - 80) < 0.01)
    #expect(abs(t.ctm.a) < 0.01 && t.ctm.b > 79)
}

@Test func replaceAllAcrossLines() throws {
    let page = try EditablePage(data: makeHandWrittenPDF())
    let r = try page.replaceAll("line", with: "row", caseSensitive: false)
    #expect(r?.count == 1)
    #expect(try EditablePage(data: r!.data).lines.contains { $0.text == "Quoted row" })
}

@Test func filtersRoundTrip() throws {
    let src = Data((0..<5000).map { UInt8(($0 * 7) % 251) })
    #expect(try Filters.flateDecode(Filters.flateEncode(src)) == src)
}

/// Every page of a real-world PDF parses, and a PDFKit-isolated page edits cleanly.
@Test func realWorldPDF() throws {
    let path = "/Library/Application Support/Logi/LGHUB/depots/894854/lua_scripting/G_series_Lua_API.pdf"
    guard FileManager.default.fileExists(atPath: path) else { return }
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let doc = PDFDocument(data: data)!
    var edited = 0
    for i in 0..<min(doc.pageCount, 8) {
        let iso = isolate(data, page: i)
        let page = try EditablePage(data: iso)
        guard let line = page.lines.first(where: { $0.text.count > 5 && $0.notEditableReason == nil && !$0.text.contains("\u{FFFD}") }) else { continue }
        // Extracted text should appear in PDFKit's own text for the page.
        let kit = (doc.page(at: i)?.string ?? "").replacingOccurrences(of: " ", with: "")
        let mine = line.text.replacingOccurrences(of: " ", with: "")
        #expect(kit.contains(mine.prefix(6)), "page \(i): '\(line.text)' not in PDFKit text")
        let out = try page.apply(TextEdit(text: "EDITED Xylophone 42"), to: line)
        #expect(pageText(out).contains("EDITED Xylophone 42"), "page \(i)")
        edited += 1
    }
    #expect(edited > 0)
}

@Test func tabOrderSettingIsReadAndCleared() throws {
    let base = try PDFFile(bytes: [UInt8](makeHandWrittenPDF()))
    let page = base.pages()[0]
    var d = page.dict
    d["Tabs"] = .name("R")
    let update = IncrementalUpdate(file: base)
    update.set(page.ref, .dict(d))
    let withTabs = try PDFFile(bytes: [UInt8](update.serialize()))
    #expect(withTabs.tabOrderSettings() == [0: "R"])

    let cleared = try #require(withTabs.removingTabOrderSettings(onPages: [0]))
    #expect(try PDFFile(bytes: [UInt8](cleared)).tabOrderSettings().isEmpty)
    // Pages without /Tabs need no update.
    #expect(try PDFFile(bytes: [UInt8](cleared)).removingTabOrderSettings(onPages: [0]) == nil)
}
