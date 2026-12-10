import SwiftUI
import AppKit

/// The unit lengths are shown in. PDFs measure in points, 1/72 of an inch,
/// which is one pixel at 100% zoom.
enum LengthUnit: String, CaseIterable, Identifiable {
    case points = "pt"
    case millimetres = "mm"
    case centimetres = "cm"
    case inches = "in"

    var id: Self { self }

    static let storageKey = "lengthUnit"

    var name: String {
        switch self {
        case .points: return "Points (1/72 inch, a pixel at 100%)"
        case .millimetres: return "Millimetres"
        case .centimetres: return "Centimetres"
        case .inches: return "Inches"
        }
    }

    /// How many of this unit make one point.
    var perPoint: Double {
        switch self {
        case .points: return 1
        case .millimetres: return 25.4 / 72
        case .centimetres: return 2.54 / 72
        case .inches: return 1.0 / 72
        }
    }

    /// A value in this unit as text: enough decimals to matter, no
    /// trailing zeros ("2", "0.71", "209.2").
    func text(_ v: Double) -> String {
        let decimals: Int
        switch self {
        case .points: decimals = 1
        case .millimetres: decimals = abs(v) < 10 ? 2 : 1
        case .centimetres: decimals = abs(v) < 10 ? 3 : 2
        case .inches: decimals = abs(v) < 10 ? 3 : 2
        }
        return LengthField.trimmed(String(format: "%.\(decimals)f", v))
    }

    func fromPoints(_ pt: Double) -> Double { pt * perPoint }
    func toPoints(_ v: Double) -> Double { v / perPoint }
}

/// A length, stored in points and shown in the chosen unit. The unit label
/// is a menu that changes the unit everywhere.
struct LengthField: View {
    let points: Double
    var width: CGFloat = 70
    let commit: (Double) -> Void
    @AppStorage(LengthUnit.storageKey) private var unit = LengthUnit.points

    var body: some View {
        HStack(spacing: 3) {
            CommitField(placeholder: "", value: unit.text(unit.fromPoints(points))) { s in
                if let d = Double(s.replacingOccurrences(of: ",", with: ".")) { commit(unit.toPoints(d)) }
            }
            .frame(width: width)
            UnitMenu()
        }
    }

    /// "2.000" reads as "2"; "0.710" as "0.71".
    static func trimmed(_ s: String) -> String {
        guard s.contains(".") else { return s }
        var t = s
        while t.hasSuffix("0") { t.removeLast() }
        if t.hasSuffix(".") { t.removeLast() }
        return t
    }
}

/// The unit's short name; click it to pick another unit.
struct UnitMenu: View {
    @AppStorage(LengthUnit.storageKey) private var unit = LengthUnit.points

    var body: some View {
        Menu {
            Picker("Units", selection: $unit) {
                ForEach(LengthUnit.allCases) { u in Text(u.name).tag(u) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(unit.rawValue)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help("Units: \(unit.name). Click to change.")
    }
}

/// A value with a fixed unit after it, such as a font size in points.
struct UnitLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).foregroundStyle(.secondary).fixedSize() }
}

/// Handles View → Units.
final class UnitsMenu: NSObject, NSMenuItemValidation {
    static let shared = UnitsMenu()

    @objc func choose(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        UserDefaults.standard.set(raw, forKey: LengthUnit.storageKey)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let current = UserDefaults.standard.string(forKey: LengthUnit.storageKey) ?? LengthUnit.points.rawValue
        item.state = (item.representedObject as? String) == current ? .on : .off
        return true
    }
}
