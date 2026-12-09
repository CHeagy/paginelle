import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// What an area edit does with the page content inside the area.
enum AreaMode {
    /// Remove it.
    case erase
    /// Move it by a page-space transform.
    case move(CGAffineTransform)
    /// Keep only it.
    case extract
}

/// Area edits work on a page's own content: text, images and drawings.
///
/// Text belongs to the area when the middle of the text run is inside it.
/// Images and drawings that lie wholly inside move or go as they are. Ones
/// that straddle the edge are split: an image's pixels are divided between
/// the part that stays and a new image for the part inside the area, so the
/// cut-out pixels really leave the original; a drawing is drawn twice, each
/// copy clipped to its side of the edge.
extension EditablePage {
    /// Removes the content inside `area` (page space).
    public func eraseArea(_ area: CGRect) throws -> Data {
        try editArea(area, mode: .erase).finish()
    }

    /// Moves the content inside `area` (page space) by `offset`.
    public func moveArea(_ area: CGRect, by offset: CGVector) throws -> Data {
        try editArea(area, mode: .move(CGAffineTransform(translationX: offset.dx, y: offset.dy))).finish()
    }

    /// A one-page PDF of the content inside `area`, with the page's boxes set
    /// to `area`. (It is an update of this page's file, so the content outside
    /// the area is still in the file's earlier revision: rewrite it, for
    /// example with PDFKit, before handing it on.)
    public func extractArea(_ area: CGRect) throws -> Data {
        let ctx = try editArea(area, mode: .extract)
        ctx.pageDictChanges["MediaBox"] = .rect(area)
        ctx.pageDictChanges["CropBox"] = .rect(area)
        for k in ["BleedBox", "TrimBox", "ArtBox"] { ctx.pageDictChanges[k] = .null }
        return try ctx.finish()
    }

    /// Whether anything on the page is drawn inside `area`.
    public func hasContent(in area: CGRect) -> Bool {
        lines.contains { $0.runs.contains { area.contains(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY)) } }
            || images.contains { Self.overlaps($0.bounds, area) }
            || paths.contains { !$0.clips && Self.overlaps($0.bounds, area) }
    }

    /// Applies a page-space transform to an image, for example a turn about
    /// its centre.
    public func transform(_ image: ImageItem, by t: CGAffineTransform) throws -> Data {
        let ctx = EditContext(page: self)
        let original = opText(unit: image.unitIndex, from: image.opIndex, to: image.opIndex)
        ctx.replace(unit: image.unitIndex, op: image.opIndex,
                    with: "q \(Self.conjugate(t, by: image.ctm).operandString) cm \(original) Q")
        return try ctx.finish()
    }

    /// Draws page 0 of another PDF on this page, as a form XObject, with
    /// `transform` mapping that page's space onto this one's.
    public func placePage(of pdfData: Data, transform: CGAffineTransform) throws -> Data {
        let source = try PDFFile(data: pdfData)
        guard let sp = source.pages().first else { throw PDFError.malformed("no page to place") }
        let ctx = EditContext(page: self)
        var memo: [Int: ObjRef] = [:]
        var d = PDFDict()
        d["Type"] = .name("XObject")
        d["Subtype"] = .name("Form")
        d["BBox"] = .rect(sp.cropBox)
        d["Resources"] = ctx.update.importObject(.dict(sp.resources), from: source, memo: &memo)
        let ref = ctx.update.add(.stream(PDFStream.flate(Data(source.contentBytes(of: sp)), extra: d)))
        let name = ctx.addXObject(.ref(ref), unit: 0, prefix: "FmEd")
        ctx.append("q \(transform.operandString) cm /\(name) Do Q")
        return try ctx.finish()
    }

    // MARK: The edit

    private enum Place { case inside, outside, partial }

    private static func overlaps(_ r: CGRect, _ area: CGRect) -> Bool {
        r.minX < area.maxX && r.maxX > area.minX && r.minY < area.maxY && r.maxY > area.minY
    }

    private func editArea(_ area: CGRect, mode: AreaMode) throws -> EditContext {
        let ctx = EditContext(page: self)
        let generous = area.insetBy(dx: -0.01, dy: -0.01)
        func place(_ r: CGRect) -> Place {
            if generous.contains(r) { return .inside }
            return Self.overlaps(r, area) ? .partial : .outside
        }

        // Text, run by run.
        for line in lines {
            for run in line.runs {
                let inside = area.contains(CGPoint(x: run.bounds.midX, y: run.bounds.midY))
                switch mode {
                case .erase: if inside { ctx.replace(run, with: removal(for: run)) }
                case .move(let t): if inside { ctx.replace(run, with: movedRun(run, by: t)) }
                case .extract: if !inside { ctx.replace(run, with: removal(for: run)) }
                }
            }
        }

        // Drawings. Paths that set the clip are left alone: wrapping them
        // would end the clip early.
        for p in paths where !p.clips {
            let original = opText(unit: p.unitIndex, from: p.firstOp, to: p.lastOp)
            if let new = rewrite(original, place: place(p.bounds), ctm: p.ctm, area: area, mode: mode) {
                ctx.replace(unit: p.unitIndex, ops: p.firstOp...p.lastOp, with: new)
            }
        }

        // Images.
        for img in images {
            let original = opText(unit: img.unitIndex, from: img.opIndex, to: img.opIndex)
            var where_ = place(img.bounds)
            if where_ == .partial, !img.isInline, let cut = try? cutImage(img, area: area, ctx: ctx, mode: mode) {
                switch cut {
                case .none: where_ = .outside
                case .all: where_ = .inside
                case .split(let rest, let piece, let s):
                    var out = ""
                    switch mode {
                    case .erase:
                        if let rest { out = "/\(PDFEscape.name(rest)) Do" }
                    case .move(let t):
                        if let rest { out = "/\(PDFEscape.name(rest)) Do\n" }
                        if let piece {
                            let n = s.concatenating(img.ctm).concatenating(t).concatenating(img.ctm.inverted())
                            out += "q \(n.operandString) cm /\(PDFEscape.name(piece)) Do Q"
                        }
                    case .extract:
                        if let piece { out = "q \(s.operandString) cm /\(PDFEscape.name(piece)) Do Q" }
                    }
                    ctx.replace(unit: img.unitIndex, op: img.opIndex, with: out)
                    continue
                }
            }
            if let new = rewrite(original, place: where_, ctm: img.ctm, area: area, mode: mode) {
                ctx.replace(unit: img.unitIndex, op: img.opIndex, with: new)
            }
        }
        return ctx
    }

    /// Operators for an image or drawing given where it lies, or nil to leave it.
    private func rewrite(_ original: String, place: Place, ctm: CGAffineTransform, area: CGRect, mode: AreaMode) -> String? {
        switch (mode, place) {
        case (.erase, .inside), (.extract, .outside):
            return ""
        case (.move(let t), .inside):
            return "q \(Self.conjugate(t, by: ctm).operandString) cm\n\(original)\nQ"
        case (.erase, .partial):
            return clipped(original, ctm: ctm, keepingOutside: area)
        case (.move(let t), .partial):
            let moved = "q \(Self.polygon(area.applying(t), ctm: ctm)) W n \(Self.conjugate(t, by: ctm).operandString) cm\n\(original)\nQ"
            return clipped(original, ctm: ctm, keepingOutside: area) + "\n" + moved
        case (.extract, .partial):
            return "q \(Self.polygon(area, ctm: ctm)) W n\n\(original)\nQ"
        default:
            return nil
        }
    }

    /// `original` clipped so that nothing inside `area` is drawn.
    private func clipped(_ original: String, ctm: CGAffineTransform, keepingOutside area: CGRect) -> String {
        let everything = page.mediaBox.union(area).insetBy(dx: -50, dy: -50)
        return "q \(Self.polygon(everything, ctm: ctm)) \(Self.polygon(area, ctm: ctm)) W* n\n\(original)\nQ"
    }

    /// A page-space rectangle as a closed path in the user space of `ctm`.
    private static func polygon(_ r: CGRect, ctm: CGAffineTransform) -> String {
        let inv = ctm.inverted()
        let pts = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                   CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map { $0.applying(inv) }
        let f = { (p: CGPoint) in "\(PDFSerializer.formatNumber(Double(p.x))) \(PDFSerializer.formatNumber(Double(p.y)))" }
        return "\(f(pts[0])) m \(f(pts[1])) l \(f(pts[2])) l \(f(pts[3])) l h"
    }

    /// The `cm` operand that applies page-space transform `t` to things
    /// drawn with CTM `ctm`.
    static func conjugate(_ t: CGAffineTransform, by ctm: CGAffineTransform) -> CGAffineTransform {
        ctm.concatenating(t).concatenating(ctm.inverted())
    }

    /// The bytes of operators `from...to` of a content stream.
    func opText(unit: Int, from: Int, to: Int) -> String {
        let u = units[unit]
        let range = u.ops[from].range.lowerBound..<u.ops[to].range.upperBound
        return String(bytes: u.bytes[range], encoding: .isoLatin1) ?? ""
    }

    /// A text run's own operator, shown from a moved starting point. What
    /// follows it still draws where it did.
    private func movedRun(_ run: TextRun, by t: CGAffineTransform) -> String {
        let op = units[run.unitIndex].ops[run.opIndex]
        let ctm = run.state.ctm
        let start = run.startTm.concatenating(ctm).concatenating(t).concatenating(ctm.inverted())
        var s = ""
        var show = opText(unit: run.unitIndex, from: run.opIndex, to: run.opIndex)
        // ' and " move to the next line first; the run's start already
        // includes that, so show the string with Tj instead.
        if op.op == "'", let str = op.operands.last {
            show = PDFSerializer.string(str) + " Tj"
        } else if op.op == "\"", op.operands.count >= 3 {
            s += "\(PDFSerializer.string(op.operands[0])) Tw \(PDFSerializer.string(op.operands[1])) Tc "
            show = PDFSerializer.string(op.operands[2]) + " Tj"
        }
        s += "\(start.operandString) Tm \(show) "
        s += restore(after: run, font: false, color: false)
        return s
    }

    // MARK: Cutting images

    private enum ImageCut {
        /// No pixel lies inside the area.
        case none
        /// Every pixel does.
        case all
        /// Resource names of the image without the area (nil if nothing is
        /// left) and of the part inside it, with the transform that places
        /// the part within the original's unit square.
        case split(rest: String?, piece: String?, CGAffineTransform)
    }

    /// Divides an image's pixels between the part outside `area` and the part
    /// inside, by where each pixel's centre lands on the page.
    private func cutImage(_ img: ImageItem, area: CGRect, ctx: EditContext, mode: AreaMode) throws -> ImageCut? {
        guard let ref = img.xobject, case .stream(let s) = file.object(ref) else { return nil }
        let dict = s.dict
        if file.resolve(dict["ImageMask"]).boolValue == true { return nil }
        guard let w = file.resolve(dict["Width"]).intValue, let h = file.resolve(dict["Height"]).intValue,
              w > 0, h > 0, w * h <= 40_000_000 else { return nil }

        // Which pixels fall inside the area.
        let m = img.ctm
        var inside = [Bool](repeating: false, count: w * h)
        var minI = w, maxI = -1, minJ = h, maxJ = -1, count = 0
        for j in 0..<h {
            let uy = 1 - (Double(j) + 0.5) / Double(h)
            let rowX = Double(m.c) * uy + Double(m.tx), rowY = Double(m.d) * uy + Double(m.ty)
            for i in 0..<w {
                let ux = (Double(i) + 0.5) / Double(w)
                let px = Double(m.a) * ux + rowX, py = Double(m.b) * ux + rowY
                if px >= Double(area.minX), px <= Double(area.maxX), py >= Double(area.minY), py <= Double(area.maxY) {
                    inside[j * w + i] = true
                    count += 1
                    minI = min(minI, i); maxI = max(maxI, i); minJ = min(minJ, j); maxJ = max(maxJ, j)
                }
            }
        }
        if count == 0 { return ImageCut.none }
        if count == w * h { return .all }

        let needRest: Bool, needPiece: Bool
        switch mode {
        case .erase: needRest = true; needPiece = false
        case .move: needRest = true; needPiece = true
        case .extract: needRest = false; needPiece = true
        }
        let hasMask = dict["SMask"] != nil || dict["Mask"] != nil || dict["SMaskInData"] != nil
        var pixels: [UInt8]? = nil
        if needPiece || hasMask {
            pixels = renderImage(ref, width: w, height: h)
            if pixels == nil { return nil }
        }
        let isJPEG = filterNames(dict).contains("DCTDecode")
        let interpolate = file.resolve(dict["Interpolate"]).boolValue == true

        var restName: String?
        if needRest {
            var alpha = [UInt8](repeating: 255, count: w * h)
            for k in 0..<(w * h) where inside[k] { alpha[k] = 0 }
            let restObj: PDFObject
            if !hasMask {
                // Same pixels, untouched; a soft mask hides the cut-out part.
                var d = dict
                d["SMask"] = .ref(ctx.update.add(.stream(PixelEncoder.mask(alpha, width: w, height: h))))
                restObj = .stream(PDFStream(dict: d, data: s.data))
            } else {
                var px = pixels!
                for k in 0..<(w * h) where inside[k] { px[k * 4 + 3] = 0 }
                restObj = try PixelEncoder.xobject(rgba: px, width: w, height: h, jpeg: isJPEG, interpolate: interpolate, update: ctx.update)
            }
            restName = ctx.addXObject(.ref(ctx.update.add(restObj)), unit: img.unitIndex)
        }

        var pieceName: String?
        let pw = maxI - minI + 1, ph = maxJ - minJ + 1
        if needPiece, let px = pixels {
            var piece = [UInt8](repeating: 0, count: pw * ph * 4)
            for j in 0..<ph {
                for i in 0..<pw {
                    let src = (minJ + j) * w + (minI + i)
                    guard inside[src] else { continue }
                    for c in 0..<4 { piece[(j * pw + i) * 4 + c] = px[src * 4 + c] }
                }
            }
            let obj = try PixelEncoder.xobject(rgba: piece, width: pw, height: ph, jpeg: isJPEG, interpolate: interpolate, update: ctx.update)
            pieceName = ctx.addXObject(.ref(ctx.update.add(obj)), unit: img.unitIndex)
        }
        // The piece's unit square within the original's: columns minI...maxI,
        // rows minJ...maxJ counted from the top.
        let place = CGAffineTransform(a: CGFloat(pw) / CGFloat(w), b: 0, c: 0, d: CGFloat(ph) / CGFloat(h),
                                      tx: CGFloat(minI) / CGFloat(w), ty: 1 - CGFloat(maxJ + 1) / CGFloat(h))
        return .split(rest: restName, piece: pieceName, place)
    }

    private func filterNames(_ dict: PDFDict) -> [String] {
        let f = file.resolve(dict["Filter"])
        if let n = f.nameValue { return [n] }
        return f.arrayValue?.compactMap { file.resolve($0).nameValue } ?? []
    }

    /// The image's pixels as premultiplied RGBA, top row first, decoded by
    /// drawing it alone at one pixel per sample. Quartz takes care of every
    /// colour space, filter, decode array and mask.
    private func renderImage(_ ref: ObjRef, width w: Int, height h: Int) -> [UInt8]? {
        let update = IncrementalUpdate(file: file)
        var pd = page.dict
        let content = Data("q \(w) 0 0 \(h) 0 0 cm /X Do Q".utf8)
        pd["Contents"] = .ref(update.add(.stream(PDFStream(dict: PDFDict(), data: content))))
        pd["Resources"] = .dict(PDFDict([("XObject", .dict(PDFDict([("X", .ref(ref))])))]))
        pd["MediaBox"] = .rect(CGRect(x: 0, y: 0, width: w, height: h))
        for k in ["CropBox", "BleedBox", "TrimBox", "ArtBox", "Rotate", "Annots", "Group"] { pd[k] = nil }
        update.set(page.ref, .dict(pd))
        guard let provider = CGDataProvider(data: update.serialize() as CFData),
              let doc = CGPDFDocument(provider), let pdfPage = doc.page(at: 1) else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let cg = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            cg.interpolationQuality = .none
            cg.drawPDFPage(pdfPage)
            return true
        }
        return ok ? px : nil
    }
}

/// Image XObjects from raw pixels.
enum PixelEncoder {
    /// A DeviceGray soft mask.
    static func mask(_ alpha: [UInt8], width w: Int, height h: Int) -> PDFStream {
        var d = PDFDict()
        d["Type"] = .name("XObject"); d["Subtype"] = .name("Image")
        d["Width"] = .int(w); d["Height"] = .int(h)
        d["ColorSpace"] = .name("DeviceGray")
        d["BitsPerComponent"] = .int(8)
        return PDFStream.flate(Data(alpha), extra: d)
    }

    /// An image from premultiplied RGBA, top row first. Grey pictures are
    /// stored as grey; transparency becomes a soft mask. JPEG keeps a
    /// photo or scan small; otherwise the pixels are stored losslessly.
    static func xobject(rgba: [UInt8], width w: Int, height h: Int, jpeg: Bool, interpolate: Bool, update: IncrementalUpdate) throws -> PDFObject {
        let n = w * h
        var alpha = [UInt8](repeating: 255, count: n)
        var rgb = [UInt8](repeating: 255, count: n * 3)
        var anyTransparent = false, grey = true
        for k in 0..<n {
            let a = Int(rgba[k * 4 + 3])
            alpha[k] = UInt8(a)
            if a < 255 { anyTransparent = true }
            guard a > 0 else { continue }
            for c in 0..<3 {
                rgb[k * 3 + c] = UInt8(min(255, (Int(rgba[k * 4 + c]) * 255 + a / 2) / a))
            }
            if grey, abs(Int(rgb[k * 3]) - Int(rgb[k * 3 + 1])) > 2 || abs(Int(rgb[k * 3]) - Int(rgb[k * 3 + 2])) > 2 { grey = false }
        }
        let comps = grey ? 1 : 3
        var samples = rgb
        if grey { samples = (0..<n).map { rgb[$0 * 3] } }

        var d = PDFDict()
        d["Type"] = .name("XObject"); d["Subtype"] = .name("Image")
        d["Width"] = .int(w); d["Height"] = .int(h)
        d["ColorSpace"] = .name(grey ? "DeviceGray" : "DeviceRGB")
        d["BitsPerComponent"] = .int(8)
        if interpolate { d["Interpolate"] = .bool(true) }
        if anyTransparent {
            d["SMask"] = .ref(update.add(.stream(mask(alpha, width: w, height: h))))
        }
        if jpeg, let data = jpegData(samples, width: w, height: h, components: comps) {
            d["Filter"] = .name("DCTDecode")
            return .stream(PDFStream(dict: d, data: data))
        }
        return .stream(PDFStream.flate(Data(samples), extra: d))
    }

    private static func jpegData(_ samples: [UInt8], width w: Int, height h: Int, components: Int) -> Data? {
        let space = components == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(samples) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8 * components,
                                  bytesPerRow: w * components, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

extension PDFFile {
    /// Gives annotations new normal appearances. `appearances` is keyed by
    /// the annotation's /PDFEditorID; each value is a one-page PDF that draws
    /// the annotation unturned (its page is the annotation's box) and the
    /// matrix that turns it. Apple's private copy of the annotation
    /// (AAPL:AKExtras) is dropped, so Preview draws the appearance rather than
    /// rebuilding the annotation unturned. Nil when nothing matched.
    public func settingAppearances(_ appearances: [String: (pdf: Data, matrix: CGAffineTransform)]) -> Data? {
        let update = IncrementalUpdate(file: self)
        for page in pages() {
            for entry in resolveArray(page.dict["Annots"]) ?? [] {
                guard let ref = entry.refValue, var d = resolveDict(entry),
                      let id = resolve(d["PDFEditorID"]).textValue, let ap = appearances[id],
                      let source = try? PDFFile(data: ap.pdf), let sp = source.pages().first else { continue }
                var memo: [Int: ObjRef] = [:]
                var fd = PDFDict()
                fd["Type"] = .name("XObject")
                fd["Subtype"] = .name("Form")
                fd["BBox"] = .rect(sp.mediaBox)
                fd["Matrix"] = .array([ap.matrix.a, ap.matrix.b, ap.matrix.c, ap.matrix.d, ap.matrix.tx, ap.matrix.ty].map { .number(Double($0)) })
                fd["Resources"] = update.importObject(.dict(sp.resources), from: source, memo: &memo)
                let form = update.add(.stream(PDFStream.flate(Data(source.contentBytes(of: sp)), extra: fd)))
                d["AP"] = .dict(PDFDict([("N", .ref(form))]))
                d["AAPL:AKExtras"] = nil
                update.set(ref, .dict(d))
            }
        }
        return update.hasChanges ? update.serialize() : nil
    }
}
