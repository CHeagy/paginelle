import Foundation

/// A reference to an indirect object: `12 0 R`.
public struct ObjRef: Hashable, CustomStringConvertible, Sendable {
    public var num: Int
    public var gen: Int
    public init(_ num: Int, _ gen: Int = 0) { self.num = num; self.gen = gen }
    public var description: String { "\(num) \(gen) R" }
}

/// A PDF dictionary that keeps its keys in insertion order, so that rewritten
/// objects stay recognisable when someone diffs the file.
public struct PDFDict: Equatable, Sendable {
    public private(set) var keys: [String] = []
    private var storage: [String: PDFObject] = [:]

    public init() {}
    public init(_ pairs: [(String, PDFObject)]) {
        for (k, v) in pairs { self[k] = v }
    }

    public subscript(key: String) -> PDFObject? {
        get { storage[key] }
        set {
            if let newValue {
                if storage[key] == nil { keys.append(key) }
                storage[key] = newValue
            } else if storage.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }

    public var isEmpty: Bool { keys.isEmpty }
    public var count: Int { keys.count }
    public var entries: [(String, PDFObject)] { keys.map { ($0, storage[$0]!) } }
}

/// A stream object. `data` holds the bytes exactly as stored in the file
/// (still encoded with whatever /Filter says).
public struct PDFStream: Equatable, Sendable {
    public var dict: PDFDict
    public var data: Data
    public init(dict: PDFDict, data: Data) { self.dict = dict; self.data = data }

    /// The stream's bytes with every filter in /Filter undone.
    public func decoded() throws -> Data {
        try Filters.decode(data, dict: dict)
    }

    /// A Flate-compressed stream holding `bytes`, with any extra dictionary entries.
    public static func flate(_ bytes: Data, extra: PDFDict = PDFDict()) -> PDFStream {
        var dict = extra
        dict["Filter"] = .name("FlateDecode")
        dict["DecodeParms"] = nil
        let compressed = Filters.flateEncode(bytes)
        dict["Length"] = .int(compressed.count)
        return PDFStream(dict: dict, data: compressed)
    }
}

public indirect enum PDFObject: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case real(Double)
    /// A string written as `(...)` in the file. Bytes, not text.
    case string(Data)
    /// A string written as `<...>` in the file.
    case hexString(Data)
    case name(String)
    case array([PDFObject])
    case dict(PDFDict)
    case ref(ObjRef)
    case stream(PDFStream)

    public var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .real(let d): return d.isFinite ? Int(d.rounded()) : nil
        default: return nil
        }
    }
    public var doubleValue: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .real(let d): return d
        default: return nil
        }
    }
    public var nameValue: String? { if case .name(let n) = self { return n }; return nil }
    public var arrayValue: [PDFObject]? { if case .array(let a) = self { return a }; return nil }
    public var refValue: ObjRef? { if case .ref(let r) = self { return r }; return nil }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var streamValue: PDFStream? { if case .stream(let s) = self { return s }; return nil }
    /// The dictionary of a dict, or of a stream.
    public var dictValue: PDFDict? {
        switch self {
        case .dict(let d): return d
        case .stream(let s): return s.dict
        default: return nil
        }
    }
    public var stringBytes: Data? {
        switch self {
        case .string(let d), .hexString(let d): return d
        default: return nil
        }
    }
    /// A string object read as text: UTF-16 with BOM, UTF-8 with BOM, or PDFDocEncoding.
    public var textValue: String? {
        guard let d = stringBytes else { return nil }
        return PDFObject.decodeTextString(d)
    }

    public static func decodeTextString(_ d: Data) -> String {
        let b = [UInt8](d)
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF {
            return String(data: Data(b[2...]), encoding: .utf16BigEndian) ?? ""
        }
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF {
            return String(data: Data(b[3...]), encoding: .utf8) ?? ""
        }
        // PDFDocEncoding is close enough to Latin-1 for the characters people type.
        return String(data: d, encoding: .isoLatin1) ?? ""
    }

    public static func number(_ d: Double) -> PDFObject {
        if d.rounded() == d, abs(d) < 1e15 { return .int(Int(d)) }
        return .real(d)
    }

    public static func rect(_ r: CGRect) -> PDFObject {
        .array([.number(r.minX), .number(r.minY), .number(r.maxX), .number(r.maxY)])
    }
}

// MARK: - Serialisation

public enum PDFSerializer {
    public static func write(_ obj: PDFObject, to out: inout Data) {
        switch obj {
        case .null: out.append(contentsOf: Array("null".utf8))
        case .bool(let b): out.append(contentsOf: Array((b ? "true" : "false").utf8))
        case .int(let i): out.append(contentsOf: Array(String(i).utf8))
        case .real(let d): out.append(contentsOf: Array(formatNumber(d).utf8))
        case .string(let s): writeLiteralString(s, to: &out)
        case .hexString(let s): writeHexString(s, to: &out)
        case .name(let n): writeName(n, to: &out)
        case .array(let a):
            out.append(UInt8(ascii: "["))
            for (i, item) in a.enumerated() {
                if i > 0 { out.append(UInt8(ascii: " ")) }
                write(item, to: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .dict(let d): writeDict(d, to: &out)
        case .ref(let r): out.append(contentsOf: Array("\(r.num) \(r.gen) R".utf8))
        case .stream(let s):
            var dict = s.dict
            dict["Length"] = .int(s.data.count)
            writeDict(dict, to: &out)
            out.append(contentsOf: Array("\nstream\n".utf8))
            out.append(s.data)
            out.append(contentsOf: Array("\nendstream".utf8))
        }
    }

    public static func data(_ obj: PDFObject) -> Data {
        var d = Data()
        write(obj, to: &d)
        return d
    }

    public static func string(_ obj: PDFObject) -> String {
        String(data: data(obj), encoding: .isoLatin1) ?? ""
    }

    static func writeDict(_ d: PDFDict, to out: inout Data) {
        out.append(contentsOf: Array("<<".utf8))
        for (k, v) in d.entries {
            writeName(k, to: &out)
            out.append(UInt8(ascii: " "))
            write(v, to: &out)
            out.append(UInt8(ascii: " "))
        }
        out.append(contentsOf: Array(">>".utf8))
    }

    public static func formatNumber(_ d: Double) -> String {
        guard d.isFinite else { return "0" }
        if d.rounded() == d, abs(d) < 1e15 { return String(Int(d)) }
        var s = String(format: "%.5f", d)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        if s == "-0" { s = "0" }
        return s
    }

    static func writeName(_ n: String, to out: inout Data) {
        out.append(UInt8(ascii: "/"))
        let bytes = n.data(using: .isoLatin1) ?? Data(n.utf8)
        for b in bytes {
            if b < 0x21 || b > 0x7E || b == UInt8(ascii: "#") || Lexer.isDelimiter(b) {
                out.append(contentsOf: Array(String(format: "#%02X", b).utf8))
            } else {
                out.append(b)
            }
        }
    }

    static func writeLiteralString(_ s: Data, to out: inout Data) {
        out.append(UInt8(ascii: "("))
        for b in s {
            switch b {
            case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "\\"):
                out.append(UInt8(ascii: "\\")); out.append(b)
            case 0x0D: out.append(contentsOf: Array("\\r".utf8))
            case 0x0A: out.append(contentsOf: Array("\\n".utf8))
            default: out.append(b)
            }
        }
        out.append(UInt8(ascii: ")"))
    }

    static func writeHexString(_ s: Data, to out: inout Data) {
        out.append(UInt8(ascii: "<"))
        for b in s { out.append(contentsOf: Array(String(format: "%02X", b).utf8)) }
        out.append(UInt8(ascii: ">"))
    }
}
