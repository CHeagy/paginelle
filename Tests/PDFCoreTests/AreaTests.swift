import Testing
import Foundation
import CoreGraphics
import AppKit
import PDFKit
@testable import PDFCore

// MARK: - Fixtures

/// A page like a scan with notes on it: a large photo-like JPEG drawn
/// slightly turned, a filled square, and two lines of text.
func makeScanLikePDF(turned: Bool = true) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 600, height: 800)
    let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    // A 300×200 picture: colour bands with a dark disc, saved as JPEG.
    let w = 300, h = 200
    let bmp = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for i in 0..<6 {
        bmp.setFillColor(CGColor(srgbRed: CGFloat(i) / 6, green: 0.6, blue: 1 - CGFloat(i) / 6, alpha: 1))
        bmp.fill(CGRect(x: i * 50, y: 0, width: 50, height: h))
    }
    bmp.setFillColor(CGColor(gray: 0.1, alpha: 1))
    bmp.fillEllipse(in: CGRect(x: 110, y: 50, width: 80, height: 80))
    let jpeg = NSBitmapImageRep(cgImage: bmp.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.95])!
    let image = CGImage(jpegDataProviderSource: CGDataProvider(data: jpeg as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    ctx.saveGState()
    ctx.translateBy(x: 100, y: 400)
    if turned { ctx.rotate(by: 0.015) }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: 300, height: 200))
    ctx.restoreGState()
    ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
    ctx.fill(CGRect(x: 420, y: 150, width: 60, height: 60))
    func draw(_ s: String, _ size: CGFloat, _ p: CGPoint) {
        let attr = NSAttributedString(string: s, attributes: [.font: NSFont(name: "Helvetica", size: size)!])
        ctx.textPosition = p
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
    }
    draw("Inside the picture", 14, CGPoint(x: 150, y: 470))
    draw("Far away caption", 12, CGPoint(x: 72, y: 100))
    ctx.endPDFPage()
    ctx.closePDF()
    return data as Data
}

/// The page rendered at one pixel per point: RGBA, top row first.
func render(_ data: Data) -> (pixels: [UInt8], width: Int, height: Int) {
    let doc = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
    let page = doc.page(at: 1)!
    let box = page.getBoxRect(.mediaBox)
    let w = Int(box.width.rounded()), h = Int(box.height.rounded())
    var px = [UInt8](repeating: 0, count: w * h * 4)
    px.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(page)
    }
    return (px, w, h)
}

/// The colour at a page point (y up from the bottom of the rendered box).
func colour(_ r: (pixels: [UInt8], width: Int, height: Int), _ x: Int, _ y: Int) -> (Int, Int, Int) {
    let row = r.height - 1 - y
    let k = (row * r.width + x) * 4
    return (Int(r.pixels[k]), Int(r.pixels[k + 1]), Int(r.pixels[k + 2]))
}

func isWhite(_ c: (Int, Int, Int)) -> Bool { c.0 > 245 && c.1 > 245 && c.2 > 245 }

func close(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ tol: Int = 12) -> Bool {
    abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol
}

// MARK: - Tests

@Test func interpreterFindsPaths() throws {
    let page = try EditablePage(data: isolate(makeScanLikePDF()))
    #expect(page.paths.contains { !$0.clips && abs($0.bounds.minX - 420) < 0.5 && abs($0.bounds.width - 60) < 0.5 })
    #expect(page.images.count == 1)
    #expect(page.images[0].xobject != nil)
}

@Test func eraseAreaCutsPixelsAndText() throws {
    let data = isolate(makeScanLikePDF())
    let page = try EditablePage(data: data)
    let before = render(data)
    // The disc (about 210...290, 450...530) and the text over the picture.
    let area = CGRect(x: 140, y: 440, width: 160, height: 100)
    let out = try page.eraseArea(area)
    let after = render(out)
    #expect(isWhite(colour(after, 250, 490)))           // the disc is gone
    #expect(close(colour(after, 120, 420), colour(before, 120, 420)))   // the rest of the picture stays
    #expect(close(colour(after, 450, 180), colour(before, 450, 180)))   // the square stays
    let edited = try EditablePage(data: out)
    #expect(!edited.lines.contains { $0.text.contains("Inside") })
    #expect(edited.lines.contains { $0.text.contains("Far away") })
    // The cut-out pixels are gone from the image, not hidden: the rest is
    // the same JPEG with a soft mask, and nothing else draws the disc.
    #expect(edited.images.count == 1)
}

@Test func moveAreaSplitsTheImage() throws {
    let data = isolate(makeScanLikePDF())
    let page = try EditablePage(data: data)
    let before = render(data)
    let area = CGRect(x: 140, y: 440, width: 160, height: 100)
    let out = try page.moveArea(area, by: CGVector(dx: 0, dy: -300))
    let after = render(out)
    #expect(isWhite(colour(after, 250, 490)))
    // The disc now sits 300 pt lower, over what was blank page.
    #expect(close(colour(after, 250, 190), colour(before, 250, 490), 20))
    #expect(close(colour(after, 160, 150), colour(before, 160, 450), 20))
    let edited = try EditablePage(data: out)
    #expect(edited.images.count == 2)
    let piece = try #require(edited.images.first { $0.bounds.maxY < 300 })
    #expect(piece.bounds.width < 170 && piece.bounds.height < 110)
    let moved = try #require(edited.lines.first { $0.text.contains("Inside") })
    #expect(abs(moved.baselineStart.y - 170) < 0.5)
    // The square was wholly outside and stays.
    #expect(close(colour(after, 450, 180), colour(before, 450, 180)))
}

@Test func moveAreaMovesWholeShapesAndClipsPartOnes() throws {
    let data = isolate(makeScanLikePDF(turned: false))
    let page = try EditablePage(data: data)
    // Half of the square: 420...450.
    let out = try page.moveArea(CGRect(x: 400, y: 130, width: 50, height: 100), by: CGVector(dx: 0, dy: 300))
    let after = render(out)
    #expect(isWhite(colour(after, 430, 180)))
    #expect(!isWhite(colour(after, 470, 180)))
    #expect(!isWhite(colour(after, 430, 480)))
    #expect(isWhite(colour(after, 470, 480)))
    // The whole square moves when the area holds it all.
    let out2 = try page.moveArea(CGRect(x: 400, y: 130, width: 100, height: 100), by: CGVector(dx: -300, dy: 0))
    let after2 = render(out2)
    #expect(isWhite(colour(after2, 450, 180)))
    #expect(!isWhite(colour(after2, 150, 180)))
}

@Test func extractAreaKeepsOnlyTheArea() throws {
    let data = isolate(makeScanLikePDF())
    let page = try EditablePage(data: data)
    let before = render(data)
    let area = CGRect(x: 140, y: 440, width: 160, height: 100)
    let out = try page.extractArea(area)
    let file = try PDFFile(data: out)
    let info = try #require(file.pages().first)
    #expect(info.mediaBox == area)
    let piece = render(out)
    #expect(piece.width == 160 && piece.height == 100)
    #expect(close(colour(piece, 110, 50), colour(before, 250, 490), 20))
    let edited = try EditablePage(data: out)
    #expect(edited.lines.count == 1)
    #expect(edited.images.count == 1)
    #expect(edited.images[0].bounds.width < 170)
}

@Test func placePageDrawsAnotherPDF() throws {
    let data = isolate(makeScanLikePDF())
    let piece = try EditablePage(data: data).extractArea(CGRect(x: 140, y: 440, width: 160, height: 100))
    let blank = isolate(makeCoreTextPDF())
    let out = try EditablePage(data: blank).placePage(of: piece, transform: CGAffineTransform(translationX: 0, y: -400))
    let after = render(out)
    #expect(!isWhite(colour(after, 250, 90)))
    let edited = try EditablePage(data: out)
    #expect(edited.lines.contains { $0.text.contains("Inside") })
    #expect(edited.images.count == 1)
}

@Test func rotateTextAndImage() throws {
    let data = isolate(makeScanLikePDF(turned: false))
    let page = try EditablePage(data: data)
    let line = try #require(page.lines.first { $0.text.contains("Far away") })
    let centre = CGPoint(x: line.bounds.midX, y: line.bounds.midY)
    let out = try page.apply(TextEdit(rotation: 90), to: line)
    let turned = try #require(try EditablePage(data: out).lines.first { $0.text.contains("Far away") })
    #expect(abs(turned.angle - 90) < 0.01)
    #expect(abs(turned.bounds.midX - centre.x) < 1 && abs(turned.bounds.midY - centre.y) < 1)

    let img = page.images[0]
    let c = CGPoint(x: img.bounds.midX, y: img.bounds.midY)
    let t = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(rotationAngle: .pi / 6))
        .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
    let rotated = try EditablePage(data: page.transform(img, by: t)).images[0]
    #expect(abs(rotated.angle - 30) < 0.01)
    #expect(abs(rotated.bounds.midX - c.x) < 0.5)
}

/// What Copy and Paste in the app do: the copied area is rewritten by PDFKit
/// (dropping the rest of the page), then drawn centred on a point of another
/// page.
@Test func copiedAreaPastesOntoAnotherPage() throws {
    let data = isolate(makeScanLikePDF())
    let raw = try EditablePage(data: data).extractArea(CGRect(x: 140, y: 440, width: 160, height: 100))
    let compact = try #require(PDFDocument(data: raw)?.dataRepresentation())
    #expect(compact.count < raw.count)
    let source = try #require(try PDFFile(data: compact).pages().first)
    #expect(abs(source.cropBox.width - 160) < 0.5 && abs(source.cropBox.height - 100) < 0.5)

    let target = CGPoint(x: 300, y: 200)
    let t = CGAffineTransform(translationX: -source.cropBox.midX, y: -source.cropBox.midY)
        .concatenating(CGAffineTransform(translationX: target.x, y: target.y))
    let out = try EditablePage(data: isolate(makeCoreTextPDF())).placePage(of: compact, transform: t)
    let after = render(out)
    #expect(!isWhite(colour(after, 300, 200)))
    #expect(isWhite(colour(after, 300, 320)))
    #expect(try EditablePage(data: out).lines.contains { $0.text.contains("Inside") })
}

/// PDFKit writes the /DA of a text box added to an opened file as an escaped
/// name; the repair writes it back as a string so the font survives.
@Test func repairsTextBoxFontsPDFKitMangles() throws {
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let blank = NSMutableData()
    let ctx = CGContext(consumer: CGDataConsumer(data: blank)!, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil); ctx.endPDFPage(); ctx.closePDF()
    var data = blank as Data
    // Two saves, as the bug escapes the name again each time.
    for _ in 0..<2 {
        let doc = try #require(PDFDocument(data: data))
        let a = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 60, height: 20), forType: .freeText, withProperties: nil)
        a.contents = "120"
        a.font = NSFont(name: "ArialMT", size: 10)
        doc.page(at: 0)!.addAnnotation(a)
        data = try #require(doc.dataRepresentation())
    }
    let mangled = try PDFFile(data: data)
    let fixed = try #require(mangled.repairingAppearanceStrings())
    let doc = try #require(PDFDocument(data: fixed))
    let fonts = doc.page(at: 0)!.annotations.compactMap { $0.font }
    #expect(fonts.count == 2)
    #expect(fonts.allSatisfy { $0.fontName == "ArialMT" && $0.pointSize == 10 })
    #expect(try PDFFile(data: fixed).repairingAppearanceStrings() == nil)
    #expect(PDFFile.appearanceString(fromName: "ArialMT#2010#20Tf#200#20g") == "/ArialMT 10 Tf 0 g")
    #expect(PDFFile.appearanceString(fromName: "Helvetica") == nil)
}

// MARK: - Encryption settings

/// A blank page, encrypted by PDFKit with an owner password and these permissions.
private func encryptedPDF(permissions: UInt, openPassword: String? = nil) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 200, height: 200)
    let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil); ctx.endPDFPage(); ctx.closePDF()
    var options: [PDFDocumentWriteOption: Any] = [.ownerPasswordOption: "owner", .accessPermissionsOption: permissions]
    if let openPassword { options[.userPasswordOption] = openPassword }
    return PDFDocument(data: data as Data)!.dataRepresentation(options: options)!
}

@Test func readsEncryptionPermissionsWithoutPassword() throws {
    #expect(EncryptionInfo.of([UInt8](makeScanLikePDF())) == nil)

    let none = try #require(EncryptionInfo.of([UInt8](encryptedPDF(permissions: 0, openPassword: "open"))))
    #expect(!none.allowsPrinting && !none.allowsChanges && !none.allowsCopying && !none.allowsCommenting)
    #expect(!none.allowsFormFilling && !none.allowsAccessibility && !none.allowsPageAssembly)

    let all = try #require(EncryptionInfo.of([UInt8](encryptedPDF(permissions: 0xFF))))
    #expect(all.allowsEverything)

    // PDFKit's bits: low-resolution printing, form filling, accessibility.
    let some = try #require(EncryptionInfo.of([UInt8](encryptedPDF(permissions: 1 | 1 << 7 | 1 << 5))))
    #expect(some.allowsPrinting && !some.allowsHighQualityPrinting)
    #expect(some.allowsFormFilling && !some.allowsCommenting && !some.allowsChanges)
    #expect(some.allowsAccessibility && !some.allowsCopying && !some.allowsPageAssembly)
    #expect(!some.allowsEverything)

    // Changes take in comments, forms and pages; copying takes in accessibility.
    let changes = try #require(EncryptionInfo.of([UInt8](encryptedPDF(permissions: 1 << 2 | 1 << 4))))
    #expect(changes.allowsChanges && changes.allowsCommenting && changes.allowsFormFilling && changes.allowsPageAssembly)
    #expect(changes.allowsCopying && changes.allowsAccessibility && !changes.allowsPrinting)
}

/// PDFKit leaves /Length out of font files it embeds when it redraws a text
/// box read from a file; saving fills them back in.
@Test func repairsMissingStreamLengths() throws {
    let doc = PDFDocument()
    doc.insert(PDFPage(), at: 0)
    let box = PDFAnnotation(bounds: CGRect(x: 100, y: 500, width: 200, height: 120), forType: .freeText, withProperties: nil)
    box.contents = "First\nSecond"
    box.font = NSFont(name: "Helvetica", size: 15)
    box.color = .lightGray
    doc.page(at: 0)!.addAnnotation(box)
    let first = try #require(doc.dataRepresentation())
    let reopened = try #require(PDFDocument(data: first))
    let a = try #require(reopened.page(at: 0)?.annotations.first)
    a.removeValue(forAnnotationKey: PDFAnnotationKey(rawValue: "/AP"))
    a.alignment = .center
    a.contents = "First\nSecond\nThird"
    let written = try #require(reopened.dataRepresentation())

    let file = try PDFFile(data: written)
    let repaired = try #require(file.repairingStreamLengths(), "PDFKit wrote every length; nothing to test")
    // Reading the repaired file finds nothing left to repair, and it still
    // reads as the same document.
    #expect(try PDFFile(data: repaired).repairingStreamLengths() == nil)
    let check = try #require(PDFDocument(data: repaired))
    #expect(check.page(at: 0)?.annotations.first?.contents == "First\nSecond\nThird")
    #expect(check.page(at: 0)?.annotations.first?.alignment == .center)
}

// MARK: - Paragraphs

/// A note in a table cell: three wrapped lines of Helvetica 9 under a
/// bold heading, the second line ending in a hyphenated reference, and a
/// rule on each side.
func makeParagraphPDF() -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 400, height: 300)
    let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    ctx.setLineWidth(1)
    ctx.stroke(CGRect(x: 40, y: 100, width: 300, height: 160))
    func draw(_ s: String, _ font: String, _ size: CGFloat, _ y: CGFloat) {
        let f = CTFontCreateWithName(font as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: f]))
        ctx.textPosition = CGPoint(x: 43, y: y)
        CTLineDraw(line, ctx)
    }
    draw("CORRECTIVE ACTION:", "Helvetica-Bold", 7, 250)
    draw("Replaced the left landing light lamp and checked the circuit", "Helvetica", 9, 236)
    draw("per the maintenance manual chapter 33-40-", "Helvetica", 9, 225)
    draw("01. Operational check good.", "Helvetica", 9, 214)
    draw("• Second item on its own line.", "Helvetica", 9, 203)
    ctx.endPDFPage()
    ctx.closePDF()
    return data as Data
}

@Test func findsAndRewrapsParagraph() throws {
    let ep = try EditablePage(data: makeParagraphPDF())
    let middle = try #require(ep.lines.first { $0.text.hasPrefix("per the") })
    let p = ep.paragraph(around: middle)
    #expect(p.rows.count == 4)
    #expect(p.text == "Replaced the left landing light lamp and checked the circuit per the maintenance manual chapter 33-40-01. Operational check good.\n• Second item on its own line.")
    #expect(abs(p.leading - 11) < 0.1)
    // The cell's right rule (x 340), less the same 3 pt the text keeps from the left one.
    #expect(abs(p.wrapWidth - 294) < 1)

    let longer = p.text.replacingOccurrences(of: "left landing light lamp", with: "left and right landing light lamps and the taxi light lamp")
    let out = try EditablePage(data: try ep.apply(text: longer, to: p))
    let rows = out.lines.filter { $0.visualFontSize > 8 }.sorted { $0.baselineStart.y > $1.baselineStart.y }
    #expect(rows.count == 4, "\(rows.map(\.text))")
    // Same font, size, left edge and spacing; every line within the cell.
    for (i, r) in rows.enumerated() {
        #expect(r.font.baseFont.hasSuffix("Helvetica"))
        #expect(abs(r.visualFontSize - 9) < 0.01)
        #expect(abs(r.baselineStart.x - 43) < 0.01)
        #expect(abs(r.baselineStart.y - (236 - 11 * CGFloat(i))) < 0.01)
        #expect(r.bounds.maxX < 340)
    }
    #expect(rows.last?.text == "• Second item on its own line.")
    // "x" isn't in the file's copy of the font, so the whole block is set in
    // the stand-in; every line must still read back as typed.
    #expect(rows.map(\.text).joined(separator: " ").replacingOccurrences(of: " • ", with: "\n• ") == longer)
    // The heading isn't part of it and stays put.
    #expect(out.lines.contains { $0.text == "CORRECTIVE ACTION:" })
    let again = out.paragraph(around: rows[0])
    #expect(again.text == longer, "\(again.text)")
}

@Test func recognisesListItems() {
    #expect(EditablePage.startsListItem("• item"))
    #expect(EditablePage.startsListItem("2. next"))
    #expect(!EditablePage.startsListItem("Removed the"))
}
