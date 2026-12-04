import Foundation
import CoreText
import CoreGraphics

/// One glyph decoded from a string in a text-showing operator.
public struct DecodedGlyph {
    public var code: UInt32
    public var length: Int
    public var unicode: String?
    /// Advance width in thousandths of an em.
    public var width: Double
}

/// A font as used by page content: how its bytes map to characters and widths,
/// and which characters it can still draw.
public final class PDFFont {
    public let resourceName: String
    public let ref: ObjRef?
    public let subtype: String
    /// The PostScript name without any subset tag ("ABCDEF+").
    public let baseFont: String
    public let isSubset: Bool
    public let isComposite: Bool
    public private(set) var isVertical = false
    public let flags: Int
    /// Ascent and descent in thousandths of an em.
    public private(set) var ascent: Double = 800
    public private(set) var descent: Double = -200

    private var cmap: CMap?             // composite fonts: code -> CID
    private var toUnicode: CMap?
    private var simpleUnicode: [Int: String] = [:]
    private var widths: [Int: Double] = [:]   // simple: by code, composite: by CID
    private var defaultWidth: Double = 0
    private var fontMatrixScale: Double = 1   // Type3 glyph space -> thousandths of em
    private var trueType: TrueTypeInfo?
    private var cidToGID: [Int]?           // nil means identity
    private var hasEmbeddedProgram = false
    private var widthsAreSparse = false
    private var systemFont: CTFont?        // metrics for unembedded standard fonts
    /// Codes this page draws with the font; a subset certainly contains these.
    public internal(set) var usedCodes: Set<UInt32> = []

    init(resourceName: String, ref: ObjRef?, dict: PDFDict, file: PDFFile) {
        self.resourceName = resourceName
        self.ref = ref
        subtype = dict["Subtype"]?.nameValue ?? "Type1"
        let rawBase = file.resolve(dict["BaseFont"]).nameValue ?? (dict["Name"]?.nameValue ?? "")
        if rawBase.count > 7, rawBase.dropFirst(6).first == "+",
           rawBase.prefix(6).allSatisfy({ $0.isUppercase && $0.isLetter }) {
            baseFont = String(rawBase.dropFirst(7)); isSubset = true
        } else {
            baseFont = rawBase; isSubset = false
        }
        isComposite = subtype == "Type0"

        var descriptor: PDFDict? = nil
        var descendant: PDFDict? = nil
        if isComposite {
            descendant = file.resolveDict(file.resolveArray(dict["DescendantFonts"])?.first)
            descriptor = file.resolveDict(descendant?["FontDescriptor"])
        } else {
            descriptor = file.resolveDict(dict["FontDescriptor"])
        }
        flags = file.resolve(descriptor?["Flags"]).intValue ?? 0
        if let a = file.resolve(descriptor?["Ascent"]).doubleValue, a != 0 { ascent = a }
        if let d = file.resolve(descriptor?["Descent"]).doubleValue, d != 0 { descent = d }
        if ascent - descent < 300 { ascent = 800; descent = -200 }

        // Embedded font program (for glyph availability checks).
        for key in ["FontFile2", "FontFile3", "FontFile"] {
            if case .stream(let s) = file.resolve(descriptor?[key]) {
                hasEmbeddedProgram = true
                if key == "FontFile2" || (key == "FontFile3" && s.dict["Subtype"]?.nameValue == "OpenType"),
                   let data = try? s.decoded() {
                    trueType = TrueTypeInfo(data: data)
                }
            }
        }

        if case .stream(let tu) = file.resolve(dict["ToUnicode"]), let d = try? tu.decoded() {
            let m = CMap(bytes: [UInt8](d))
            if m.hasUnicode { toUnicode = m }
        }

        if isComposite {
            switch file.resolve(dict["Encoding"]) {
            case .name(let n):
                cmap = CMap(identityVertical: n == "Identity-V")
                if n.hasSuffix("-V") { isVertical = true }
                if !n.hasPrefix("Identity") {
                    // A predefined CJK CMap we have no data for: codes are 2 bytes.
                    cmap?.usesIdentity = false
                }
            case .stream(let s):
                if let d = try? s.decoded() {
                    let m = CMap(bytes: [UInt8](d))
                    if m.codespaces.isEmpty { m.codespaces = [CMap.Range(lo: 0, hi: 0xFFFF, length: 2)] }
                    cmap = m
                    isVertical = m.isVertical
                }
            default:
                cmap = CMap(identityVertical: false)
            }
            defaultWidth = file.resolve(descendant?["DW"]).doubleValue ?? 1000
            if let w = file.resolveArray(descendant?["W"]) {
                var i = 0
                while i < w.count {
                    guard let first = file.resolve(w[i]).intValue else { i += 1; continue }
                    if i + 1 < w.count, case .array(let list) = file.resolve(w[i + 1]) {
                        for (k, v) in list.enumerated() { widths[first + k] = file.resolve(v).doubleValue ?? defaultWidth }
                        i += 2
                    } else if i + 2 < w.count, let last = file.resolve(w[i + 1]).intValue,
                              let v = file.resolve(w[i + 2]).doubleValue {
                        if last >= first, last - first < 70_000 {
                            for c in first...last { widths[c] = v }
                        }
                        i += 3
                    } else {
                        break
                    }
                }
            }
            switch file.resolve(descendant?["CIDToGIDMap"]) {
            case .stream(let s):
                if let d = try? s.decoded() {
                    let b = [UInt8](d)
                    cidToGID = stride(from: 0, to: b.count - 1, by: 2).map { Int(b[$0]) << 8 | Int(b[$0 + 1]) }
                }
            default: cidToGID = nil
            }
        } else {
            // Simple font: base encoding plus /Differences.
            var base: [Int: String]
            let symbolic = (flags & 4) != 0
            if subtype == "TrueType" && symbolic && dict["Encoding"] == nil {
                base = [:]
            } else {
                base = Encodings.standard
            }
            let enc = file.resolve(dict["Encoding"])
            if let n = enc.nameValue {
                base = Encodings.table(named: n)
            } else if let ed = enc.dictValue {
                if let n = ed["BaseEncoding"]?.nameValue { base = Encodings.table(named: n) }
                if let diffs = file.resolveArray(ed["Differences"]) {
                    var code = 0
                    for d in diffs {
                        switch file.resolve(d) {
                        case .int(let c): code = c
                        case .name(let n):
                            base[code] = Encodings.unicode(forGlyph: n)
                            code += 1
                        default: break
                        }
                    }
                }
            }
            simpleUnicode = base

            let first = file.resolve(dict["FirstChar"]).intValue ?? 0
            let missing = file.resolve(descriptor?["MissingWidth"]).doubleValue ?? 0
            defaultWidth = missing
            if let w = file.resolveArray(dict["Widths"]) {
                var zeros = 0
                for (k, v) in w.enumerated() {
                    let val = file.resolve(v).doubleValue ?? missing
                    widths[first + k] = val
                    let code = first + k
                    if val == 0, code >= 33, code <= 126 { zeros += 1 }
                }
                widthsAreSparse = zeros > 0
            }
            if subtype == "Type3" {
                if let m = file.resolveArray(dict["FontMatrix"])?.compactMap({ file.resolve($0).doubleValue }), m.count == 6 {
                    fontMatrixScale = m[0] * 1000
                }
                for (k, v) in widths { widths[k] = v * fontMatrixScale }
                if let bb = file.resolveArray(dict["FontBBox"])?.compactMap({ file.resolve($0).doubleValue }), bb.count == 4 {
                    let s = file.resolveArray(dict["FontMatrix"])?.compactMap { file.resolve($0).doubleValue }.dropFirst(3).first ?? 0.001
                    let top = bb[3] * s * 1000, bottom = bb[1] * s * 1000
                    if top - bottom > 300 { ascent = top; descent = bottom }
                }
            }
            if dict["Widths"] == nil && !hasEmbeddedProgram {
                // A standard 14 font: take metrics from the matching system font.
                systemFont = FontMatcher.ctFont(forPDFName: baseFont, flags: flags, size: 1000)
            }
        }
    }

    public var isSymbolic: Bool { (flags & 4) != 0 }

    /// Splits a string operand into glyphs.
    public func decode(_ data: Data) -> [DecodedGlyph] {
        let bytes = [UInt8](data)
        var out: [DecodedGlyph] = []
        var i = 0
        while i < bytes.count {
            var code: UInt32
            var len: Int
            if isComposite, let cmap {
                (code, len) = cmap.nextCode(bytes, at: i)
            } else {
                code = UInt32(bytes[i]); len = 1
            }
            i += len
            out.append(DecodedGlyph(code: code, length: len, unicode: unicode(code, length: len), width: width(code, length: len)))
        }
        return out
    }

    public func unicode(_ code: UInt32, length: Int) -> String? {
        if let tu = toUnicode, let s = tu.unicode(code, length: length) { return s }
        if isComposite { return nil }
        return simpleUnicode[Int(code)]
    }

    /// Advance width in thousandths of an em.
    public func width(_ code: UInt32, length: Int) -> Double {
        if isComposite {
            let cid = cmap?.cid(code, length: length) ?? Int(code)
            return widths[cid] ?? defaultWidth
        }
        if let w = widths[Int(code)] { return w }
        if let sf = systemFont, let u = simpleUnicode[Int(code)] {
            return FontMatcher.advance(of: u, in: sf)
        }
        return defaultWidth > 0 ? defaultWidth : 500
    }

    private func glyphExists(code: UInt32, length: Int) -> Bool {
        if usedCodes.contains(code) { return true }
        if let tt = trueType, tt.hasCmap || isComposite {
            if isComposite {
                let cid = cmap?.cid(code, length: length) ?? Int(code)
                let gid = cidToGID.map { cid < $0.count ? $0[cid] : 0 } ?? cid
                return tt.glyphHasData(gid)
            }
            let u = unicode(code, length: length)
            guard let gid = tt.glyphForSimpleCode(code, unicode: u, symbolic: isSymbolic) else { return false }
            return u == " " ? gid > 0 : tt.glyphHasData(gid)
        }
        if !hasEmbeddedProgram { return true }  // the viewer supplies the whole font
        if !isSubset {
            if let w = widths[Int(code)] { return w > 0 || unicode(code, length: length) == " " }
            return !isComposite
        }
        // A subset in a format we can't inspect: trust codes the producer marked with widths.
        if widthsAreSparse, let w = widths[Int(code)], w > 0 { return true }
        return false
    }

    /// Encodes text with this font, or returns nil when any character is
    /// missing from it. Each code is returned with its byte length.
    public func encode(_ text: String) -> [(code: UInt32, length: Int)]? {
        let reverse = reverseMap
        var out: [(UInt32, Int)] = []
        for ch in text {
            let s = String(ch)
            guard let options = reverse[s] ?? reverse[s.precomposedStringWithCanonicalMapping] else { return nil }
            guard let pick = options.first(where: { glyphExists(code: $0.0, length: $0.1) }) else { return nil }
            out.append(pick)
        }
        return out
    }

    /// Whether a character can be drawn with this font.
    public func canEncode(_ ch: Character) -> Bool { encode(String(ch)) != nil }

    private lazy var reverseMap: [String: [(UInt32, Int)]] = {
        var r: [String: [(UInt32, Int)]] = [:]
        func add(_ s: String, _ code: UInt32, _ len: Int) {
            // Prefer codes the page already uses: they are known to exist.
            if usedCodes.contains(code) { r[s, default: []].insert((code, len), at: 0) }
            else { r[s, default: []].append((code, len)) }
        }
        if let tu = toUnicode {
            for (code, len, s) in tu.allUnicodeMappings() { add(s, code, len) }
        }
        if !isComposite {
            for (code, s) in simpleUnicode.sorted(by: { $0.key < $1.key }) where r[s]?.contains(where: { $0.0 == UInt32(code) }) != true {
                add(s, UInt32(code), 1)
            }
        }
        // Non-breaking space and space can stand in for each other.
        if r[" "] == nil, let nb = r["\u{A0}"] { r[" "] = nb }
        return r
    }()

    /// Bytes for a code of the given length, big-endian.
    public static func bytes(for code: UInt32, length: Int) -> [UInt8] {
        (0..<length).reversed().map { UInt8((code >> (8 * UInt32($0))) & 0xFF) }
    }
}
