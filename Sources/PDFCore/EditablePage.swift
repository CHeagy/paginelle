import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// A change to one line of text. Nil fields stay as they are.
public struct TextEdit {
    public var text: String?
    /// New size as it appears on the page, in points.
    public var visualFontSize: Double?
    public var color: RGBColor?
    /// PostScript name of an installed font to switch to.
    public var fontName: String?
    /// Move by this much, in page coordinates.
    public var offset: CGSize?
    /// Turn by this many degrees anticlockwise (in page coordinates) about the
    /// middle of the line, before any move.
    public var rotation: Double?

    public init(text: String? = nil, visualFontSize: Double? = nil, color: RGBColor? = nil,
                fontName: String? = nil, offset: CGSize? = nil, rotation: Double? = nil) {
        self.text = text
        self.visualFontSize = visualFontSize
        self.color = color
        self.fontName = fontName
        self.offset = offset
        self.rotation = rotation
    }

    public var isEmpty: Bool {
        text == nil && visualFontSize == nil && color == nil && fontName == nil && (offset == nil || offset == .zero)
            && (rotation ?? 0) == 0
    }
}

/// A single-page PDF whose page content can be read and rewritten: text lines
/// edited, moved, restyled or deleted; images moved, resized or deleted; new
/// text and images added. Every edit returns the new PDF bytes (the original
/// plus an incremental update); open a new `EditablePage` on them to keep going.
public final class EditablePage {
    public let file: PDFFile
    public let page: PDFFile.PageInfo
    public let lines: [TextLine]
    public let images: [ImageItem]
    let paths: [PathItem]
    let units: [StreamUnit]
    let finalDepth: Int
    let finalCTM: CGAffineTransform

    public convenience init(data: Data, pageIndex: Int = 0) throws {
        try self.init(file: PDFFile(data: data), pageIndex: pageIndex)
    }

    public init(file: PDFFile, pageIndex: Int = 0) throws {
        self.file = file
        let pages = file.pages()
        guard pageIndex < pages.count else { throw PDFError.malformed("no page \(pageIndex)") }
        page = pages[pageIndex]
        var interp = ContentInterpreter(file: file)
        interp.run(page: page)
        units = interp.units
        lines = LineBuilder.lines(from: interp.runs)
        images = interp.images
        paths = interp.paths
        finalDepth = interp.finalDepth
        finalCTM = interp.finalCTM
    }

    public var cropBox: CGRect { page.cropBox }

    // MARK: Public edits

    public func apply(_ edit: TextEdit, to line: TextLine) throws -> Data {
        if let reason = line.notEditableReason { throw PDFError.notEditable(reason) }
        if let t = edit.text, t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try delete(line)
        }
        let ctx = EditContext(page: self)
        let first = line.runs[0]
        ctx.replace(first, with: try replacement(for: first, line: line, edit: edit, ctx: ctx))
        for run in line.runs.dropFirst() {
            ctx.replace(run, with: removal(for: run))
        }
        return try ctx.finish()
    }

    public func delete(_ line: TextLine) throws -> Data {
        let ctx = EditContext(page: self)
        for run in line.runs { ctx.replace(run, with: removal(for: run)) }
        return try ctx.finish()
    }

    /// Adds new text with its first baseline starting at `origin` (page
    /// coordinates). Lines in `text` are separated by newlines.
    /// Adds new text with its first baseline starting at `origin`. `angle`
    /// turns the baseline anticlockwise, in degrees; pass a page's /Rotate
    /// value to have the text read upright when the page is shown rotated.
    public func addText(_ text: String, at origin: CGPoint, fontName: String, size: Double, color: RGBColor, angle: Double = 0) throws -> Data {
        let ctx = EditContext(page: self)
        let font = CTFontCreateWithName(fontName as CFString, CGFloat(size), nil)
        let turn = CGAffineTransform(rotationAngle: angle * .pi / 180)
        var s = "q BT 0 Tc 0 Tw 100 Tz 0 Ts 0 Tr \(EditablePage.rgOp(color))\n"
        for (i, lineText) in text.components(separatedBy: .newlines).enumerated() where !lineText.isEmpty {
            // Each line starts one line height further "down" the text.
            let step = CGPoint(x: 0, y: -Double(i) * size * 1.2).applying(turn)
            let start = turn.concatenating(CGAffineTransform(translationX: origin.x + step.x, y: origin.y + step.y))
            s += try ctx.typeset(lineText, font: font, tfSize: size, hScale: 1, startTm: start, unitIndex: 0)
        }
        s += "ET Q"
        ctx.append(s)
        return try ctx.finish()
    }

    public func delete(_ image: ImageItem) throws -> Data {
        let ctx = EditContext(page: self)
        ctx.replace(unit: image.unitIndex, op: image.opIndex, with: "")
        return try ctx.finish()
    }

    /// Moves and scales an image so that its bounds become `rect`.
    public func transform(_ image: ImageItem, to rect: CGRect) throws -> Data {
        let old = image.bounds
        guard old.width > 0.01, old.height > 0.01, rect.width > 0.01, rect.height > 0.01 else {
            throw PDFError.notEditable("The image is too small to resize.")
        }
        // T maps the old bounds to the new ones in page space; express it in
        // the coordinate system the image is drawn in.
        let t = CGAffineTransform(translationX: -old.minX, y: -old.minY)
            .concatenating(CGAffineTransform(scaleX: rect.width / old.width, y: rect.height / old.height))
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
        // The image is drawn with the CTM at its Do. Prepending `M cm` with
        // M = ctm·T·ctm⁻¹ makes the unit square land on ctm followed by T.
        let ctm = image.ctm
        let m = ctm.concatenating(t).concatenating(ctm.inverted())
        let unit = units[image.unitIndex]
        let op = unit.ops[image.opIndex]
        let original = String(bytes: unit.bytes[op.range], encoding: .isoLatin1) ?? ""
        let ctx = EditContext(page: self)
        ctx.replace(unit: image.unitIndex, op: image.opIndex, with: "q \(m.operandString) cm \(original) Q")
        return try ctx.finish()
    }

    /// Places an image on the page within `rect` (in page space).
    ///
    /// `pageRotation` is the page's /Rotate value. The image is turned the
    /// other way so it reads upright when the page is shown rotated; for 90
    /// and 270, `rect` is therefore the image's size with width and height
    /// swapped.
    public func addImage(_ imageData: Data, in rect: CGRect, pageRotation: Int = 0) throws -> Data {
        let ctx = EditContext(page: self)
        let name = try ctx.addImageXObject(imageData)
        let quarterTurns = ((pageRotation / 90) % 4 + 4) % 4
        let upright = quarterTurns % 2 == 0 ? rect.size : CGSize(width: rect.height, height: rect.width)
        // Unit square → upright size → rotated anticlockwise by the page's
        // clockwise display rotation → moved onto `rect`.
        var m = CGAffineTransform(scaleX: upright.width, y: upright.height)
            .concatenating(CGAffineTransform(rotationAngle: CGFloat(quarterTurns) * .pi / 2))
        let placed = CGRect(x: 0, y: 0, width: 1, height: 1).applying(m)
        m = m.concatenating(CGAffineTransform(translationX: rect.minX - placed.minX, y: rect.minY - placed.minY))
        ctx.append("q \(m.operandString) cm /\(name) Do Q")
        return try ctx.finish()
    }

    /// Replaces every occurrence of `search` in the page's text. Returns nil
    /// when nothing matched.
    public func replaceAll(_ search: String, with replacement: String, caseSensitive: Bool) throws -> (data: Data, count: Int)? {
        let ctx = EditContext(page: self)
        var count = 0
        let opts: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        for line in lines where line.notEditableReason == nil && line.text.range(of: search, options: opts) != nil {
            let n = line.text.components(separatedBy: search).count - 1
            count += max(n, 1)
            let newText = line.text.replacingOccurrences(of: search, with: replacement, options: opts)
            let first = line.runs[0]
            if newText.trimmingCharacters(in: .whitespaces).isEmpty {
                for run in line.runs { ctx.replace(run, with: removal(for: run)) }
            } else {
                ctx.replace(first, with: try self.replacement(for: first, line: line, edit: TextEdit(text: newText), ctx: ctx))
                for run in line.runs.dropFirst() { ctx.replace(run, with: removal(for: run)) }
            }
        }
        return count == 0 ? nil : (try ctx.finish(), count)
    }

    // MARK: Operator generation

    static func rgOp(_ c: RGBColor) -> String {
        "\(PDFSerializer.formatNumber(c.r)) \(PDFSerializer.formatNumber(c.g)) \(PDFSerializer.formatNumber(c.b)) rg"
    }

    /// Operators that put the text state back exactly as it was after `run`,
    /// so everything later in the stream draws where it did before.
    func restore(after run: TextRun, font: Bool, color: Bool) -> String {
        var s = ""
        if color {
            if let sp = run.state.fillSpaceOp { s += sp + " " }
            if let c = run.state.fillColorOp { s += c + " " } else if run.state.fillSpaceOp == nil { s += "0 g " }
        }
        if font, let name = run.state.text.fontName {
            s += "/\(PDFEscape.name(name)) \(PDFSerializer.formatNumber(run.state.text.fontSize)) Tf "
        }
        s += "\(PDFSerializer.formatNumber(run.state.text.charSpacing)) Tc \(PDFSerializer.formatNumber(run.state.text.wordSpacing)) Tw "
        s += "\(run.tlmAfter.operandString) Tm"
        let fs = run.state.text.fontSize, th = run.state.text.hScale
        if abs(run.offsetAfter) > 1e-6, fs != 0, th != 0 {
            let n = -run.offsetAfter * 1000 / (fs * th)
            s += " [\(PDFSerializer.formatNumber(n))] TJ"
        }
        return s
    }

    func removal(for run: TextRun) -> String {
        restore(after: run, font: false, color: false)
    }

    func replacement(for run: TextRun, line: TextLine, edit: TextEdit, ctx: EditContext, forceStandIn: Bool = false) throws -> String {
        let text = edit.text ?? line.text
        var fs = run.state.text.fontSize
        if let v = edit.visualFontSize, line.visualFontSize > 0 {
            fs *= v / line.visualFontSize
        }
        var startTm = run.startTm
        var t = CGAffineTransform.identity
        if let deg = edit.rotation, deg != 0 {
            let c = CGPoint(x: line.bounds.midX, y: line.bounds.midY)
            t = CGAffineTransform(translationX: -c.x, y: -c.y)
                .concatenating(CGAffineTransform(rotationAngle: deg * .pi / 180))
                .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
        }
        if let off = edit.offset, off != .zero {
            t = t.concatenating(CGAffineTransform(translationX: off.width, y: off.height))
        }
        if !t.isIdentity {
            let ctm = run.state.ctm
            startTm = startTm.concatenating(ctm).concatenating(t).concatenating(ctm.inverted())
        }
        var s = ""
        if let c = edit.color { s += EditablePage.rgOp(c) + " " }
        let th = run.state.text.hScale

        // Keep the original font when it has every character and no other font was asked for.
        if edit.fontName == nil, !forceStandIn, let codes = run.font.encode(text) {
            s += "/\(PDFEscape.name(run.font.resourceName)) \(PDFSerializer.formatNumber(fs)) Tf "
            s += "\(startTm.operandString) Tm "
            var hex = Data()
            for c in codes { hex.append(contentsOf: PDFFont.bytes(for: c.code, length: c.length)) }
            s += PDFSerializer.string(.hexString(hex)) + " Tj "
        } else {
            let ctFont: CTFont
            let visual = max(1, (edit.visualFontSize ?? line.visualFontSize))
            if let name = edit.fontName {
                ctFont = CTFontCreateWithName(name as CFString, CGFloat(visual), nil)
            } else {
                ctFont = FontMatcher.ctFont(forPDFName: run.font.baseFont, flags: run.font.flags, size: CGFloat(visual))
            }
            s += "0 Tc 0 Tw "
            s += try ctx.typeset(text, font: ctFont, tfSize: fs, hScale: th, startTm: startTm, unitIndex: run.unitIndex)
        }
        s += restore(after: run, font: true, color: edit.color != nil)
        return s
    }
}

enum PDFEscape {
    static func name(_ n: String) -> String {
        var d = Data()
        PDFSerializer.writeName(n, to: &d)
        return String(decoding: d.dropFirst(), as: UTF8.self)
    }
}

/// Accumulates replacements for one edit and writes the update.
final class EditContext {
    let page: EditablePage
    let update: IncrementalUpdate
    private var replacements: [Int: [Int: String]] = [:]
    private var appended: [String] = []
    private var addedFonts: [Int: [String: PDFObject]] = [:]     // unit -> name -> font ref
    private var addedXObjects: [Int: [String: PDFObject]] = [:]   // unit -> name -> ref
    private var importMemos: [ObjectIdentifier: [Int: ObjRef]] = [:]
    private var importedFontNames: [Int: [ObjRef: String]] = [:]
    /// Files typeset text came from, kept for as long as `importMemos` is
    /// keyed by their identity: a freed file's address can be reused by the
    /// next one, which would then be taken for it.
    private var typesetSources: [PDFFile] = []

    init(page: EditablePage) {
        self.page = page
        self.update = IncrementalUpdate(file: page.file)
    }

    func replace(_ run: TextRun, with s: String) {
        replace(unit: run.unitIndex, op: run.opIndex, with: s)
    }

    func replace(unit: Int, op: Int, with s: String) {
        replacements[unit, default: [:]][op] = s
    }

    /// Replaces a run of operators with `s`.
    func replace(unit: Int, ops: ClosedRange<Int>, with s: String) {
        replace(unit: unit, op: ops.lowerBound, with: s)
        for i in ops.dropFirst() { replace(unit: unit, op: i, with: "") }
    }

    /// Entries to set in the page dictionary when finishing; `.null` removes one.
    var pageDictChanges: [String: PDFObject] = [:]

    func append(_ s: String) { appended.append(s) }

    /// Operator text is built from Latin-1 strings so that every byte of an
    /// encoded string survives; convert back the same way.
    static func bytes(_ s: String) -> [UInt8] {
        if let d = s.data(using: .isoLatin1) { return [UInt8](d) }
        return Array(s.utf8)
    }

    private func existingNames(unit: Int, category: String) -> Set<String> {
        var names = Set(page.file.resolveDict(page.units[unit].resources[category])?.keys ?? [])
        if category == "Font", let added = addedFonts[unit] { names.formUnion(added.keys) }
        if category == "XObject", let added = addedXObjects[unit] { names.formUnion(added.keys) }
        return names
    }

    private func uniqueName(_ prefix: String, unit: Int, category: String) -> String {
        let used = existingNames(unit: unit, category: category)
        var i = 1
        while used.contains("\(prefix)\(i)") { i += 1 }
        return "\(prefix)\(i)"
    }

    /// Typesets `text` in an installed font and returns the operators that draw
    /// it from `startTm` with font size `tfSize`. Adds the fonts it needs to
    /// the unit's resources.
    func typeset(_ text: String, font: CTFont, tfSize: Double, hScale: Double, startTm: CGAffineTransform, unitIndex: Int) throws -> String {
        let rendered = try RenderedText(text: text, font: font)
        let source = rendered.file
        typesetSources.append(source)
        var memo = importMemos[ObjectIdentifier(source)] ?? [:]
        var s = ""
        for seg in rendered.segments {
            let imported = update.importObject(seg.fontObject, from: source, memo: &memo)
            guard let importedRef = imported.refValue else { continue }
            var name = importedFontNames[unitIndex]?[importedRef]
            if name == nil {
                let n = uniqueName("FEd", unit: unitIndex, category: "Font")
                addedFonts[unitIndex, default: [:]][n] = imported
                importedFontNames[unitIndex, default: [:]][importedRef] = n
                name = n
            }
            let tm = CGAffineTransform(translationX: seg.offsetEm * tfSize * hScale, y: 0).concatenating(startTm)
            s += "/\(PDFEscape.name(name!)) \(PDFSerializer.formatNumber(tfSize)) Tf \(tm.operandString) Tm "
            s += PDFSerializer.string(.array(seg.items)) + " TJ "
        }
        importMemos[ObjectIdentifier(source)] = memo
        return s
    }

    func addImageXObject(_ data: Data) throws -> String {
        let obj = try ImageEncoder.xobject(from: data, update: update)
        return addXObject(.ref(update.add(obj)), unit: 0)
    }

    /// Makes `ref` drawable from content stream `unit` and returns its name.
    func addXObject(_ ref: PDFObject, unit: Int, prefix: String = "ImEd") -> String {
        let name = uniqueName(prefix, unit: unit, category: "XObject")
        addedXObjects[unit, default: [:]][name] = ref
        return name
    }

    /// Builds the new content streams and resources and returns the new file.
    func finish() throws -> Data {
        let file = page.file
        var pageDict = page.page.dict
        var pageDictChanged = false

        for (unitIndex, unit) in page.units.enumerated() {
            let reps = replacements[unitIndex] ?? [:]
            let isPage = unit.owner == .page
            let extra = isPage ? appended : []
            let fontsToAdd = addedFonts[unitIndex] ?? [:]
            let xobjsToAdd = addedXObjects[unitIndex] ?? [:]
            if reps.isEmpty && extra.isEmpty && fontsToAdd.isEmpty && xobjsToAdd.isEmpty { continue }

            // New content: original bytes with replaced operator ranges spliced out.
            var out = [UInt8]()
            out.reserveCapacity(unit.bytes.count + 256)
            var cursor = 0
            for (i, op) in unit.ops.enumerated() {
                guard let r = reps[i] else { continue }
                out.append(contentsOf: unit.bytes[cursor..<op.range.lowerBound])
                out.append(0x0A)
                out.append(contentsOf: EditContext.bytes(r))
                out.append(0x0A)
                cursor = op.range.upperBound
            }
            out.append(contentsOf: unit.bytes[cursor...])
            if !extra.isEmpty {
                // Make sure additions start from a clean graphics state.
                let balanced = page.finalDepth == 0 && pageFinalCTMIsIdentity
                if !balanced {
                    out = Array("q\n".utf8) + out + Array("\nQ".utf8)
                }
                for e in extra { out.append(0x0A); out.append(contentsOf: EditContext.bytes(e)) }
                out.append(0x0A)
            }

            // Resources with the additions.
            var resources = unit.resources
            if !fontsToAdd.isEmpty {
                var fd = file.resolveDict(resources["Font"]) ?? PDFDict()
                for (n, ref) in fontsToAdd { fd[n] = ref }
                resources["Font"] = .dict(fd)
            }
            if !xobjsToAdd.isEmpty {
                var xd = file.resolveDict(resources["XObject"]) ?? PDFDict()
                for (n, ref) in xobjsToAdd { xd[n] = ref }
                resources["XObject"] = .dict(xd)
            }
            let resourcesChanged = !fontsToAdd.isEmpty || !xobjsToAdd.isEmpty

            switch unit.owner {
            case .page:
                let stream = PDFStream.flate(Data(out))
                let ref = update.add(.stream(stream))
                pageDict["Contents"] = .ref(ref)
                if resourcesChanged { pageDict["Resources"] = .dict(resources) }
                pageDictChanged = true
            case .xobject(let ref):
                guard case .stream(let old) = file.object(ref) else { continue }
                var extraDict = old.dict
                extraDict["Filter"] = nil
                extraDict["DecodeParms"] = nil
                extraDict["Length"] = nil
                if resourcesChanged || old.dict["Resources"] == nil { extraDict["Resources"] = .dict(resources) }
                update.set(ref, .stream(PDFStream.flate(Data(out), extra: extraDict)))
            }
        }
        if !pageDictChanges.isEmpty {
            for (k, v) in pageDictChanges { pageDict[k] = v == .null ? nil : v }
            pageDictChanged = true
        }
        if pageDictChanged {
            // Inherited attributes become explicit so the page stands alone.
            if pageDict["Resources"] == nil { pageDict["Resources"] = .dict(page.page.resources) }
            if pageDict["MediaBox"] == nil { pageDict["MediaBox"] = PDFObject.rect(page.page.mediaBox) }
            update.set(page.page.ref, .dict(pageDict))
        }
        return update.serialize()
    }

    private var pageFinalCTMIsIdentity: Bool {
        let m = page.finalCTM
        return abs(m.a - 1) < 1e-9 && abs(m.b) < 1e-9 && abs(m.c) < 1e-9 && abs(m.d - 1) < 1e-9 && abs(m.tx) < 1e-9 && abs(m.ty) < 1e-9
    }
}

/// Image XObjects from image files.
enum ImageEncoder {
    static func xobject(from data: Data, update: IncrementalUpdate) throws -> PDFObject {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw PDFError.unsupported("This image format can't be read.")
        }
        let w = image.width, h = image.height
        let type = CGImageSourceGetType(src) as String?
        let hasAlpha: Bool = {
            switch image.alphaInfo {
            case .none, .noneSkipFirst, .noneSkipLast: return false
            default: return true
            }
        }()
        // JPEGs go in as they are.
        if type == UTType.jpeg.identifier, !hasAlpha,
           let model = image.colorSpace?.model, model == .rgb || model == .monochrome || model == .cmyk {
            var d = PDFDict()
            d["Type"] = .name("XObject"); d["Subtype"] = .name("Image")
            d["Width"] = .int(w); d["Height"] = .int(h)
            d["ColorSpace"] = .name(model == .rgb ? "DeviceRGB" : (model == .cmyk ? "DeviceCMYK" : "DeviceGray"))
            d["BitsPerComponent"] = .int(8)
            d["Filter"] = .name("DCTDecode")
            if model == .cmyk { d["Decode"] = .array([1, 0, 1, 0, 1, 0, 1, 0].map { .int($0) }) }
            return .stream(PDFStream(dict: d, data: data))
        }
        // Everything else: 8-bit RGB, with the alpha channel as a soft mask.
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw PDFError.unsupported("cannot decode image")
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        var alpha = [UInt8](repeating: 0, count: w * h)
        var anyTransparent = false
        for i in 0..<(w * h) {
            let a = rgba[i * 4 + 3]
            alpha[i] = a
            if a < 255 { anyTransparent = true }
            // Undo premultiplication.
            for c in 0..<3 {
                let v = Int(rgba[i * 4 + c])
                rgb[i * 3 + c] = a == 0 ? 255 : UInt8(min(255, v * 255 / Int(a)))
            }
        }
        var d = PDFDict()
        d["Type"] = .name("XObject"); d["Subtype"] = .name("Image")
        d["Width"] = .int(w); d["Height"] = .int(h)
        d["ColorSpace"] = .name("DeviceRGB")
        d["BitsPerComponent"] = .int(8)
        if anyTransparent {
            var md = PDFDict()
            md["Type"] = .name("XObject"); md["Subtype"] = .name("Image")
            md["Width"] = .int(w); md["Height"] = .int(h)
            md["ColorSpace"] = .name("DeviceGray")
            md["BitsPerComponent"] = .int(8)
            let mask = update.add(.stream(PDFStream.flate(Data(alpha), extra: md)))
            d["SMask"] = .ref(mask)
        }
        return .stream(PDFStream.flate(Data(rgb), extra: d))
    }
}
