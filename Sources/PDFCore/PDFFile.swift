import Foundation

/// A parsed PDF file: its cross-reference data, trailer and objects (read lazily).
public final class PDFFile {
    enum XRefEntry {
        case offset(Int, gen: Int)
        case compressed(stream: Int, index: Int)
    }

    public let bytes: [UInt8]
    public private(set) var trailer = PDFDict()
    /// Offset of the newest cross-reference section, for incremental updates.
    public private(set) var startXRef: Int = 0
    /// Whether the newest cross-reference section is a stream (PDF 1.5+).
    public private(set) var usesXRefStream = false

    private var xref: [Int: XRefEntry] = [:]
    private var cache: [Int: PDFObject] = [:]
    private var objectStreamCache: [Int: [Int: PDFObject]] = [:]
    private var resolving: Set<Int> = []
    /// Objects whose stream /Length was missing or wrong when read.
    private var badStreamLengths: Set<Int> = []

    public convenience init(data: Data) throws {
        try self.init(bytes: [UInt8](data))
    }

    public convenience init(bytes: [UInt8]) throws {
        try self.init(bytes: bytes, allowEncrypted: false)
    }

    /// `allowEncrypted` opens an encrypted file far enough to read its
    /// unencrypted parts (the trailer and the encryption dictionary); its
    /// strings and streams stay encrypted, so nothing else is usable.
    init(bytes: [UInt8], allowEncrypted: Bool) throws {
        self.bytes = bytes
        do {
            try loadXRefChain()
        } catch {
            try reconstruct()
        }
        if trailer["Root"] == nil {
            try reconstruct()
        }
        if trailer["Encrypt"] != nil, !allowEncrypted {
            throw PDFError.unsupported("encrypted PDF")
        }
    }

    /// One past the highest object number in use.
    public var size: Int {
        max(trailer["Size"]?.intValue ?? 0, (xref.keys.max() ?? 0) + 1)
    }

    // MARK: Cross-reference loading

    private func loadXRefChain() throws {
        guard let sx = findStartXRef() else { throw PDFError.malformed("no startxref") }
        startXRef = sx
        var offset: Int? = sx
        var visited = Set<Int>()
        var first = true
        while let off = offset, !visited.contains(off) {
            visited.insert(off)
            guard off >= 0, off < bytes.count else { throw PDFError.malformed("xref offset out of range") }
            let section: PDFDict
            if matches("xref", at: skipWS(off)) {
                section = try readXRefTable(at: skipWS(off))
                if first { usesXRefStream = false }
                // Hybrid files keep extra entries in a stream named by /XRefStm.
                if let stm = section["XRefStm"]?.intValue, !visited.contains(stm) {
                    visited.insert(stm)
                    _ = try? readXRefStream(at: stm)
                }
            } else {
                section = try readXRefStream(at: off)
                if first { usesXRefStream = true }
            }
            if first {
                trailer = section
                for k in ["Length", "Filter", "DecodeParms", "W", "Index", "Type", "XRefStm", "Prev"] { trailer[k] = nil }
                first = false
            } else {
                for (k, v) in section.entries where trailer[k] == nil && ["Root", "Info", "ID", "Encrypt"].contains(k) {
                    trailer[k] = v
                }
            }
            offset = section["Prev"]?.intValue
        }
    }

    private func findStartXRef() -> Int? {
        let needle = Array("startxref".utf8)
        var i = bytes.count - needle.count
        let limit = max(0, bytes.count - 4096)
        while i >= limit {
            if bytes[i] == needle[0], Array(bytes[i..<i + needle.count]) == needle {
                var p = ObjectParser(bytes, pos: i + needle.count, allowRefs: false)
                if case .int(let o)? = try? p.parseObject() { return o }
                return nil
            }
            i -= 1
        }
        return nil
    }

    private func skipWS(_ p: Int) -> Int {
        var p = p
        while p < bytes.count, Lexer.isWhitespace(bytes[p]) { p += 1 }
        return p
    }

    private func matches(_ s: String, at p: Int) -> Bool {
        let a = Array(s.utf8)
        guard p + a.count <= bytes.count else { return false }
        return Array(bytes[p..<p + a.count]) == a
    }

    private func readXRefTable(at off: Int) throws -> PDFDict {
        var lx = Lexer(bytes, pos: off + 4)
        while true {
            let save = lx.pos
            let t = lx.next()
            if case .keyword("trailer") = t { break }
            guard case .int(let start) = t, case .int(let count) = lx.next() else {
                lx.pos = save
                throw PDFError.malformed("bad xref table")
            }
            for i in 0..<count {
                guard case .int(let o) = lx.next(), case .int(let g) = lx.next(), case .keyword(let kind) = lx.next() else {
                    throw PDFError.malformed("bad xref entry")
                }
                let num = start + i
                if xref[num] == nil {
                    if kind == "n" {
                        if o > 0 { xref[num] = .offset(o, gen: g) }
                    } else {
                        // Mark as known-free so older sections can't revive it.
                        xref[num] = .offset(-1, gen: g)
                    }
                }
            }
        }
        var p = ObjectParser(bytes, pos: lx.pos)
        guard case .dict(let d)? = try p.parseObject() else { throw PDFError.malformed("bad trailer") }
        return d
    }

    private func readXRefStream(at off: Int) throws -> PDFDict {
        guard case .stream(let s)? = try parseIndirectObject(at: off)?.1 else {
            throw PDFError.malformed("bad xref stream")
        }
        let data = [UInt8](try s.decoded())
        guard let w = s.dict["W"]?.arrayValue?.compactMap({ $0.intValue }), w.count == 3 else {
            throw PDFError.malformed("bad /W")
        }
        let size = s.dict["Size"]?.intValue ?? 0
        let index = s.dict["Index"]?.arrayValue?.compactMap { $0.intValue } ?? [0, size]
        let entryLen = w[0] + w[1] + w[2]
        var p = 0
        func field(_ width: Int, default def: Int) -> Int {
            if width == 0 { return def }
            var v = 0
            for _ in 0..<width {
                v = v << 8 | Int(p < data.count ? data[p] : 0)
                p += 1
            }
            return v
        }
        var i = 0
        while i + 1 < index.count {
            let start = index[i], count = index[i + 1]
            for k in 0..<count {
                guard p + entryLen <= data.count else { break }
                let type = field(w[0], default: 1)
                let f2 = field(w[1], default: 0)
                let f3 = field(w[2], default: 0)
                let num = start + k
                guard xref[num] == nil else { continue }
                switch type {
                case 0: xref[num] = .offset(-1, gen: f3)
                case 1: xref[num] = .offset(f2, gen: f3)
                case 2: xref[num] = .compressed(stream: f2, index: f3)
                default: break
                }
            }
            i += 2
        }
        return s.dict
    }

    /// Rebuilds the cross-reference table by scanning for `n g obj` when the
    /// file's own table is missing or wrong.
    private func reconstruct() throws {
        xref.removeAll()
        cache.removeAll()
        var i = 0
        let objKw = Array("obj".utf8)
        var lastTrailer: PDFDict? = nil
        while i < bytes.count - 3 {
            if bytes[i] == objKw[0], bytes[i + 1] == objKw[1], bytes[i + 2] == objKw[2],
               i + 3 >= bytes.count || !Lexer.isRegular(bytes[i + 3]) {
                // Walk back over "num gen ".
                var j = i - 1
                while j >= 0, Lexer.isWhitespace(bytes[j]) { j -= 1 }
                let genEnd = j + 1
                while j >= 0, bytes[j] >= 0x30, bytes[j] <= 0x39 { j -= 1 }
                let genStart = j + 1
                while j >= 0, Lexer.isWhitespace(bytes[j]) { j -= 1 }
                let numEnd = j + 1
                while j >= 0, bytes[j] >= 0x30, bytes[j] <= 0x39 { j -= 1 }
                let numStart = j + 1
                if genStart < genEnd, numStart < numEnd,
                   let num = Int(String(decoding: bytes[numStart..<numEnd], as: UTF8.self)),
                   let gen = Int(String(decoding: bytes[genStart..<genEnd], as: UTF8.self)) {
                    xref[num] = .offset(numStart, gen: gen)
                }
            }
            if bytes[i] == UInt8(ascii: "t"), matches("trailer", at: i) {
                var p = ObjectParser(bytes, pos: i + 7)
                if case .dict(let d)? = try? p.parseObject() { lastTrailer = d }
            }
            i += 1
        }
        if let t = lastTrailer, t["Root"] != nil {
            trailer = t
            trailer["Prev"] = nil
            trailer["XRefStm"] = nil
        } else {
            // Find a catalog among the objects (also inside object streams).
            for num in xref.keys.sorted() {
                if let d = object(ObjRef(num, 0)).dictValue {
                    if d["Type"]?.nameValue == "XRef" {
                        for (k, v) in d.entries where ["Root", "Info", "ID"].contains(k) { trailer[k] = v }
                    }
                    if d["Type"]?.nameValue == "Catalog", trailer["Root"] == nil {
                        trailer["Root"] = .ref(ObjRef(num, 0))
                    }
                }
            }
        }
        guard trailer["Root"] != nil else { throw PDFError.malformed("no document catalog") }
        trailer["Size"] = .int((xref.keys.max() ?? 0) + 1)
        usesXRefStream = false
        startXRef = findStartXRef() ?? 0
    }

    // MARK: Objects

    /// Parses `num gen obj ... endobj` at a byte offset.
    func parseIndirectObject(at off: Int) throws -> (ObjRef, PDFObject)? {
        var p = ObjectParser(bytes, pos: off)
        guard case .int(let num) = p.nextToken().0,
              case .int(let gen) = p.nextToken().0,
              case .keyword("obj") = p.nextToken().0 else { return nil }
        guard var obj = try p.parseObject() else { return (ObjRef(num, gen), .null) }
        let next = p.nextToken()
        if case .keyword("stream") = next.0, case .dict(let dict) = obj {
            var start = next.1 + 6
            if start < bytes.count, bytes[start] == 0x0D { start += 1 }
            if start < bytes.count, bytes[start] == 0x0A { start += 1 }
            var length = -1
            switch dict["Length"] {
            case .int(let l)?: length = l
            case .ref(let r)?:
                if r.num != num { length = object(r).intValue ?? -1 }
            default: break
            }
            var end = start + length
            if length < 0 || end > bytes.count || !endstreamFollows(end) {
                end = findEndstream(from: start) ?? bytes.count
                badStreamLengths.insert(num)
            }
            obj = .stream(PDFStream(dict: dict, data: Data(bytes[start..<min(end, bytes.count)])))
        }
        return (ObjRef(num, gen), obj)
    }

    /// The file with every stream whose /Length is missing or wrong written
    /// again with the right one, or nil if there are none. PDFKit leaves out
    /// /Length on font files it embeds when it redraws an annotation from an
    /// opened file; Apple's own reader copes, but stricter ones may not.
    public func repairingStreamLengths() -> Data? {
        let update = IncrementalUpdate(file: self)
        for (num, entry) in xref.sorted(by: { $0.key < $1.key }) {
            guard case .offset(let off, let gen) = entry, off >= 0, off < bytes.count,
                  let (_, obj) = try? parseIndirectObject(at: off),
                  badStreamLengths.contains(num), case .stream = obj else { continue }
            update.set(ObjRef(num, gen), obj)
        }
        return update.hasChanges ? update.serialize() : nil
    }

    private func endstreamFollows(_ p: Int) -> Bool {
        matches("endstream", at: skipWS(p))
    }

    private func findEndstream(from p: Int) -> Int? {
        let needle = Array("endstream".utf8)
        var i = p
        while i + needle.count <= bytes.count {
            if bytes[i] == needle[0], Array(bytes[i..<i + needle.count]) == needle {
                var e = i
                if e > p, bytes[e - 1] == 0x0A { e -= 1 }
                if e > p, bytes[e - 1] == 0x0D { e -= 1 }
                return e
            }
            i += 1
        }
        return nil
    }

    public func object(_ ref: ObjRef) -> PDFObject {
        if let c = cache[ref.num] { return c }
        guard let entry = xref[ref.num], !resolving.contains(ref.num) else { return .null }
        resolving.insert(ref.num)
        defer { resolving.remove(ref.num) }
        var result: PDFObject = .null
        switch entry {
        case .offset(let off, _):
            if off >= 0, off < bytes.count, let (_, o) = try? parseIndirectObject(at: off) {
                result = o
            }
        case .compressed(let stm, let idx):
            result = objectFromStream(stm, index: idx, num: ref.num) ?? .null
        }
        cache[ref.num] = result
        return result
    }

    private func objectFromStream(_ stm: Int, index: Int, num: Int) -> PDFObject? {
        if objectStreamCache[stm] == nil {
            guard case .stream(let s) = object(ObjRef(stm, 0)),
                  let data = try? s.decoded() else { return nil }
            let n = s.dict["N"]?.intValue ?? 0
            let first = s.dict["First"]?.intValue ?? 0
            let b = [UInt8](data)
            var header = ObjectParser(b, pos: 0, allowRefs: false)
            var pairs: [(Int, Int)] = []
            for _ in 0..<n {
                guard case .int(let on)? = try? header.parseObject(),
                      case .int(let oo)? = try? header.parseObject() else { break }
                pairs.append((on, oo))
            }
            var objs: [Int: PDFObject] = [:]
            for (on, oo) in pairs {
                var p = ObjectParser(b, pos: first + oo)
                if let o = try? p.parseObject() { objs[on] = o }
            }
            objectStreamCache[stm] = objs
        }
        return objectStreamCache[stm]?[num]
    }

    /// Follows references until reaching a direct object.
    public func resolve(_ obj: PDFObject?) -> PDFObject {
        var o = obj ?? .null
        var hops = 0
        while case .ref(let r) = o, hops < 32 {
            o = object(r)
            hops += 1
        }
        return o
    }

    public func resolveDict(_ obj: PDFObject?) -> PDFDict? { resolve(obj).dictValue }
    public func resolveArray(_ obj: PDFObject?) -> [PDFObject]? { resolve(obj).arrayValue }

    public var catalog: PDFDict? { resolveDict(trailer["Root"]) }

    // MARK: Pages

    public struct PageInfo {
        public var ref: ObjRef
        public var dict: PDFDict
        /// Attributes looked up through the page tree.
        public var resources: PDFDict
        public var mediaBox: CGRect
        public var cropBox: CGRect
        public var rotate: Int
    }

    public func pages() -> [PageInfo] {
        var out: [PageInfo] = []
        guard let root = catalog?["Pages"]?.refValue else { return out }
        var seen = Set<Int>()
        func walk(_ ref: ObjRef, inherited: PDFDict) {
            guard !seen.contains(ref.num), let d = resolveDict(.ref(ref)) else { return }
            seen.insert(ref.num)
            var inh = inherited
            for k in ["Resources", "MediaBox", "CropBox", "Rotate"] {
                if let v = d[k] { inh[k] = v }
            }
            let type = d["Type"]?.nameValue
            if type == "Pages" || (type == nil && d["Kids"] != nil) {
                for kid in resolveArray(d["Kids"]) ?? [] {
                    if let r = kid.refValue { walk(r, inherited: inh) }
                }
            } else {
                let media = rect(resolve(inh["MediaBox"])) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
                let crop = rect(resolve(inh["CropBox"]))?.intersection(media) ?? media
                out.append(PageInfo(ref: ref, dict: d,
                                    resources: resolveDict(inh["Resources"]) ?? PDFDict(),
                                    mediaBox: media, cropBox: crop.isNull ? media : crop,
                                    rotate: resolve(inh["Rotate"]).intValue ?? 0))
            }
        }
        walk(root, inherited: PDFDict())
        return out
    }

    public func rect(_ o: PDFObject) -> CGRect? {
        guard let a = o.arrayValue?.map({ resolve($0).doubleValue ?? 0 }), a.count == 4 else { return nil }
        return CGRect(x: min(a[0], a[2]), y: min(a[1], a[3]), width: abs(a[2] - a[0]), height: abs(a[3] - a[1]))
    }

    /// The decoded bytes of a page's content: all /Contents streams joined.
    public func contentBytes(of page: PageInfo) -> [UInt8] {
        var out: [UInt8] = []
        let contents = resolve(page.dict["Contents"])
        var streams: [PDFObject] = []
        if case .array(let a) = contents { streams = a.map { resolve($0) } } else { streams = [contents] }
        for s in streams {
            if case .stream(let st) = s, let d = try? st.decoded() {
                out.append(contentsOf: d)
                out.append(0x0A)
            }
        }
        return out
    }
}

// MARK: - Encryption settings

/// What an encrypted file's encryption dictionary says, read without the
/// password (that dictionary is never itself encrypted).
public struct EncryptionInfo: Equatable, Sendable {
    /// The /P flags as an unsigned 32-bit value (PDF 32000-1, table 22).
    public var permissionFlags: UInt32

    public var allowsPrinting: Bool { permissionFlags & (1 << 2) != 0 }
    /// High-resolution printing (revision 3 and later; earlier files print at any resolution).
    public var allowsHighQualityPrinting: Bool { allowsPrinting && (revision < 3 || permissionFlags & (1 << 11) != 0) }
    public var allowsChanges: Bool { permissionFlags & (1 << 3) != 0 }
    public var allowsCopying: Bool { permissionFlags & (1 << 4) != 0 }
    public var allowsCommenting: Bool { permissionFlags & (1 << 5) != 0 }
    public var allowsFormFilling: Bool { allowsCommenting || (revision >= 3 && permissionFlags & (1 << 8) != 0) }
    public var allowsAccessibility: Bool { allowsCopying || revision < 3 || permissionFlags & (1 << 9) != 0 }
    public var allowsPageAssembly: Bool { allowsChanges || (revision >= 3 && permissionFlags & (1 << 10) != 0) }

    public var revision: Int

    /// Nothing is limited.
    public var allowsEverything: Bool {
        allowsHighQualityPrinting && allowsChanges && allowsCopying && allowsCommenting
            && allowsFormFilling && allowsAccessibility && allowsPageAssembly
    }

    public init(permissionFlags: UInt32, revision: Int) {
        self.permissionFlags = permissionFlags
        self.revision = revision
    }

    /// The file's encryption settings, or nil if it isn't encrypted (or can't be read).
    public static func of(_ bytes: [UInt8]) -> EncryptionInfo? {
        guard let file = try? PDFFile(bytes: bytes, allowEncrypted: true),
              let dict = file.resolveDict(file.trailer["Encrypt"]),
              let p = file.resolve(dict["P"]).intValue else { return nil }
        return EncryptionInfo(permissionFlags: UInt32(truncatingIfNeeded: p),
                              revision: file.resolve(dict["R"]).intValue ?? 2)
    }
}
