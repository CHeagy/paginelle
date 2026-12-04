import Foundation

/// One operator in a content stream with its operands, and the bytes it
/// occupies so that edits can replace exactly those bytes.
public struct ContentOp {
    public var op: String
    public var operands: [PDFObject]
    public var range: Range<Int>
}

public enum ContentParser {
    public static func parse(_ bytes: [UInt8]) -> [ContentOp] {
        var ops: [ContentOp] = []
        var parser = ObjectParser(bytes, allowRefs: false)
        var operands: [PDFObject] = []
        var start: Int? = nil
        while true {
            let (tok, tokStart) = parser.nextToken()
            switch tok {
            case .eof:
                return ops
            case .keyword(let w):
                if w == "true" || w == "false" || w == "null" {
                    if start == nil { start = tokStart }
                    operands.append(w == "null" ? .null : .bool(w == "true"))
                    continue
                }
                let opStart = start ?? tokStart
                if w == "BI" {
                    // Inline image: dictionary entries up to ID, then raw data up to EI.
                    let end = skipInlineImage(bytes, from: parser.lexer.pos, parser: &parser)
                    ops.append(ContentOp(op: "BI", operands: [], range: opStart..<end))
                    parser.seek(end)
                } else {
                    ops.append(ContentOp(op: w, operands: operands, range: opStart..<parser.lexer.pos))
                }
                operands.removeAll()
                start = nil
            case .braceOpen, .braceClose, .arrayClose, .dictClose:
                continue
            default:
                if start == nil { start = tokStart }
                parser.push((tok, tokStart))
                if let o = try? parser.parseObject() { operands.append(o) }
                // Guard against runaway operand lists in damaged streams.
                if operands.count > 10_000 { operands.removeAll(); start = nil }
            }
        }
    }

    private static func skipInlineImage(_ b: [UInt8], from: Int, parser: inout ObjectParser) -> Int {
        // Find the ID keyword.
        var p = ObjectParser(b, pos: from, allowRefs: false)
        var dataStart = b.count
        while true {
            let (t, s) = p.nextToken()
            if case .eof = t { return b.count }
            if case .keyword("ID") = t {
                dataStart = s + 2
                if dataStart < b.count, Lexer.isWhitespace(b[dataStart]) { dataStart += 1 }
                break
            }
        }
        // EI must be preceded by whitespace and followed by whitespace or the end.
        var i = dataStart
        while i + 1 < b.count {
            if b[i] == UInt8(ascii: "E"), b[i + 1] == UInt8(ascii: "I"),
               i == dataStart || Lexer.isWhitespace(b[i - 1]),
               i + 2 >= b.count || Lexer.isWhitespace(b[i + 2]) || Lexer.isDelimiter(b[i + 2]) {
                return i + 2
            }
            i += 1
        }
        return b.count
    }

    /// Serialises an operator and its operands as content-stream text.
    public static func serialize(_ op: String, _ operands: [PDFObject]) -> String {
        var s = ""
        for o in operands {
            s += PDFSerializer.string(o)
            s += " "
        }
        s += op
        return s
    }
}
