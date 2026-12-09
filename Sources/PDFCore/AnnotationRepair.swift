import Foundation

// PDFKit bug: when it saves a document that was opened from a file, it writes
// the default appearance (/DA) of a text box it created as a name rather than
// a string, with every space escaped (and again on each later save), e.g.
// `/DA /ArialMT#232010#2320Tf#23200#2320g` for `(/ArialMT 10 Tf 0 g)`.
// Viewers can't read that, so the box loses its font and size: PDFKit falls
// back to 12-point Helvetica. Text boxes in a new document are written
// correctly.

extension PDFFile {
    /// An incremental update that writes every annotation's /DA that PDFKit
    /// wrote as a name back as the string it should be, or nil if none needs it.
    public func repairingAppearanceStrings() -> Data? {
        let update = IncrementalUpdate(file: self)
        for page in pages() {
            for entry in resolveArray(page.dict["Annots"]) ?? [] {
                guard let ref = entry.refValue, var d = resolveDict(entry),
                      case .name(let name) = resolve(d["DA"]),
                      let fixed = Self.appearanceString(fromName: name) else { continue }
                d["DA"] = .string(Data(fixed.utf8))
                update.set(ref, .dict(d))
            }
        }
        return update.hasChanges ? update.serialize() : nil
    }

    /// The /DA string a mangled name stands for: the name decoded until no
    /// `#xx` escapes are left, with its leading slash put back, if it is a
    /// text appearance (it sets a font with `Tf`).
    static func appearanceString(fromName name: String) -> String? {
        var text = name
        for _ in 0..<8 {
            let decoded = decodeNameEscapes(text)
            if decoded == text { break }
            text = decoded
        }
        let words = text.split(separator: " ")
        guard words.contains("Tf"), !text.isEmpty else { return nil }
        return text.hasPrefix("/") ? text : "/" + text
    }

    private static func decodeNameEscapes(_ s: String) -> String {
        var out = [UInt8]()
        let b = Array(s.utf8)
        var i = 0
        while i < b.count {
            if b[i] == UInt8(ascii: "#"), i + 2 < b.count,
               let v = UInt8(String(decoding: b[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                out.append(v)
                i += 3
            } else {
                out.append(b[i])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
