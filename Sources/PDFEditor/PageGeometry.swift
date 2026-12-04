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

    /// The visible page's size as shown.
    static func shownSize(of page: PDFPage) -> CGSize {
        let crop = page.bounds(for: .cropBox)
        return (page.rotation / 90) % 2 != 0 ? CGSize(width: crop.height, height: crop.width) : crop.size
    }
}
