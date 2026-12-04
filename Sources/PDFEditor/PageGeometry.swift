import PDFKit

/// Converts between page space (the coordinates stored in the PDF) and the
/// page as it is shown: measured from the bottom-left corner of the visible
/// (cropped) page, after the page's rotation. The inspector shows and takes
/// numbers in shown coordinates, so a landscape image on a page rotated a
/// quarter turn reads as wider than it is tall, as it looks on screen.
enum PageGeometry {
    /// Page space → shown coordinates.
    static func shownTransform(for page: PDFPage) -> CGAffineTransform {
        let crop = page.bounds(for: .cropBox)
        let toLocal = CGAffineTransform(translationX: -crop.minX, y: -crop.minY)
        let turn: CGAffineTransform
        switch ((page.rotation / 90) % 4 + 4) % 4 {
        case 1: turn = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: crop.width)
        case 2: turn = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: crop.width, ty: crop.height)
        case 3: turn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: crop.height, ty: 0)
        default: turn = .identity
        }
        return toLocal.concatenating(turn)
    }

    static func shown(_ rect: CGRect, on page: PDFPage) -> CGRect {
        rect.applying(shownTransform(for: page)).standardized
    }

    static func pageSpace(_ rect: CGRect, on page: PDFPage) -> CGRect {
        rect.applying(shownTransform(for: page).inverted()).standardized
    }

    /// A direction or distance given as shown (x right, y up on screen),
    /// expressed in page space.
    static func pageVector(_ v: CGVector, on page: PDFPage) -> CGVector {
        var t = shownTransform(for: page)
        t.tx = 0; t.ty = 0
        let p = CGPoint(x: v.dx, y: v.dy).applying(t.inverted())
        return CGVector(dx: p.x, dy: p.y)
    }

    /// An angle in page space (degrees anticlockwise) as it appears on screen.
    static func shownAngle(_ degrees: Double, on page: PDFPage) -> Double {
        var a = degrees - Double(page.rotation)
        while a <= -180 { a += 360 }
        while a > 180 { a -= 360 }
        return a
    }

    /// The visible page's size as shown.
    static func shownSize(of page: PDFPage) -> CGSize {
        let crop = page.bounds(for: .cropBox)
        return (page.rotation / 90) % 2 != 0 ? CGSize(width: crop.height, height: crop.width) : crop.size
    }
}
