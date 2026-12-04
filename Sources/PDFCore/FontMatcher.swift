import Foundation
import CoreText
import CoreGraphics

/// Finds an installed font that matches a font named in a PDF.
public enum FontMatcher {
    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The installed font with this PostScript name (allowing common PDF
    /// spellings such as "Arial,Bold"), or nil when there is none.
    public static func installedFont(forPDFName name: String, size: CGFloat) -> CTFont? {
        var candidates: [String] = [name]
        let dashed = name.replacingOccurrences(of: ",", with: "-")
        candidates.append(dashed)
        candidates.append(dashed + "MT")
        candidates.append(dashed + "PSMT")
        if let comma = name.firstIndex(of: ",") {
            let family = String(name[..<comma]), style = String(name[name.index(after: comma)...])
            candidates.append(family + "-" + style + "MT")
            candidates.append(family + "MT-" + style)
            candidates.append(family + "PS-" + style + "MT")
        }
        // Standard 14 names that macOS spells differently.
        let aliases: [String: String] = [
            "Times-Roman": "Times-Roman", "Times-Bold": "Times-Bold", "Times-Italic": "Times-Italic",
            "Times-BoldItalic": "Times-BoldItalic", "TimesNewRoman": "TimesNewRomanPSMT",
            "TimesNewRoman-Bold": "TimesNewRomanPS-BoldMT", "TimesNewRoman-Italic": "TimesNewRomanPS-ItalicMT",
            "TimesNewRoman-BoldItalic": "TimesNewRomanPS-BoldItalicMT",
            "Helvetica-Oblique": "Helvetica-Oblique", "Helvetica-BoldOblique": "Helvetica-BoldOblique",
            "Courier-Oblique": "Courier-Oblique", "Courier-BoldOblique": "Courier-BoldOblique",
            "Arial": "ArialMT", "Arial-Bold": "Arial-BoldMT", "Arial-Italic": "Arial-ItalicMT",
            "Arial-BoldItalic": "Arial-BoldItalicMT", "CourierNew": "CourierNewPSMT",
            "CourierNew-Bold": "CourierNewPS-BoldMT", "Symbol": "Symbol", "ZapfDingbats": "ZapfDingbatsITC",
        ]
        if let a = aliases[dashed] { candidates.insert(a, at: 0) }
        for c in candidates {
            let f = CTFontCreateWithName(c as CFString, size, nil)
            let ps = CTFontCopyPostScriptName(f) as String
            if normalize(ps) == normalize(c) { return f }
        }
        return nil
    }

    /// Best available stand-in: the installed font if there is one, otherwise a
    /// system font of the same kind (serif, sans or monospaced; bold; italic).
    public static func ctFont(forPDFName name: String, flags: Int, size: CGFloat) -> CTFont {
        if let f = installedFont(forPDFName: name, size: size) { return f }
        let lower = name.lowercased()
        let mono = (flags & 1) != 0 || lower.contains("courier") || lower.contains("mono") || lower.contains("consol")
        let serif = !mono && ((flags & 2) != 0 || lower.contains("times") || lower.contains("serif") && !lower.contains("sans")
            || lower.contains("georgia") || lower.contains("garamond") || lower.contains("roman") || lower.contains("minion")
            || lower.contains("cambria") || lower.contains("book"))
        let bold = (flags & 0x40000) != 0 || lower.contains("bold") || lower.contains("black") || lower.contains("heavy") || lower.contains("semibold") || lower.contains("demi")
        let italic = (flags & 0x40) != 0 || lower.contains("italic") || lower.contains("oblique")
        // Try the family name on its own first ("Calibri-Light" -> family "Calibri").
        let family = String(name.split(whereSeparator: { $0 == "-" || $0 == "," }).first ?? "")
        var base: CTFont? = nil
        if !family.isEmpty {
            let desc = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
            let f = CTFontCreateWithFontDescriptor(desc, size, nil)
            if normalize(CTFontCopyFamilyName(f) as String) == normalize(family) { base = f }
        }
        let fallbackName = mono ? "Courier" : (serif ? "Times-Roman" : "Helvetica")
        var font = base ?? CTFontCreateWithName(fallbackName as CFString, size, nil)
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let t = CTFontCreateCopyWithSymbolicTraits(font, size, nil, traits, traits) {
            font = t
        }
        return font
    }

    /// Advance of a string in a font, in the font's point size units.
    public static func advance(of s: String, in font: CTFont) -> Double {
        let chars = Array(s.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        CTFontGetGlyphsForCharacters(font, chars, &glyphs, chars.count)
        var adv = [CGSize](repeating: .zero, count: chars.count)
        return CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &adv, chars.count)
    }
}
