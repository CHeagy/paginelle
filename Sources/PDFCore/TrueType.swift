import Foundation

/// Just enough of a TrueType reader to answer "does this embedded (often
/// subsetted) font actually contain a glyph for this character?".
struct TrueTypeInfo {
    private let b: [UInt8]
    private var tables: [String: (offset: Int, length: Int)] = [:]
    private var loca: [Int] = []
    let numGlyphs: Int
    /// cmap subtables we understand, keyed by (platform << 16 | encoding).
    private var cmaps: [UInt32: [UInt32: Int]] = [:]

    init?(data: Data) {
        b = [UInt8](data)
        guard b.count > 12 else { return nil }
        let numTables = Int(TrueTypeInfo.u16(b, 4))
        guard 12 + numTables * 16 <= b.count else { return nil }
        for i in 0..<numTables {
            let p = 12 + i * 16
            let tag = String(bytes: b[p..<p + 4], encoding: .ascii) ?? ""
            let off = Int(TrueTypeInfo.u32(b, p + 8)), len = Int(TrueTypeInfo.u32(b, p + 12))
            if off + len <= b.count { tables[tag] = (off, len) }
        }
        guard let head = tables["head"], let maxp = tables["maxp"], head.length >= 54 else { return nil }
        let longLoca = TrueTypeInfo.u16(b, head.offset + 50) == 1
        numGlyphs = Int(TrueTypeInfo.u16(b, maxp.offset + 4))
        if let l = tables["loca"] {
            var offs: [Int] = []
            offs.reserveCapacity(numGlyphs + 1)
            for g in 0...numGlyphs {
                if longLoca {
                    let p = l.offset + g * 4
                    guard p + 4 <= l.offset + l.length else { break }
                    offs.append(Int(TrueTypeInfo.u32(b, p)))
                } else {
                    let p = l.offset + g * 2
                    guard p + 2 <= l.offset + l.length else { break }
                    offs.append(Int(TrueTypeInfo.u16(b, p)) * 2)
                }
            }
            loca = offs
        }
        if let c = tables["cmap"] { readCmap(c.offset) }
    }

    static func u16(_ b: [UInt8], _ p: Int) -> UInt16 {
        guard p + 1 < b.count else { return 0 }
        return UInt16(b[p]) << 8 | UInt16(b[p + 1])
    }
    static func u32(_ b: [UInt8], _ p: Int) -> UInt32 {
        guard p + 3 < b.count else { return 0 }
        return UInt32(b[p]) << 24 | UInt32(b[p + 1]) << 16 | UInt32(b[p + 2]) << 8 | UInt32(b[p + 3])
    }

    private mutating func readCmap(_ base: Int) {
        let n = Int(TrueTypeInfo.u16(b, base + 2))
        for i in 0..<n {
            let rec = base + 4 + i * 8
            let platform = UInt32(TrueTypeInfo.u16(b, rec)), encoding = UInt32(TrueTypeInfo.u16(b, rec + 2))
            let off = base + Int(TrueTypeInfo.u32(b, rec + 4))
            let format = TrueTypeInfo.u16(b, off)
            var map: [UInt32: Int] = [:]
            switch format {
            case 0:
                for c in 0..<256 where off + 6 + c < b.count { map[UInt32(c)] = Int(b[off + 6 + c]) }
            case 4:
                let segX2 = Int(TrueTypeInfo.u16(b, off + 6))
                let ends = off + 14, starts = ends + segX2 + 2, deltas = starts + segX2, ranges = deltas + segX2
                for s in 0..<(segX2 / 2) {
                    let end = Int(TrueTypeInfo.u16(b, ends + s * 2))
                    let start = Int(TrueTypeInfo.u16(b, starts + s * 2))
                    let delta = Int(TrueTypeInfo.u16(b, deltas + s * 2))
                    let rangeOff = Int(TrueTypeInfo.u16(b, ranges + s * 2))
                    guard start <= end, end != 0xFFFF || start != 0xFFFF else { continue }
                    for c in start...end {
                        var g: Int
                        if rangeOff == 0 {
                            g = (c + delta) & 0xFFFF
                        } else {
                            let p = ranges + s * 2 + rangeOff + (c - start) * 2
                            g = Int(TrueTypeInfo.u16(b, p))
                            if g != 0 { g = (g + delta) & 0xFFFF }
                        }
                        if g != 0 { map[UInt32(c)] = g }
                    }
                }
            case 6:
                let first = Int(TrueTypeInfo.u16(b, off + 6)), count = Int(TrueTypeInfo.u16(b, off + 8))
                for k in 0..<count { map[UInt32(first + k)] = Int(TrueTypeInfo.u16(b, off + 10 + k * 2)) }
            case 12:
                let groups = Int(TrueTypeInfo.u32(b, off + 12))
                for k in 0..<min(groups, 10_000) {
                    let p = off + 16 + k * 12
                    let s = TrueTypeInfo.u32(b, p), e = TrueTypeInfo.u32(b, p + 4), g = TrueTypeInfo.u32(b, p + 8)
                    guard e >= s, e - s < 70_000 else { continue }
                    for c in s...e { map[c] = Int(g + (c - s)) }
                }
            default:
                continue
            }
            cmaps[platform << 16 | encoding] = map
        }
    }

    /// Whether the glyph has an outline (or, for glyph 0..., exists at all).
    func glyphHasData(_ gid: Int) -> Bool {
        guard gid > 0, gid < numGlyphs else { return false }
        guard gid + 1 < loca.count else { return true } // no loca (CFF-flavoured): assume present
        return loca[gid + 1] > loca[gid]
    }

    /// Glyph for a code in a simple TrueType font, following PDF 1.7 §9.6.6.4.
    func glyphForSimpleCode(_ code: UInt32, unicode: String?, symbolic: Bool) -> Int? {
        if let m = cmaps[3 << 16 | 0] {
            if let g = m[0xF000 + code] ?? m[code] { return g }
        }
        if !symbolic, let m = cmaps[3 << 16 | 1], let u = unicode?.unicodeScalars.first, let g = m[u.value] { return g }
        if let m = cmaps[1 << 16 | 0], let g = m[code] { return g }
        if let m = cmaps[3 << 16 | 1], let u = unicode?.unicodeScalars.first, let g = m[u.value] { return g }
        return nil
    }

    var hasCmap: Bool { !cmaps.isEmpty }
}
