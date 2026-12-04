import Foundation

public enum PDFError: Error, CustomStringConvertible {
    case malformed(String)
    case unsupported(String)
    case notEditable(String)

    public var description: String {
        switch self {
        case .malformed(let s): return "Malformed PDF: \(s)"
        case .unsupported(let s): return "Unsupported: \(s)"
        case .notEditable(let s): return s
        }
    }
}

enum Token: Equatable {
    case int(Int)
    case real(Double)
    case string(Data)
    case hexString(Data)
    case name(String)
    case keyword(String)
    case arrayOpen, arrayClose, dictOpen, dictClose, braceOpen, braceClose
    case eof
}

/// Splits PDF bytes into tokens. Used both for file structure and for page
/// content streams, which share the same syntax.
struct Lexer {
    let bytes: [UInt8]
    var pos: Int
    /// Where the token most recently returned by `next()` started.
    private(set) var tokenStart: Int = 0

    init(_ bytes: [UInt8], pos: Int = 0) {
        self.bytes = bytes
        self.pos = pos
    }

    static func isWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 || b == 0x0C || b == 0x00
    }

    static func isDelimiter(_ b: UInt8) -> Bool {
        switch b {
        case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "<"), UInt8(ascii: ">"),
             UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: "{"), UInt8(ascii: "}"),
             UInt8(ascii: "/"), UInt8(ascii: "%"):
            return true
        default: return false
        }
    }

    static func isRegular(_ b: UInt8) -> Bool { !isWhitespace(b) && !isDelimiter(b) }

    mutating func skipWhitespaceAndComments() {
        while pos < bytes.count {
            let b = bytes[pos]
            if Lexer.isWhitespace(b) {
                pos += 1
            } else if b == UInt8(ascii: "%") {
                while pos < bytes.count, bytes[pos] != 0x0A, bytes[pos] != 0x0D { pos += 1 }
            } else {
                break
            }
        }
    }

    mutating func next() -> Token {
        skipWhitespaceAndComments()
        tokenStart = pos
        guard pos < bytes.count else { return .eof }
        let b = bytes[pos]
        switch b {
        case UInt8(ascii: "["): pos += 1; return .arrayOpen
        case UInt8(ascii: "]"): pos += 1; return .arrayClose
        case UInt8(ascii: "{"): pos += 1; return .braceOpen
        case UInt8(ascii: "}"): pos += 1; return .braceClose
        case UInt8(ascii: "("): return .string(readLiteralString())
        case UInt8(ascii: "/"): return .name(readName())
        case UInt8(ascii: "<"):
            if pos + 1 < bytes.count, bytes[pos + 1] == UInt8(ascii: "<") {
                pos += 2; return .dictOpen
            }
            return .hexString(readHexString())
        case UInt8(ascii: ">"):
            if pos + 1 < bytes.count, bytes[pos + 1] == UInt8(ascii: ">") {
                pos += 2; return .dictClose
            }
            pos += 1
            return .keyword(">")
        case UInt8(ascii: ")"):
            pos += 1
            return .keyword(")")
        default:
            if b == UInt8(ascii: "+") || b == UInt8(ascii: "-") || b == UInt8(ascii: ".") || (b >= 0x30 && b <= 0x39) {
                if let n = readNumber() { return n }
            }
            let start = pos
            while pos < bytes.count, Lexer.isRegular(bytes[pos]) { pos += 1 }
            if pos == start { pos += 1 }
            return .keyword(String(decoding: bytes[start..<pos], as: UTF8.self))
        }
    }

    private mutating func readNumber() -> Token? {
        let start = pos
        var p = pos
        var sawDigit = false
        var sawDot = false
        if bytes[p] == UInt8(ascii: "+") || bytes[p] == UInt8(ascii: "-") {
            p += 1
            // Some writers emit "--5"; treat extra signs as noise.
            while p < bytes.count, bytes[p] == UInt8(ascii: "-") || bytes[p] == UInt8(ascii: "+") { p += 1 }
        }
        while p < bytes.count {
            let c = bytes[p]
            if c >= 0x30 && c <= 0x39 { sawDigit = true; p += 1 }
            else if c == UInt8(ascii: "."), !sawDot { sawDot = true; p += 1 }
            else { break }
        }
        guard sawDigit else {
            // A lone "-" or "." : treat as zero if it is followed by a delimiter.
            if p > start, p >= bytes.count || !Lexer.isRegular(bytes[p]) {
                pos = p
                return .int(0)
            }
            return nil
        }
        // A number glued to letters (e.g. "12abc") is a keyword, not a number.
        if p < bytes.count, Lexer.isRegular(bytes[p]), bytes[p] != UInt8(ascii: "-") {
            // Allow things like "1.0e" junk to be read as the number part only.
            if !(bytes[p] == UInt8(ascii: "e") || bytes[p] == UInt8(ascii: "E")) { return nil }
        }
        var text = String(decoding: bytes[start..<p], as: UTF8.self)
        // Collapse repeated signs: "--5" -> "-5"
        while text.hasPrefix("--") || text.hasPrefix("+-") || text.hasPrefix("-+") || text.hasPrefix("++") {
            text.removeFirst()
        }
        pos = p
        if sawDot {
            if text.hasSuffix(".") { text += "0" }
            if text.hasPrefix(".") { text = "0" + text }
            if text.hasPrefix("-.") { text = "-0" + text.dropFirst() }
            return .real(Double(text) ?? 0)
        }
        if let i = Int(text) { return .int(i) }
        return .real(Double(text) ?? 0)
    }

    private mutating func readName() -> String {
        pos += 1 // '/'
        var out: [UInt8] = []
        while pos < bytes.count, Lexer.isRegular(bytes[pos]) {
            let c = bytes[pos]
            if c == UInt8(ascii: "#"), pos + 2 < bytes.count,
               let h = Lexer.hexValue(bytes[pos + 1]), let l = Lexer.hexValue(bytes[pos + 2]) {
                out.append(h << 4 | l)
                pos += 3
            } else {
                out.append(c)
                pos += 1
            }
        }
        return String(bytes: out, encoding: .isoLatin1) ?? ""
    }

    static func hexValue(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: return c - 0x30
        case 0x41...0x46: return c - 0x41 + 10
        case 0x61...0x66: return c - 0x61 + 10
        default: return nil
        }
    }

    private mutating func readHexString() -> Data {
        pos += 1 // '<'
        var out: [UInt8] = []
        var high: UInt8? = nil
        while pos < bytes.count {
            let c = bytes[pos]
            pos += 1
            if c == UInt8(ascii: ">") { break }
            guard let v = Lexer.hexValue(c) else { continue }
            if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
        }
        if let h = high { out.append(h << 4) }
        return Data(out)
    }

    private mutating func readLiteralString() -> Data {
        pos += 1 // '('
        var out: [UInt8] = []
        var depth = 1
        while pos < bytes.count {
            let c = bytes[pos]
            pos += 1
            switch c {
            case UInt8(ascii: "("):
                depth += 1; out.append(c)
            case UInt8(ascii: ")"):
                depth -= 1
                if depth == 0 { return Data(out) }
                out.append(c)
            case UInt8(ascii: "\\"):
                guard pos < bytes.count else { break }
                let e = bytes[pos]
                pos += 1
                switch e {
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case 0x0D:
                    if pos < bytes.count, bytes[pos] == 0x0A { pos += 1 }
                case 0x0A: break
                case 0x30...0x37:
                    var v = Int(e - 0x30)
                    var n = 1
                    while n < 3, pos < bytes.count, bytes[pos] >= 0x30, bytes[pos] <= 0x37 {
                        v = v * 8 + Int(bytes[pos] - 0x30)
                        pos += 1; n += 1
                    }
                    out.append(UInt8(v & 0xFF))
                default: out.append(e)
                }
            case 0x0D:
                // An unescaped end-of-line inside a string is read as a single LF.
                if pos < bytes.count, bytes[pos] == 0x0A { pos += 1 }
                out.append(0x0A)
            default:
                out.append(c)
            }
        }
        return Data(out)
    }
}

/// Builds PDF objects out of tokens.
struct ObjectParser {
    var lexer: Lexer
    /// In file bodies `1 0 R` is a reference; in content streams there are none.
    var allowRefs: Bool = true
    private var pushback: [(Token, Int)] = []

    init(_ bytes: [UInt8], pos: Int = 0, allowRefs: Bool = true) {
        lexer = Lexer(bytes, pos: pos)
        self.allowRefs = allowRefs
    }

    var position: Int {
        get { pushback.last?.1 ?? lexer.pos }
    }

    mutating func seek(_ p: Int) {
        pushback.removeAll()
        lexer.pos = p
    }

    /// Returns the next token and the byte offset where it starts.
    mutating func nextToken() -> (Token, Int) {
        if let t = pushback.popLast() { return t }
        let t = lexer.next()
        return (t, lexer.tokenStart)
    }

    mutating func push(_ t: (Token, Int)) { pushback.append(t) }

    /// Reads one object. Returns nil at end of input or when a keyword turns up
    /// (the keyword is pushed back for the caller).
    mutating func parseObject(depth: Int = 0) throws -> PDFObject? {
        guard depth < 200 else { throw PDFError.malformed("objects nested too deeply") }
        let (tok, start) = nextToken()
        switch tok {
        case .eof: return nil
        case .int(let i):
            if allowRefs, i >= 0 {
                let t2 = nextToken()
                if case .int(let g) = t2.0, g >= 0 {
                    let t3 = nextToken()
                    if case .keyword("R") = t3.0 { return .ref(ObjRef(i, g)) }
                    push(t3)
                }
                push(t2)
            }
            return .int(i)
        case .real(let d): return .real(d)
        case .string(let s): return .string(s)
        case .hexString(let s): return .hexString(s)
        case .name(let n): return .name(n)
        case .arrayOpen:
            var items: [PDFObject] = []
            while true {
                let t = nextToken()
                if case .arrayClose = t.0 { break }
                if case .eof = t.0 { break }
                push(t)
                if let o = try parseObject(depth: depth + 1) {
                    items.append(o)
                } else {
                    // A stray keyword inside an array: keep the bool/null ones, skip others.
                    let k = nextToken()
                    if case .keyword(let w) = k.0 {
                        if w == "true" { items.append(.bool(true)) }
                        else if w == "false" { items.append(.bool(false)) }
                        else if w == "null" { items.append(.null) }
                        else if w == "endobj" || w == "stream" { push(k); break }
                    } else if case .eof = k.0 { break }
                }
            }
            return .array(items)
        case .dictOpen:
            var dict = PDFDict()
            while true {
                let t = nextToken()
                switch t.0 {
                case .dictClose, .eof:
                    return .dict(dict)
                case .name(let key):
                    if let v = try parseObject(depth: depth + 1) {
                        if case .null = v { dict[key] = nil } else { dict[key] = v }
                    } else {
                        let k = nextToken()
                        if case .keyword(let w) = k.0 {
                            if w == "true" { dict[key] = .bool(true) }
                            else if w == "false" { dict[key] = .bool(false) }
                            else if w == "null" { }
                            else { push(k); return .dict(dict) }
                        } else { push(k) }
                    }
                default:
                    continue // junk where a key should be
                }
            }
        case .keyword(let w):
            switch w {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default:
                push((tok, start))
                return nil
            }
        case .arrayClose, .dictClose, .braceOpen, .braceClose:
            return .null
        }
    }
}
