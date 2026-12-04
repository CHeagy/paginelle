import Foundation
import Compression

/// Stream filters. Content streams, object streams and cross-reference streams
/// only ever need the lossless ones; image codecs are left encoded.
public enum Filters {
    public static func decode(_ data: Data, dict: PDFDict) throws -> Data {
        var filters: [String] = []
        var parms: [PDFDict?] = []
        switch dict["Filter"] ?? dict["F"] {
        case .name(let n)?: filters = [n]
        case .array(let a)?: filters = a.compactMap { $0.nameValue }
        default: break
        }
        switch dict["DecodeParms"] ?? dict["DP"] {
        case .dict(let d)?: parms = [d]
        case .array(let a)?: parms = a.map { $0.dictValue }
        default: break
        }
        var out = data
        for (i, f) in filters.enumerated() {
            let p = i < parms.count ? parms[i] : nil
            switch f {
            case "FlateDecode", "Fl":
                out = try flateDecode(out)
                out = try applyPredictor(out, parms: p)
            case "ASCIIHexDecode", "AHx":
                out = asciiHexDecode(out)
            case "ASCII85Decode", "A85":
                out = ascii85Decode(out)
            case "RunLengthDecode", "RL":
                out = runLengthDecode(out)
            case "LZWDecode", "LZW":
                out = lzwDecode(out, earlyChange: p?["EarlyChange"]?.intValue ?? 1)
                out = try applyPredictor(out, parms: p)
            default:
                throw PDFError.unsupported("stream filter \(f)")
            }
        }
        return out
    }

    // MARK: Flate

    public static func flateDecode(_ data: Data) throws -> Data {
        var bytes = [UInt8](data)
        // Skip the two-byte zlib header if present; Apple's ZLIB codec is raw DEFLATE.
        if bytes.count >= 2, (bytes[0] & 0x0F) == 8, (UInt16(bytes[0]) << 8 | UInt16(bytes[1])) % 31 == 0 {
            bytes.removeFirst(2)
        }
        if bytes.isEmpty { return Data() }
        return try runCompression(bytes, operation: COMPRESSION_STREAM_DECODE, tolerant: true)
    }

    public static func flateEncode(_ data: Data) -> Data {
        let raw = (try? runCompression([UInt8](data), operation: COMPRESSION_STREAM_ENCODE, tolerant: false)) ?? Data()
        var out = Data([0x78, 0x9C])
        out.append(raw)
        let a = adler32(data)
        out.append(contentsOf: [UInt8(a >> 24), UInt8((a >> 16) & 0xFF), UInt8((a >> 8) & 0xFF), UInt8(a & 0xFF)])
        return out
    }

    static func adler32(_ data: Data) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return (b << 16) | a
    }

    private static func runCompression(_ input: [UInt8], operation: compression_stream_operation, tolerant: Bool) throws -> Data {
        var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
                                        src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
        guard compression_stream_init(&stream, operation, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw PDFError.malformed("cannot start zlib")
        }
        defer { compression_stream_destroy(&stream) }
        let chunk = 64 * 1024
        var out = Data()
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { dst.deallocate() }
        try input.withUnsafeBufferPointer { src in
            stream.src_ptr = src.baseAddress ?? UnsafePointer<UInt8>(bitPattern: 1)!
            stream.src_size = src.count
            while true {
                stream.dst_ptr = dst
                stream.dst_size = chunk
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                out.append(dst, count: chunk - stream.dst_size)
                switch status {
                case COMPRESSION_STATUS_OK:
                    if stream.src_size == 0 && stream.dst_size == chunk { return }
                    continue
                case COMPRESSION_STATUS_END:
                    return
                default:
                    // Damaged streams are common; keep whatever decoded cleanly.
                    if tolerant && !out.isEmpty { return }
                    throw PDFError.malformed("bad compressed data")
                }
            }
        }
        return out
    }

    // MARK: Predictors

    static func applyPredictor(_ data: Data, parms: PDFDict?) throws -> Data {
        guard let parms, let predictor = parms["Predictor"]?.intValue, predictor > 1 else { return data }
        let colors = parms["Colors"]?.intValue ?? 1
        let bpc = parms["BitsPerComponent"]?.intValue ?? 8
        let columns = parms["Columns"]?.intValue ?? 1
        let bpp = max(1, (colors * bpc + 7) / 8)
        let rowLen = (colors * bpc * columns + 7) / 8
        let input = [UInt8](data)
        if predictor == 2 {
            guard bpc == 8 else { return data }
            var out = input
            var i = 0
            while i < out.count {
                let rowEnd = min(i + rowLen, out.count)
                var j = i + bpp
                while j < rowEnd { out[j] = out[j] &+ out[j - bpp]; j += 1 }
                i += rowLen
            }
            return Data(out)
        }
        // PNG predictors: every row starts with its own filter-type byte.
        var out: [UInt8] = []
        out.reserveCapacity(input.count)
        var prev = [UInt8](repeating: 0, count: rowLen)
        var i = 0
        while i < input.count {
            let type = input[i]
            i += 1
            var row = [UInt8](repeating: 0, count: rowLen)
            let n = min(rowLen, input.count - i)
            for k in 0..<n { row[k] = input[i + k] }
            i += rowLen
            for k in 0..<rowLen {
                let left: Int = k >= bpp ? Int(row[k - bpp]) : 0
                let up = Int(prev[k])
                let upLeft: Int = k >= bpp ? Int(prev[k - bpp]) : 0
                let x = Int(row[k])
                switch type {
                case 1: row[k] = UInt8((x + left) & 0xFF)
                case 2: row[k] = UInt8((x + up) & 0xFF)
                case 3: row[k] = UInt8((x + (left + up) / 2) & 0xFF)
                case 4:
                    let p = left + up - upLeft
                    let pa = abs(p - left), pb = abs(p - up), pc = abs(p - upLeft)
                    let pred = (pa <= pb && pa <= pc) ? left : (pb <= pc ? up : upLeft)
                    row[k] = UInt8((x + pred) & 0xFF)
                default: break
                }
            }
            out.append(contentsOf: row)
            prev = row
        }
        return Data(out)
    }

    // MARK: Text filters

    static func asciiHexDecode(_ data: Data) -> Data {
        var out: [UInt8] = []
        var high: UInt8? = nil
        for c in data {
            if c == UInt8(ascii: ">") { break }
            guard let v = Lexer.hexValue(c) else { continue }
            if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
        }
        if let h = high { out.append(h << 4) }
        return Data(out)
    }

    static func ascii85Decode(_ data: Data) -> Data {
        var out: [UInt8] = []
        var group: [UInt32] = []
        var bytes = [UInt8](data)
        if bytes.starts(with: Array("<~".utf8)) { bytes.removeFirst(2) }
        for c in bytes {
            if c == UInt8(ascii: "~") { break }
            if Lexer.isWhitespace(c) { continue }
            if c == UInt8(ascii: "z"), group.isEmpty { out.append(contentsOf: [0, 0, 0, 0]); continue }
            guard c >= 33, c <= 117 else { continue }
            group.append(UInt32(c - 33))
            if group.count == 5 {
                let v = group.reduce(UInt32(0)) { $0 &* 85 &+ $1 }
                out.append(contentsOf: [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
                group.removeAll()
            }
        }
        if !group.isEmpty {
            let n = group.count
            while group.count < 5 { group.append(84) }
            let v = group.reduce(UInt32(0)) { $0 &* 85 &+ $1 }
            let all = [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
            out.append(contentsOf: all.prefix(n - 1))
        }
        return Data(out)
    }

    static func runLengthDecode(_ data: Data) -> Data {
        let b = [UInt8](data)
        var out: [UInt8] = []
        var i = 0
        while i < b.count {
            let len = Int(b[i]); i += 1
            if len == 128 { break }
            if len < 128 {
                let end = min(i + len + 1, b.count)
                out.append(contentsOf: b[i..<end]); i = end
            } else if i < b.count {
                out.append(contentsOf: [UInt8](repeating: b[i], count: 257 - len)); i += 1
            }
        }
        return Data(out)
    }

    static func lzwDecode(_ data: Data, earlyChange: Int) -> Data {
        let input = [UInt8](data)
        var table: [[UInt8]] = (0..<256).map { [UInt8($0)] } + [[], []]
        var out: [UInt8] = []
        var codeLen = 9
        var bitBuf: UInt32 = 0
        var bitCount = 0
        var prev: [UInt8]? = nil
        var idx = 0
        while true {
            while bitCount < codeLen, idx < input.count {
                bitBuf = (bitBuf << 8) | UInt32(input[idx]); idx += 1; bitCount += 8
            }
            if bitCount < codeLen { break }
            let code = Int((bitBuf >> UInt32(bitCount - codeLen)) & ((1 << UInt32(codeLen)) - 1))
            bitCount -= codeLen
            if code == 256 {
                table = (0..<256).map { [UInt8($0)] } + [[], []]
                codeLen = 9; prev = nil; continue
            }
            if code == 257 { break }
            var entry: [UInt8]
            if code < table.count { entry = table[code] }
            else if let p = prev { entry = p + [p[0]] }
            else { break }
            out.append(contentsOf: entry)
            if let p = prev { table.append(p + [entry[0]]) }
            prev = entry
            let size = table.count + earlyChange
            if size >= 2048 { codeLen = 12 } else if size >= 1024 { codeLen = 11 } else if size >= 512 { codeLen = 10 }
        }
        return Data(out)
    }
}
