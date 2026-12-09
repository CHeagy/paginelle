import AppKit
import PDFKit
import PDFCore

/// Part of a page chosen with the Select Area tool, in page space.
struct AreaSelection {
    let page: PDFPage
    var rect: CGRect
}

/// Select Area: cut, copy, move and delete part of a page's own content
/// (text, images and drawings; annotations and form fields stay where they
/// are), and paste PDF or images onto a page.
extension EditorController {
    /// Moves what is in the selected area by `offset` (page space); the
    /// selection follows it.
    func moveArea(by offset: CGVector) {
        guard let sel = areaSelection, offset != .zero else { return }
        if let np = editContent(of: sel.page, actionName: "Move Selection", { try $0.moveArea(sel.rect, by: offset) }) {
            areaSelection = AreaSelection(page: np, rect: sel.rect.offsetBy(dx: offset.dx, dy: offset.dy))
        }
    }

    func eraseArea(actionName: String = "Delete Selection") {
        guard let sel = areaSelection else { return }
        if editContent(of: sel.page, actionName: actionName, { try $0.eraseArea(sel.rect) }) != nil {
            areaSelection = nil
        }
    }

    /// Puts the selected area on the clipboard as a one-page PDF (and a
    /// picture of it, for apps that only take images).
    @discardableResult
    func copyArea() -> Bool {
        guard let sel = areaSelection, let ep = editablePage(for: sel.page) else { return false }
        do {
            let raw = try ep.extractArea(sel.rect)
            // PDFKit rewrites the file, leaving out the rest of the page
            // that the engine's update still carries.
            guard let doc = PDFDocument(data: raw), let pdf = doc.dataRepresentation() else {
                presentError("The selection couldn't be copied.")
                return false
            }
            let item = NSPasteboardItem()
            item.setData(pdf, forType: .pdf)
            if let page = doc.page(at: 0), let png = AreaSnapshot.png(of: page) { item.setData(png, forType: .png) }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([item])
            return true
        } catch {
            presentError("\(error)")
            return false
        }
    }

    func cutArea() {
        guard copyArea() else { return }
        eraseArea(actionName: "Cut")
    }

    /// Whether the clipboard holds a PDF or an image that can be pasted onto a page.
    var canPasteContent: Bool {
        NSPasteboard.general.availableType(from: [.pdf, .png, .tiff]) != nil
    }

    /// Pastes a PDF (its first page, as vector content) or an image from the
    /// clipboard onto `page`, centred on `center`. A pasted PDF becomes the
    /// area selection, ready to drag into place.
    func pasteContent(on page: PDFPage, at center: CGPoint) {
        let pb = NSPasteboard.general
        if let pdf = pb.data(forType: .pdf), let source = try? PDFFile(data: pdf), let sp = source.pages().first {
            let box = sp.cropBox
            // Turn the content so it looks the same way up on this page as
            // on the one it came from.
            let turn = CGFloat(page.rotation - sp.rotate) * .pi / 180
            let t = CGAffineTransform(translationX: -box.midX, y: -box.midY)
                .concatenating(CGAffineTransform(rotationAngle: turn))
                .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
            if let np = editContent(of: page, actionName: "Paste", { try $0.placePage(of: pdf, transform: t) }) {
                if tool != .selectArea { tool = .selectArea }
                areaSelection = AreaSelection(page: np, rect: box.applying(t))
            }
        } else if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            insertImage(data: data, on: page, center: center)
        } else {
            NSSound.beep()
        }
    }

    // MARK: Rotation

    /// Turns a line of page text about its middle. `degrees` is anticlockwise.
    func rotateLine(_ line: TextLine, on page: PDFPage, by degrees: Double) {
        applyTextEdit(TextEdit(rotation: degrees), to: line, on: page, actionName: "Rotate Text")
    }

    /// Turns an image about its middle. `degrees` is anticlockwise.
    func rotateImage(_ image: ImageItem, on page: PDFPage, by degrees: Double) {
        guard degrees != 0 else { return }
        let c = CGPoint(x: image.bounds.midX, y: image.bounds.midY)
        let t = CGAffineTransform(translationX: -c.x, y: -c.y)
            .concatenating(CGAffineTransform(rotationAngle: degrees * .pi / 180))
            .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
        let target = image.angle + degrees
        if let np = editContent(of: page, actionName: "Rotate Image", { try $0.transform(image, by: t) }),
           let ep = editablePage(for: np) {
            let match = ep.images.min { a, b in
                score(a, c, target) < score(b, c, target)
            }
            if let match { contentSelection = .image(np, match) }
        }
    }

    private func score(_ img: ImageItem, _ c: CGPoint, _ angle: Double) -> Double {
        var da = abs(img.angle - angle).truncatingRemainder(dividingBy: 360)
        if da > 180 { da = 360 - da }
        return hypot(img.bounds.midX - c.x, img.bounds.midY - c.y) + da
    }
}

/// Pictures of page content without PDFKit's annotations.
enum AreaSnapshot {
    /// `rect` of `page` drawn at `scale` pixels per point, transparent where
    /// nothing is drawn.
    static func image(of page: PDFPage, rect: CGRect, scale: CGFloat) -> CGImage? {
        guard let ref = page.pageRef, rect.width > 0, rect.height > 0 else { return nil }
        let s = min(scale, 4000 / max(rect.width, rect.height))
        let w = max(1, Int((rect.width * s).rounded(.up))), h = max(1, Int((rect.height * s).rounded(.up)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: s, y: s)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        ctx.drawPDFPage(ref)
        return ctx.makeImage()
    }

    /// The whole (cropped) page as PNG at twice its size, on white.
    static func png(of page: PDFPage) -> Data? {
        let box = page.bounds(for: .cropBox)
        guard let content = image(of: page, rect: box, scale: 2) else { return nil }
        guard let ctx = CGContext(data: nil, width: content.width, height: content.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let r = CGRect(x: 0, y: 0, width: content.width, height: content.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(r)
        ctx.draw(content, in: r)
        guard let img = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
    }
}
