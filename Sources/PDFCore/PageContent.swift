import Foundation
import CoreGraphics

public struct RGBColor: Equatable, Sendable {
    public var r: Double, g: Double, b: Double
    public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
    public static let black = RGBColor(r: 0, g: 0, b: 0)
}

/// Where a content stream lives: the page itself or a form XObject.
public enum StreamOwner: Hashable {
    case page
    case xobject(ObjRef)
}

/// A content stream being interpreted, with the resources its names refer to.
final class StreamUnit {
    let owner: StreamOwner
    let bytes: [UInt8]
    let ops: [ContentOp]
    let resources: PDFDict
    init(owner: StreamOwner, bytes: [UInt8], resources: PDFDict) {
        self.owner = owner
        self.bytes = bytes
        self.ops = ContentParser.parse(bytes)
        self.resources = resources
    }
}

struct TextParams {
    var charSpacing: Double = 0
    var wordSpacing: Double = 0
    var hScale: Double = 1
    var leading: Double = 0
    var rise: Double = 0
    var renderMode: Int = 0
    var fontName: String? = nil
    var fontSize: Double = 0
}

struct GState {
    var ctm: CGAffineTransform = .identity
    var text = TextParams()
    /// The operators that set the current fill colour, so it can be restored.
    var fillSpaceOp: String? = nil
    var fillColorOp: String? = nil
    var fillColor: RGBColor = .black
    var fillComponents = 1
    var lineWidth: Double = 1
}

/// One text-showing operator (Tj, TJ, ' or ").
public struct TextRun {
    public let id: Int
    let unitIndex: Int
    let opIndex: Int
    public let op: String
    public let font: PDFFont
    let state: GState
    /// Text matrix where the first glyph is drawn.
    let startTm: CGAffineTransform
    /// Line matrix and the horizontal offset from it after the operator.
    let tlmAfter: CGAffineTransform
    let offsetAfter: Double
    public let text: String
    /// Horizontal extent in text space.
    public let advance: Double
    public let glyphCount: Int
    public let undecodable: Int
    /// The run's corners in user space: bottom-left, bottom-right, top-right, top-left.
    public let quad: [CGPoint]
    public let baselineStart: CGPoint
    public let baselineEnd: CGPoint

    public var fontSize: Double { state.text.fontSize }
    public var color: RGBColor { state.fillColor }
    public var bounds: CGRect { CGRect.enclosing(quad) }

    /// Text space -> user space for the start of the run.
    var startMatrix: CGAffineTransform { startTm.concatenating(state.ctm) }

    /// The size the text appears at on the page, in points.
    public var visualFontSize: Double {
        let m = startMatrix
        return abs(fontSize) * hypot(m.c, m.d)
    }

    /// Rotation of the baseline in degrees.
    public var angle: Double {
        let m = startMatrix
        return atan2(m.b, m.a) * 180 / .pi
    }
}

/// Runs that read as one line of text; the unit of editing.
public struct TextLine: Identifiable {
    public let id: Int
    public let runs: [TextRun]
    public let text: String

    public var font: PDFFont { runs[0].font }
    public var visualFontSize: Double { runs[0].visualFontSize }
    public var color: RGBColor { runs[0].color }
    public var angle: Double { runs[0].angle }
    public var bounds: CGRect { runs.map(\.bounds).reduce(CGRect.null) { $0.union($1) } }
    public var baselineStart: CGPoint { runs[0].baselineStart }
    /// Corners along the text: bottom-left, bottom-right, top-right, top-left.
    public var quad: [CGPoint] {
        let f = runs[0].quad, l = runs[runs.count - 1].quad
        return [f[0], l[1], l[2], f[3]]
    }

    /// Why the line cannot be edited, or nil if it can.
    public var notEditableReason: String? {
        if font.isVertical { return "Vertical text can't be edited." }
        if runs[0].fontSize == 0 { return "This text has no size." }
        return nil
    }
}

/// An image drawn by the page.
public struct ImageItem: Identifiable {
    public let id: Int
    let unitIndex: Int
    let opIndex: Int
    public let isInline: Bool
    /// Maps the unit square to user space.
    public let ctm: CGAffineTransform
    /// The image XObject drawn, when it is an indirect object.
    var xobject: ObjRef? = nil
    public var bounds: CGRect { CGRect(x: 0, y: 0, width: 1, height: 1).applying(ctm) }
    /// Corners as drawn: bottom-left, bottom-right, top-right, top-left of the
    /// image's own square.
    public var quad: [CGPoint] { [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)].map { $0.applying(ctm) } }
    /// How far the image's bottom edge is turned from horizontal, in degrees.
    public var angle: Double { atan2(Double(ctm.b), Double(ctm.a)) * 180 / .pi }
}

/// A painted path: the operators from its first construction operator to the
/// one that paints it.
struct PathItem {
    let unitIndex: Int
    let firstOp: Int
    let lastOp: Int
    let ctm: CGAffineTransform
    /// Page-space bounds of the path's points, widened by the line width when stroked.
    let bounds: CGRect
    /// The path also sets the clipping path (W or W*), which lasts beyond it.
    let clips: Bool
}

extension CGRect {
    static func enclosing(_ pts: [CGPoint]) -> CGRect {
        guard let f = pts.first else { return .null }
        var minX = f.x, maxX = f.x, minY = f.y, maxY = f.y
        for p in pts { minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

extension CGAffineTransform {
    init(_ a: [Double]) {
        self.init(a: a[0], b: a[1], c: a[2], d: a[3], tx: a[4], ty: a[5])
    }
    var operandString: String {
        [a, b, c, d, tx, ty].map { PDFSerializer.formatNumber(Double($0)) }.joined(separator: " ")
    }
}

/// Walks a page's content, recording text runs and images.
struct ContentInterpreter {
    let file: PDFFile
    var units: [StreamUnit] = []
    var runs: [TextRun] = []
    var images: [ImageItem] = []
    var paths: [PathItem] = []
    var fonts: [String: PDFFont] = [:]   // keyed by unit index + resource name
    private var fontsByRef: [ObjRef: PDFFont] = [:]
    var finalDepth = 0
    var finalCTM: CGAffineTransform = .identity

    init(file: PDFFile) { self.file = file }

    mutating func run(page: PDFFile.PageInfo) {
        let unit = StreamUnit(owner: .page, bytes: file.contentBytes(of: page), resources: page.resources)
        var gs = GState()
        var stack: [GState] = []
        interpret(unit, gs: &gs, stack: &stack, depth: 0, isPage: true)
    }

    private mutating func font(named name: String, unitIndex: Int) -> PDFFont? {
        let key = "\(unitIndex)/\(name)"
        if let f = fonts[key] { return f }
        let unit = units[unitIndex]
        let fontDict = file.resolveDict(unit.resources["Font"])
        guard let entry = fontDict?[name] else { return nil }
        let ref = entry.refValue
        if let r = ref, let f = fontsByRef[r] { fonts[key] = f; return f }
        guard let d = file.resolveDict(entry) else { return nil }
        let f = PDFFont(resourceName: name, ref: ref, dict: d, file: file)
        if let r = ref { fontsByRef[r] = f }
        fonts[key] = f
        return f
    }

    private mutating func interpret(_ unit: StreamUnit, gs: inout GState, stack: inout [GState], depth: Int, isPage: Bool) {
        units.append(unit)
        let unitIndex = units.count - 1
        var tm = CGAffineTransform.identity
        var tlm = CGAffineTransform.identity
        var lineOffset = 0.0
        let baseDepth = stack.count
        var pathStart: Int?
        var pathPoints: [CGPoint] = []
        var pathClips = false
        func addPoints(_ n: [Double]) {
            var i = 0
            while i + 1 < n.count { pathPoints.append(CGPoint(x: n[i], y: n[i + 1]).applying(gs.ctm)); i += 2 }
        }

        func nums(_ ops: [PDFObject]) -> [Double] { ops.compactMap { $0.doubleValue } }

        for (opIndex, op) in unit.ops.enumerated() {
            let o = op.operands
            switch op.op {
            case "q": stack.append(gs)
            case "Q": if stack.count > baseDepth, let s = stack.popLast() { gs = s }
            case "cm":
                let n = nums(o)
                if n.count == 6 { gs.ctm = CGAffineTransform(n).concatenating(gs.ctm) }
            case "BT":
                tm = .identity; tlm = .identity; lineOffset = 0
            case "ET": break
            case "w": gs.lineWidth = o.first?.doubleValue ?? 1
            case "m", "l", "c", "v", "y", "h", "re":
                if pathStart == nil { pathStart = opIndex; pathPoints = []; pathClips = false }
                let n = nums(o)
                if op.op == "re", n.count == 4 {
                    addPoints([n[0], n[1], n[0] + n[2], n[1], n[0] + n[2], n[1] + n[3], n[0], n[1] + n[3]])
                } else {
                    addPoints(n)
                }
            case "W", "W*":
                pathClips = true
            case "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n":
                if let first = pathStart, op.op != "n" || pathClips {
                    var r = CGRect.enclosing(pathPoints)
                    if ["S", "s", "B", "B*", "b", "b*"].contains(op.op) {
                        let scale = sqrt(abs(gs.ctm.a * gs.ctm.d - gs.ctm.b * gs.ctm.c))
                        let pad = max(gs.lineWidth, 1) * scale / 2
                        r = r.insetBy(dx: -pad, dy: -pad)
                    }
                    paths.append(PathItem(unitIndex: unitIndex, firstOp: first, lastOp: opIndex, ctm: gs.ctm,
                                          bounds: r, clips: pathClips || op.op == "n"))
                }
                pathStart = nil
            case "Tc": gs.text.charSpacing = o.first?.doubleValue ?? 0
            case "Tw": gs.text.wordSpacing = o.first?.doubleValue ?? 0
            case "Tz": gs.text.hScale = (o.first?.doubleValue ?? 100) / 100
            case "TL": gs.text.leading = o.first?.doubleValue ?? 0
            case "Ts": gs.text.rise = o.first?.doubleValue ?? 0
            case "Tr": gs.text.renderMode = o.first?.intValue ?? 0
            case "Tf":
                if o.count >= 2 {
                    gs.text.fontName = o[0].nameValue
                    gs.text.fontSize = o[1].doubleValue ?? 0
                }
            case "Td", "TD":
                let n = nums(o)
                if n.count == 2 {
                    if op.op == "TD" { gs.text.leading = -n[1] }
                    tlm = CGAffineTransform(translationX: n[0], y: n[1]).concatenating(tlm)
                    tm = tlm; lineOffset = 0
                }
            case "Tm":
                let n = nums(o)
                if n.count == 6 { tlm = CGAffineTransform(n); tm = tlm; lineOffset = 0 }
            case "T*":
                tlm = CGAffineTransform(translationX: 0, y: -gs.text.leading).concatenating(tlm)
                tm = tlm; lineOffset = 0
            case "Tj", "TJ", "'", "\"":
                if op.op == "'" || op.op == "\"" {
                    if op.op == "\"", o.count >= 3 {
                        gs.text.wordSpacing = o[0].doubleValue ?? 0
                        gs.text.charSpacing = o[1].doubleValue ?? 0
                    }
                    tlm = CGAffineTransform(translationX: 0, y: -gs.text.leading).concatenating(tlm)
                    tm = tlm; lineOffset = 0
                }
                guard let fname = gs.text.fontName, let f = font(named: fname, unitIndex: unitIndex) else { continue }
                let items: [PDFObject] = op.op == "TJ" ? (o.first?.arrayValue ?? []) : (o.last.map { [$0] } ?? [])
                let startTm = tm
                let startOffset = lineOffset
                var text = ""
                var glyphCount = 0
                var bad = 0
                let fs = gs.text.fontSize, th = gs.text.hScale
                for item in items {
                    if let n = item.doubleValue {
                        let tx = -(n / 1000) * fs * th
                        tm = CGAffineTransform(translationX: tx, y: 0).concatenating(tm)
                        lineOffset += tx
                        // A wide gap between glyphs reads as a space.
                        if n < -200, !text.isEmpty, text.last != " " { text += " " }
                        continue
                    }
                    guard let bytes = item.stringBytes else { continue }
                    for g in f.decode(bytes) {
                        f.usedCodes.insert(g.code)
                        glyphCount += 1
                        if let u = g.unicode { text += u } else { text += "\u{FFFD}"; bad += 1 }
                        var tx = (g.width / 1000) * fs + gs.text.charSpacing
                        if g.length == 1, g.code == 32 { tx += gs.text.wordSpacing }
                        tx *= th
                        tm = CGAffineTransform(translationX: tx, y: 0).concatenating(tm)
                        lineOffset += tx
                    }
                }
                let advance = lineOffset - startOffset
                let m = startTm.concatenating(gs.ctm)
                let lo = gs.text.rise + f.descent / 1000 * fs
                let hi = gs.text.rise + f.ascent / 1000 * fs
                let quad = [CGPoint(x: 0, y: lo), CGPoint(x: advance, y: lo), CGPoint(x: advance, y: hi), CGPoint(x: 0, y: hi)].map { $0.applying(m) }
                let run = TextRun(id: runs.count, unitIndex: unitIndex, opIndex: opIndex, op: op.op, font: f, state: gs,
                                  startTm: startTm, tlmAfter: tlm, offsetAfter: lineOffset, text: text,
                                  advance: advance, glyphCount: glyphCount, undecodable: bad, quad: quad,
                                  baselineStart: CGPoint(x: 0, y: gs.text.rise).applying(m),
                                  baselineEnd: CGPoint(x: advance, y: gs.text.rise).applying(m))
                if glyphCount > 0 { runs.append(run) }
            case "g", "rg", "k":
                let n = nums(o)
                gs.fillSpaceOp = nil
                gs.fillColorOp = ContentParser.serialize(op.op, o)
                gs.fillColor = rgb(n)
                gs.fillComponents = n.count
            case "cs":
                gs.fillSpaceOp = ContentParser.serialize(op.op, o)
                gs.fillColorOp = nil
                gs.fillColor = .black
                gs.fillComponents = componentCount(colorSpace: o.first, resources: unit.resources)
            case "sc", "scn":
                gs.fillColorOp = ContentParser.serialize(op.op, o)
                let n = nums(o)
                if n.count == gs.fillComponents || gs.fillComponents == 0 { gs.fillColor = rgb(n) }
            case "Do":
                guard let name = o.first?.nameValue,
                      let xobjs = file.resolveDict(unit.resources["XObject"]),
                      let entry = xobjs[name] else { continue }
                let xo = file.resolve(entry)
                guard case .stream(let s) = xo else { continue }
                let sub = s.dict["Subtype"]?.nameValue
                if sub == "Image" {
                    images.append(ImageItem(id: images.count, unitIndex: unitIndex, opIndex: opIndex, isInline: false, ctm: gs.ctm,
                                            xobject: entry.refValue))
                } else if sub == "Form", depth < 12, let ref = entry.refValue {
                    guard let data = try? s.decoded() else { continue }
                    var inner = gs
                    if let m = s.dict["Matrix"]?.arrayValue?.compactMap({ file.resolve($0).doubleValue }), m.count == 6 {
                        inner.ctm = CGAffineTransform(m).concatenating(gs.ctm)
                    }
                    let res = file.resolveDict(s.dict["Resources"]) ?? unit.resources
                    let child = StreamUnit(owner: .xobject(ref), bytes: [UInt8](data), resources: res)
                    var innerStack: [GState] = []
                    interpret(child, gs: &inner, stack: &innerStack, depth: depth + 1, isPage: false)
                }
            case "BI":
                images.append(ImageItem(id: images.count, unitIndex: unitIndex, opIndex: opIndex, isInline: true, ctm: gs.ctm))
            default:
                break
            }
        }
        if isPage {
            finalDepth = stack.count
            finalCTM = gs.ctm
        }
    }

    private func componentCount(colorSpace: PDFObject?, resources: PDFDict) -> Int {
        guard let name = colorSpace?.nameValue else { return 1 }
        switch name {
        case "DeviceGray", "G", "CalGray": return 1
        case "DeviceRGB", "RGB", "CalRGB": return 3
        case "DeviceCMYK", "CMYK": return 4
        case "Pattern": return 0
        default:
            let cs = file.resolve(file.resolveDict(resources["ColorSpace"])?[name])
            if let a = cs.arrayValue, let kind = a.first?.nameValue {
                switch kind {
                case "ICCBased":
                    if a.count > 1, let n = file.resolve(a[1]).dictValue?["N"]?.intValue { return n }
                    return 3
                case "CalRGB", "Lab": return 3
                case "CalGray": return 1
                case "Indexed", "Separation", "DeviceN": return 0
                default: return 0
                }
            }
            return 0
        }
    }

    private func rgb(_ n: [Double]) -> RGBColor {
        switch n.count {
        case 1: return RGBColor(r: n[0], g: n[0], b: n[0])
        case 3: return RGBColor(r: n[0], g: n[1], b: n[2])
        case 4:
            let k = n[3]
            return RGBColor(r: (1 - n[0]) * (1 - k), g: (1 - n[1]) * (1 - k), b: (1 - n[2]) * (1 - k))
        default: return .black
        }
    }
}

enum LineBuilder {
    /// Groups runs into lines: same stream, font, size, colour and baseline, and
    /// close together along the baseline.
    static func lines(from runs: [TextRun]) -> [TextLine] {
        var lines: [TextLine] = []
        var current: [TextRun] = []
        var text = ""

        func flush() {
            if !current.isEmpty {
                lines.append(TextLine(id: lines.count, runs: current, text: text))
            }
            current = []
            text = ""
        }

        for run in runs {
            if let last = current.last, continues(last, with: run) {
                let em = max(last.visualFontSize, 0.1)
                let gap = projectedGap(from: last, to: run)
                if gap > em * 0.18, text.last != " ", run.text.first != " " { text += " " }
                current.append(run)
                text += run.text
            } else {
                flush()
                current = [run]
                text = run.text
            }
        }
        flush()
        return lines
    }

    private static func projectedGap(from a: TextRun, to b: TextRun) -> Double {
        let dx = a.baselineEnd.x - a.baselineStart.x, dy = a.baselineEnd.y - a.baselineStart.y
        let len = hypot(dx, dy)
        let ux: Double, uy: Double
        if len > 0.001 { ux = dx / len; uy = dy / len } else {
            let ang = a.angle * .pi / 180
            ux = cos(ang); uy = sin(ang)
        }
        return (b.baselineStart.x - a.baselineEnd.x) * ux + (b.baselineStart.y - a.baselineEnd.y) * uy
    }

    private static func continues(_ a: TextRun, with b: TextRun) -> Bool {
        guard a.unitIndex == b.unitIndex,
              a.font === b.font,
              abs(a.fontSize - b.fontSize) < 0.01,
              a.color == b.color,
              a.state.text.renderMode == b.state.text.renderMode,
              abs(a.angle - b.angle) < 1 else { return false }
        let em = max(a.visualFontSize, 0.1)
        // Distance of b's start from a's baseline.
        let ang = a.angle * .pi / 180
        let nx = -sin(ang), ny = cos(ang)
        let off = (b.baselineStart.x - a.baselineStart.x) * nx + (b.baselineStart.y - a.baselineStart.y) * ny
        guard abs(off) < em * 0.2 else { return false }
        let gap = projectedGap(from: a, to: b)
        return gap > -em * 0.6 && gap < em * 1.2
    }
}
