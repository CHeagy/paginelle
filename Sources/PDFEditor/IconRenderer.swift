import AppKit

/// Draws the app icon (a page with a folded corner, text lines and a pen)
/// into an .iconset folder at build time.
enum IconRenderer {
    static func run(outDir: String) {
        let dir = URL(fileURLWithPath: outDir).appendingPathComponent("AppIcon.iconset")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                if let data = render(px) { try? data.write(to: dir.appendingPathComponent(name)) }
            }
        }
    }

    static func render(_ px: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let s = CGFloat(px) / 1024
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: s, y: s)

        // Page with a folded corner.
        let page = NSBezierPath()
        let l: CGFloat = 230, r: CGFloat = 794, b: CGFloat = 120, t: CGFloat = 904, fold: CGFloat = 170
        page.move(to: CGPoint(x: l, y: b))
        page.line(to: CGPoint(x: r, y: b))
        page.line(to: CGPoint(x: r, y: t - fold))
        page.line(to: CGPoint(x: r - fold, y: t))
        page.line(to: CGPoint(x: l, y: t))
        page.close()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        NSColor.white.setFill()
        page.fill()
        ctx.restoreGState()
        NSColor(white: 0.82, alpha: 1).setStroke()
        page.lineWidth = 6
        page.stroke()

        let flap = NSBezierPath()
        flap.move(to: CGPoint(x: r - fold, y: t))
        flap.line(to: CGPoint(x: r - fold, y: t - fold + 18))
        flap.curve(to: CGPoint(x: r - fold + 18, y: t - fold), controlPoint1: CGPoint(x: r - fold, y: t - fold + 6), controlPoint2: CGPoint(x: r - fold + 6, y: t - fold))
        flap.line(to: CGPoint(x: r, y: t - fold))
        flap.close()
        NSColor(white: 0.9, alpha: 1).setFill()
        flap.fill()

        // "PDF" band.
        let band = NSBezierPath(roundedRect: CGRect(x: l + 60, y: t - 230, width: 250, height: 110), xRadius: 18, yRadius: 18)
        NSColor(calibratedRed: 0.86, green: 0.16, blue: 0.16, alpha: 1).setFill()
        band.fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 80, weight: .heavy),
            .foregroundColor: NSColor.white,
        ]
        ("PDF" as NSString).draw(at: CGPoint(x: l + 92, y: t - 222), withAttributes: attrs)

        // Text lines.
        NSColor(white: 0.72, alpha: 1).setFill()
        for (i, w) in [440, 400, 450, 300, 420].enumerated() {
            NSBezierPath(roundedRect: CGRect(x: l + 60, y: t - 330 - CGFloat(i) * 80, width: CGFloat(w), height: 30), xRadius: 15, yRadius: 15).fill()
        }

        // Pen, angled across the corner.
        ctx.saveGState()
        ctx.translateBy(x: 690, y: 330)
        ctx.rotate(by: .pi / 4)
        let body = NSBezierPath(roundedRect: CGRect(x: -48, y: -40, width: 96, height: 470), xRadius: 30, yRadius: 30)
        ctx.setShadow(offset: CGSize(width: 6, height: -10), blur: 18, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        NSColor(calibratedRed: 0.13, green: 0.42, blue: 0.95, alpha: 1).setFill()
        body.fill()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        NSColor(calibratedRed: 0.08, green: 0.3, blue: 0.75, alpha: 1).setFill()
        NSBezierPath(rect: CGRect(x: -48, y: 300, width: 96, height: 40)).fill()
        let tip = NSBezierPath()
        tip.move(to: CGPoint(x: -48, y: -30))
        tip.line(to: CGPoint(x: 48, y: -30))
        tip.line(to: CGPoint(x: 0, y: -150))
        tip.close()
        NSColor(calibratedRed: 0.98, green: 0.86, blue: 0.62, alpha: 1).setFill()
        tip.fill()
        let nib = NSBezierPath()
        nib.move(to: CGPoint(x: -16, y: -110))
        nib.line(to: CGPoint(x: 16, y: -110))
        nib.line(to: CGPoint(x: 0, y: -150))
        nib.close()
        NSColor(white: 0.15, alpha: 1).setFill()
        nib.fill()
        ctx.restoreGState()

        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
