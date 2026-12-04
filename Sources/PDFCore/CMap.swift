import Foundation

/// A CMap: either a ToUnicode map (codes -> text) or an encoding CMap for a
/// composite font (codes -> CIDs). Only the parts PDFs actually use.
final class CMap {
    struct Range {
        var lo: UInt32
        var hi: UInt32
        var length: Int
    }
    struct UnicodeRange {
        var lo: UInt32, hi: UInt32, length: Int
        var base: [UInt8]?      // destination string bytes for `lo`, incremented per code
        var list: [String]?     // explicit destinations
    }
    struct CIDRange { var lo: UInt32, hi: UInt32, length: Int, cid: Int }

    var codespaces: [Range] = []
    private(set) var unicodeChars: [UInt64: String] = [:]
    private var unicodeRanges: [UnicodeRange] = []
    private var cidChars: [UInt64: Int] = [:]
    private var cidRanges: [CIDRange] = []
    var usesIdentity = false
    var isVertical = false

    static func key(_ code: UInt32, _ len: Int) -> UInt64 { UInt64(len) << 32 | UInt64(code) }

    init(bytes: [UInt8]) {
        var lx = Lexer(bytes)
        var lastName: String? = nil
        var operands: [Token] = []
        func hexValue(_ t: Token) -> (UInt32, Int)? {
            guard case .hexString(let d) = t, !d.isEmpty, d.count <= 4 else {
                if case .string(let d) = t, !d.isEmpty, d.count <= 4 {
                    return (d.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }, d.count)
                }
                return nil
            }
            return (d.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }, d.count)
        }
        while true {
            let t = lx.next()
            switch t {
            case .eof:
                return
            case .name(let n):
                if n == "WMode" {
                    if case .int(let v) = lx.next() { isVertical = v == 1 }
                } else {
                    lastName = n
                }
            case .keyword(let k):
                switch k {
                case "usecmap":
                    if let n = lastName, n.hasPrefix("Identity") { usesIdentity = true; isVertical = n.hasSuffix("V") }
                case "begincodespacerange":
                    while true {
                        let a = lx.next()
                        if case .keyword = a { break }
                        if case .eof = a { return }
                        let b = lx.next()
                        if let (lo, len) = hexValue(a), let (hi, _) = hexValue(b) {
                            codespaces.append(Range(lo: lo, hi: hi, length: len))
                        }
                    }
                case "beginbfchar":
                    while true {
                        let a = lx.next()
                        if case .keyword = a { break }
                        if case .eof = a { return }
                        let b = lx.next()
                        guard let (code, len) = hexValue(a) else { continue }
                        switch b {
                        case .hexString(let d), .string(let d):
                            unicodeChars[CMap.key(code, len)] = CMap.utf16(d)
                        case .name(let n):
                            if let u = Encodings.unicode(forGlyph: n) { unicodeChars[CMap.key(code, len)] = u }
                        default: break
                        }
                    }
                case "beginbfrange":
                    while true {
                        let a = lx.next()
                        if case .keyword = a { break }
                        if case .eof = a { return }
                        let b = lx.next()
                        guard let (lo, len) = hexValue(a), let (hi, _) = hexValue(b), hi >= lo else {
                            _ = lx.next(); continue
                        }
                        let c = lx.next()
                        switch c {
                        case .hexString(let d), .string(let d):
                            unicodeRanges.append(UnicodeRange(lo: lo, hi: hi, length: len, base: [UInt8](d), list: nil))
                        case .arrayOpen:
                            var list: [String] = []
                            while true {
                                let e = lx.next()
                                if case .arrayClose = e { break }
                                if case .eof = e { break }
                                if case .hexString(let d) = e { list.append(CMap.utf16(d)) }
                                else if case .string(let d) = e { list.append(CMap.utf16(d)) }
                                else if case .name(let n) = e { list.append(Encodings.unicode(forGlyph: n) ?? "") }
                            }
                            unicodeRanges.append(UnicodeRange(lo: lo, hi: hi, length: len, base: nil, list: list))
                        default: break
                        }
                    }
                case "begincidrange":
                    while true {
                        let a = lx.next()
                        if case .keyword = a { break }
                        if case .eof = a { return }
                        let b = lx.next()
                        let c = lx.next()
                        if let (lo, len) = hexValue(a), let (hi, _) = hexValue(b), case .int(let cid) = c {
                            cidRanges.append(CIDRange(lo: lo, hi: hi, length: len, cid: cid))
                        }
                    }
                case "begincidchar":
                    while true {
                        let a = lx.next()
                        if case .keyword = a { break }
                        if case .eof = a { return }
                        let b = lx.next()
                        if let (code, len) = hexValue(a), case .int(let cid) = b {
                            cidChars[CMap.key(code, len)] = cid
                        }
                    }
                default: break
                }
                operands.removeAll()
            default:
                operands.append(t)
            }
        }
    }

    /// An Identity CMap (2-byte codes, CID = code).
    init(identityVertical: Bool) {
        codespaces = [Range(lo: 0, hi: 0xFFFF, length: 2)]
        usesIdentity = true
        isVertical = identityVertical
    }

    static func utf16(_ d: Data) -> String {
        var b = [UInt8](d)
        if b.count == 1 { return String(UnicodeScalar(b[0])) }
        if b.count % 2 == 1 { b.insert(0, at: 0) }
        return String(data: Data(b), encoding: .utf16BigEndian) ?? ""
    }

    /// Reads one character code from `bytes` at `i` using the codespace ranges.
    func nextCode(_ bytes: [UInt8], at i: Int) -> (code: UInt32, length: Int) {
        if codespaces.isEmpty {
            // No codespace: assume 2-byte codes (what Identity-H uses).
            let n = min(2, bytes.count - i)
            var v: UInt32 = 0
            for k in 0..<n { v = v << 8 | UInt32(bytes[i + k]) }
            return (v, max(n, 1))
        }
        var v: UInt32 = 0
        for len in 1...4 {
            guard i + len <= bytes.count else { break }
            v = v << 8 | UInt32(bytes[i + len - 1])
            for r in codespaces where r.length == len {
                if v >= r.lo, v <= r.hi { return (v, len) }
            }
        }
        // Not in any codespace: take the shortest declared length.
        let len = min(codespaces.map(\.length).min() ?? 1, bytes.count - i)
        var w: UInt32 = 0
        for k in 0..<max(len, 1) { w = w << 8 | UInt32(bytes[i + k]) }
        return (w, max(len, 1))
    }

    func unicode(_ code: UInt32, length: Int) -> String? {
        if let s = unicodeChars[CMap.key(code, length)] { return s }
        for r in unicodeRanges where r.length == length && code >= r.lo && code <= r.hi {
            let off = Int(code - r.lo)
            if let list = r.list { return off < list.count ? list[off] : nil }
            if var base = r.base, !base.isEmpty {
                // Add the offset to the destination, treated as a big-endian integer.
                var carry = off
                var k = base.count - 1
                while carry > 0, k >= 0 {
                    let sum = Int(base[k]) + carry
                    base[k] = UInt8(sum & 0xFF)
                    carry = sum >> 8
                    k -= 1
                }
                return CMap.utf16(Data(base))
            }
        }
        return nil
    }

    /// Every (code, length) -> text pair the map defines; used to encode new text.
    func allUnicodeMappings(limit: Int = 70_000) -> [(UInt32, Int, String)] {
        var out: [(UInt32, Int, String)] = unicodeChars.map { (UInt32($0.key & 0xFFFF_FFFF), Int($0.key >> 32), $0.value) }
        for r in unicodeRanges {
            guard out.count < limit else { break }
            var c = r.lo
            while c <= r.hi, out.count < limit {
                if let u = unicode(c, length: r.length) { out.append((c, r.length, u)) }
                if c == UInt32.max { break }
                c += 1
            }
        }
        return out
    }

    var hasUnicode: Bool { !unicodeChars.isEmpty || !unicodeRanges.isEmpty }

    func cid(_ code: UInt32, length: Int) -> Int {
        if usesIdentity && cidChars.isEmpty && cidRanges.isEmpty { return Int(code) }
        if let c = cidChars[CMap.key(code, length)] { return c }
        for r in cidRanges where r.length == length && code >= r.lo && code <= r.hi {
            return r.cid + Int(code - r.lo)
        }
        return usesIdentity ? Int(code) : 0
    }
}
