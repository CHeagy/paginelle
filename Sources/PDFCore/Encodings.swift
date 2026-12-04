import Foundation

/// Base encodings for simple fonts and the glyph-name-to-Unicode list.
enum Encodings {
    /// Code -> Unicode for a named base encoding.
    static func table(named name: String) -> [Int: String] {
        switch name {
        case "WinAnsiEncoding": return winAnsi
        case "MacRomanEncoding": return macRoman
        case "StandardEncoding": return standard
        case "PDFDocEncoding": return winAnsi
        default: return standard
        }
    }

    static let winAnsi: [Int: String] = systemTable(.windowsCP1252)
    static let macRoman: [Int: String] = systemTable(.macOSRoman)

    private static func systemTable(_ enc: String.Encoding) -> [Int: String] {
        var t: [Int: String] = [:]
        for c in 32...255 {
            if c == 127 { continue }
            if let s = String(bytes: [UInt8(c)], encoding: enc), !s.isEmpty,
               s.unicodeScalars.first.map({ $0.value != 0xFFFD }) ?? false {
                t[c] = s
            }
        }
        // In WinAnsi these unused slots render as bullets in most viewers; leave them out.
        return t
    }

    static let standard: [Int: String] = {
        var t: [Int: String] = [:]
        for c in 32...126 { t[c] = String(UnicodeScalar(UInt8(c))) }
        t[0x27] = "\u{2019}" // quoteright
        t[0x60] = "\u{2018}" // quoteleft
        let upper: [Int: String] = [
            0xA1: "exclamdown", 0xA2: "cent", 0xA3: "sterling", 0xA4: "fraction", 0xA5: "yen",
            0xA6: "florin", 0xA7: "section", 0xA8: "currency", 0xA9: "quotesingle", 0xAA: "quotedblleft",
            0xAB: "guillemotleft", 0xAC: "guilsinglleft", 0xAD: "guilsinglright", 0xAE: "fi", 0xAF: "fl",
            0xB1: "endash", 0xB2: "dagger", 0xB3: "daggerdbl", 0xB4: "periodcentered", 0xB6: "paragraph",
            0xB7: "bullet", 0xB8: "quotesinglbase", 0xB9: "quotedblbase", 0xBA: "quotedblright",
            0xBB: "guillemotright", 0xBC: "ellipsis", 0xBD: "perthousand", 0xBF: "questiondown",
            0xC1: "grave", 0xC2: "acute", 0xC3: "circumflex", 0xC4: "tilde", 0xC5: "macron", 0xC6: "breve",
            0xC7: "dotaccent", 0xC8: "dieresis", 0xCA: "ring", 0xCB: "cedilla", 0xCD: "hungarumlaut",
            0xCE: "ogonek", 0xCF: "caron", 0xD0: "emdash", 0xE1: "AE", 0xE3: "ordfeminine", 0xE8: "Lslash",
            0xE9: "Oslash", 0xEA: "OE", 0xEB: "ordmasculine", 0xF1: "ae", 0xF5: "dotlessi", 0xF8: "lslash",
            0xF9: "oslash", 0xFA: "oe", 0xFB: "germandbls",
        ]
        for (code, name) in upper {
            if let u = unicode(forGlyph: name) { t[code] = u }
        }
        return t
    }()

    /// Unicode text for a glyph name, following the Adobe Glyph List conventions.
    static func unicode(forGlyph rawName: String) -> String? {
        if let u = glyphList[rawName] { return u }
        // Variants like "a.sc" or "one.oldstyle": use the part before the dot.
        var name = rawName
        if let dot = name.firstIndex(of: "."), dot != name.startIndex {
            name = String(name[..<dot])
        }
        // Ligatures written as "f_f_i".
        if name.contains("_") {
            let parts = name.split(separator: "_").map(String.init)
            let mapped = parts.compactMap { unicode(forGlyph: $0) }
            return mapped.count == parts.count ? mapped.joined() : nil
        }
        if let u = glyphList[name] { return u }
        if name.hasPrefix("uni"), name.count >= 7 {
            let hex = name.dropFirst(3)
            var out = ""
            var idx = hex.startIndex
            while hex.distance(from: idx, to: hex.endIndex) >= 4 {
                let end = hex.index(idx, offsetBy: 4)
                guard let v = UInt32(hex[idx..<end], radix: 16), let s = UnicodeScalar(v) else { return nil }
                out.unicodeScalars.append(s)
                idx = end
            }
            return out.isEmpty ? nil : out
        }
        if name.hasPrefix("u"), (5...7).contains(name.count), let v = UInt32(name.dropFirst(), radix: 16), let s = UnicodeScalar(v) {
            return String(s)
        }
        return nil
    }

    /// Reverse lookup used when writing /Differences for new glyphs.
    static func glyphName(for scalar: Unicode.Scalar) -> String {
        if let n = reverseGlyphList[String(scalar)] { return n }
        return String(format: "uni%04X", scalar.value)
    }

    static let reverseGlyphList: [String: String] = {
        var r: [String: String] = [:]
        for (k, v) in glyphList where r[v] == nil || k.count < r[v]!.count { r[v] = k }
        return r
    }()

    static let glyphList: [String: String] = {
        var g: [String: String] = [:]
        // ASCII
        let ascii: [(String, UInt32)] = [
            ("space", 0x20), ("exclam", 0x21), ("quotedbl", 0x22), ("numbersign", 0x23), ("dollar", 0x24),
            ("percent", 0x25), ("ampersand", 0x26), ("quotesingle", 0x27), ("parenleft", 0x28),
            ("parenright", 0x29), ("asterisk", 0x2A), ("plus", 0x2B), ("comma", 0x2C), ("hyphen", 0x2D),
            ("period", 0x2E), ("slash", 0x2F), ("zero", 0x30), ("one", 0x31), ("two", 0x32), ("three", 0x33),
            ("four", 0x34), ("five", 0x35), ("six", 0x36), ("seven", 0x37), ("eight", 0x38), ("nine", 0x39),
            ("colon", 0x3A), ("semicolon", 0x3B), ("less", 0x3C), ("equal", 0x3D), ("greater", 0x3E),
            ("question", 0x3F), ("at", 0x40), ("bracketleft", 0x5B), ("backslash", 0x5C),
            ("bracketright", 0x5D), ("asciicircum", 0x5E), ("underscore", 0x5F), ("grave", 0x60),
            ("braceleft", 0x7B), ("bar", 0x7C), ("braceright", 0x7D), ("asciitilde", 0x7E),
            // Latin-1 and common punctuation
            ("nbspace", 0xA0), ("exclamdown", 0xA1), ("cent", 0xA2), ("sterling", 0xA3), ("currency", 0xA4),
            ("yen", 0xA5), ("brokenbar", 0xA6), ("section", 0xA7), ("dieresis", 0xA8), ("copyright", 0xA9),
            ("ordfeminine", 0xAA), ("guillemotleft", 0xAB), ("logicalnot", 0xAC), ("sfthyphen", 0xAD),
            ("registered", 0xAE), ("macron", 0xAF), ("degree", 0xB0), ("plusminus", 0xB1),
            ("twosuperior", 0xB2), ("threesuperior", 0xB3), ("acute", 0xB4), ("mu", 0xB5), ("paragraph", 0xB6),
            ("periodcentered", 0xB7), ("cedilla", 0xB8), ("onesuperior", 0xB9), ("ordmasculine", 0xBA),
            ("guillemotright", 0xBB), ("onequarter", 0xBC), ("onehalf", 0xBD), ("threequarters", 0xBE),
            ("questiondown", 0xBF), ("AE", 0xC6), ("Eth", 0xD0), ("multiply", 0xD7), ("Oslash", 0xD8),
            ("Thorn", 0xDE), ("germandbls", 0xDF), ("ae", 0xE6), ("eth", 0xF0), ("divide", 0xF7),
            ("oslash", 0xF8), ("thorn", 0xFE), ("dotlessi", 0x131), ("Lslash", 0x141), ("lslash", 0x142),
            ("OE", 0x152), ("oe", 0x153), ("florin", 0x192), ("circumflex", 0x2C6), ("caron", 0x2C7),
            ("breve", 0x2D8), ("dotaccent", 0x2D9), ("ring", 0x2DA), ("ogonek", 0x2DB), ("tilde", 0x2DC),
            ("hungarumlaut", 0x2DD), ("endash", 0x2013), ("emdash", 0x2014), ("quoteleft", 0x2018),
            ("quoteright", 0x2019), ("quotesinglbase", 0x201A), ("quotedblleft", 0x201C),
            ("quotedblright", 0x201D), ("quotedblbase", 0x201E), ("dagger", 0x2020), ("daggerdbl", 0x2021),
            ("bullet", 0x2022), ("ellipsis", 0x2026), ("perthousand", 0x2030), ("guilsinglleft", 0x2039),
            ("guilsinglright", 0x203A), ("fraction", 0x2044), ("Euro", 0x20AC), ("trademark", 0x2122),
            ("minus", 0x2212), ("fi", 0xFB01), ("fl", 0xFB02), ("ff", 0xFB00), ("ffi", 0xFB03), ("ffl", 0xFB04),
            ("notequal", 0x2260), ("lessequal", 0x2264), ("greaterequal", 0x2265), ("infinity", 0x221E),
            ("partialdiff", 0x2202), ("summation", 0x2211), ("product", 0x220F), ("pi", 0x3C0),
            ("integral", 0x222B), ("Omega", 0x3A9), ("radical", 0x221A), ("approxequal", 0x2248),
            ("Delta", 0x2206), ("lozenge", 0x25CA), ("apple", 0xF8FF), ("dotlessj", 0x237),
            ("arrowleft", 0x2190), ("arrowup", 0x2191), ("arrowright", 0x2192), ("arrowdown", 0x2193),
            ("checkmark", 0x2713), ("onethird", 0x2153), ("twothirds", 0x2154), ("Dcroat", 0x110),
            ("dcroat", 0x111), ("Hbar", 0x126), ("hbar", 0x127), ("IJ", 0x132), ("ij", 0x133),
            ("Eng", 0x14A), ("eng", 0x14B), ("napostrophe", 0x149), ("longs", 0x17F), ("kgreenlandic", 0x138),
            ("Ldot", 0x13F), ("ldot", 0x140), ("Tbar", 0x166), ("tbar", 0x167), ("commaaccent", 0x326),
            ("estimated", 0x212E), ("numero", 0x2116), ("afii61352", 0x2116), ("figuredash", 0x2012),
            ("quotereversed", 0x201B), ("prime", 0x2032), ("second", 0x2033), ("cent.oldstyle", 0xA2),
        ]
        for (n, v) in ascii { g[n] = String(UnicodeScalar(v)!) }
        for c in UInt32(0x41)...0x5A {
            let s = String(UnicodeScalar(c)!)
            g[s] = s
            g[s.lowercased()] = s.lowercased()
        }
        // Accented letters: compose base + combining mark ("Aacute" = A + U+0301).
        let marks: [(String, UInt32)] = [
            ("grave", 0x300), ("acute", 0x301), ("circumflex", 0x302), ("tilde", 0x303), ("macron", 0x304),
            ("breve", 0x306), ("dotaccent", 0x307), ("dieresis", 0x308), ("ring", 0x30A),
            ("hungarumlaut", 0x30B), ("caron", 0x30C), ("commaaccent", 0x326), ("cedilla", 0x327),
            ("ogonek", 0x328),
        ]
        let letters = (UInt32(0x41)...0x5A).map { String(UnicodeScalar($0)!) } + (UInt32(0x61)...0x7A).map { String(UnicodeScalar($0)!) }
        for l in letters {
            for (m, v) in marks {
                let composed = (l + String(UnicodeScalar(v)!)).precomposedStringWithCanonicalMapping
                if composed.unicodeScalars.count == 1 { g[l + m] = composed }
            }
        }
        g["Idot"] = "\u{130}"
        g["Gcommaaccent"] = "\u{122}"; g["gcommaaccent"] = "\u{123}"
        g["Scommaaccent"] = "\u{218}"; g["scommaaccent"] = "\u{219}"
        g["Tcommaaccent"] = "\u{21A}"; g["tcommaaccent"] = "\u{21B}"
        g["Scedilla"] = "\u{15E}"; g["scedilla"] = "\u{15F}"
        return g
    }()
}
