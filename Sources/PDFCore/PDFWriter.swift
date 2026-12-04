import Foundation

/// Collects changed and new objects and appends them to the original file as
/// an incremental update, leaving every original byte in place.
public final class IncrementalUpdate {
    public let file: PDFFile
    private var changed: [Int: (gen: Int, obj: PDFObject)] = [:]
    private var nextNumber: Int

    public init(file: PDFFile) {
        self.file = file
        self.nextNumber = file.size
    }

    /// Reserves a new object number.
    public func allocate() -> ObjRef {
        defer { nextNumber += 1 }
        return ObjRef(nextNumber, 0)
    }

    /// Adds a new object and returns its reference.
    public func add(_ obj: PDFObject) -> ObjRef {
        let r = allocate()
        set(r, obj)
        return r
    }

    public func set(_ ref: ObjRef, _ obj: PDFObject) {
        changed[ref.num] = (ref.gen, obj)
    }

    /// The current version of an object: the changed copy if there is one.
    public func object(_ ref: ObjRef) -> PDFObject {
        if let c = changed[ref.num] { return c.obj }
        return file.object(ref)
    }

    public func resolve(_ obj: PDFObject?) -> PDFObject {
        var o = obj ?? .null
        var hops = 0
        while case .ref(let r) = o, hops < 32 {
            o = object(r)
            hops += 1
        }
        return o
    }

    public var hasChanges: Bool { !changed.isEmpty }

    /// Copies an object graph from another file into this one, giving every
    /// indirect object a new number. `memo` lets several calls share copies.
    public func importObject(_ obj: PDFObject, from source: PDFFile, memo: inout [Int: ObjRef]) -> PDFObject {
        switch obj {
        case .ref(let r):
            if let done = memo[r.num] { return .ref(done) }
            let newRef = allocate()
            memo[r.num] = newRef
            let copied = importObject(source.object(r), from: source, memo: &memo)
            set(newRef, copied)
            return .ref(newRef)
        case .array(let a):
            return .array(a.map { importObject($0, from: source, memo: &memo) })
        case .dict(let d):
            var nd = PDFDict()
            for (k, v) in d.entries { nd[k] = importObject(v, from: source, memo: &memo) }
            return .dict(nd)
        case .stream(let s):
            var nd = PDFDict()
            for (k, v) in s.dict.entries { nd[k] = importObject(v, from: source, memo: &memo) }
            return .stream(PDFStream(dict: nd, data: s.data))
        default:
            return obj
        }
    }

    /// The original file followed by the update.
    public func serialize() -> Data {
        var out = Data(file.bytes)
        if out.last != 0x0A { out.append(0x0A) }
        var offsets: [Int: (Int, Int)] = [:]
        for num in changed.keys.sorted() {
            let (gen, obj) = changed[num]!
            offsets[num] = (out.count, gen)
            out.append(contentsOf: Array("\(num) \(gen) obj\n".utf8))
            PDFSerializer.write(obj, to: &out)
            out.append(contentsOf: Array("\nendobj\n".utf8))
        }
        let size = max(file.size, nextNumber)
        var trailer = PDFDict()
        trailer["Size"] = .int(size)
        for k in ["Root", "Info", "ID"] {
            if let v = file.trailer[k] { trailer[k] = v }
        }
        if file.startXRef > 0 { trailer["Prev"] = .int(file.startXRef) }

        // Contiguous runs of object numbers become xref subsections.
        let nums = offsets.keys.sorted()
        var runs: [[Int]] = []
        for n in nums {
            if let last = runs.last?.last, last + 1 == n { runs[runs.count - 1].append(n) } else { runs.append([n]) }
        }

        if file.usesXRefStream {
            // Write the update in the same style as the file's own xref.
            let xrefNum = size
            trailer["Size"] = .int(size + 1)
            let xrefOffset = out.count
            var entries = Data()
            var index: [PDFObject] = []
            var allRuns = runs
            allRuns.append([xrefNum])
            for run in allRuns {
                index.append(.int(run[0])); index.append(.int(run.count))
                for n in run {
                    let (off, gen) = n == xrefNum ? (xrefOffset, 0) : offsets[n]!
                    entries.append(1)
                    entries.append(contentsOf: [UInt8((off >> 24) & 0xFF), UInt8((off >> 16) & 0xFF), UInt8((off >> 8) & 0xFF), UInt8(off & 0xFF)])
                    entries.append(contentsOf: [UInt8((gen >> 8) & 0xFF), UInt8(gen & 0xFF)])
                }
            }
            var d = trailer
            d["Type"] = .name("XRef")
            d["W"] = .array([.int(1), .int(4), .int(2)])
            d["Index"] = .array(index)
            out.append(contentsOf: Array("\(xrefNum) 0 obj\n".utf8))
            PDFSerializer.write(.stream(PDFStream(dict: d, data: entries)), to: &out)
            out.append(contentsOf: Array("\nendobj\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8))
        } else {
            let xrefOffset = out.count
            out.append(contentsOf: Array("xref\n".utf8))
            if offsets[0] == nil && (runs.first?.first ?? 1) != 0 {
                out.append(contentsOf: Array("0 1\n0000000000 65535 f \n".utf8))
            }
            for run in runs {
                out.append(contentsOf: Array("\(run[0]) \(run.count)\n".utf8))
                for n in run {
                    let (off, gen) = offsets[n]!
                    out.append(contentsOf: Array(String(format: "%010d %05d n \n", off, gen).utf8))
                }
            }
            out.append(contentsOf: Array("trailer\n".utf8))
            PDFSerializer.write(.dict(trailer), to: &out)
            out.append(contentsOf: Array("\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8))
        }
        return out
    }
}
