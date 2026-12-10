import Foundation

enum Tool: Int, CaseIterable, Identifiable {
    case browse, select, editContent, selectArea
    case textBox, note, highlight, underline, strikeout, ink, rectangle, oval, line, arrow, link
    case textField, textArea, checkbox, radio, dropdown, listBox, button
    case tabOrder

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .browse: return "Read & Fill Forms"
        case .select: return "Select Annotations & Fields"
        case .editContent: return "Edit Text & Images"
        case .selectArea: return "Select Area"
        case .textBox: return "Text Box"
        case .note: return "Note"
        case .highlight: return "Highlight"
        case .underline: return "Underline"
        case .strikeout: return "Strikethrough"
        case .ink: return "Draw"
        case .rectangle: return "Rectangle"
        case .oval: return "Oval"
        case .line: return "Line"
        case .arrow: return "Arrow"
        case .link: return "Link"
        case .textField: return "Text Field"
        case .textArea: return "Text Area"
        case .checkbox: return "Checkbox"
        case .radio: return "Radio Button"
        case .dropdown: return "Dropdown"
        case .listBox: return "List Box"
        case .button: return "Push Button"
        case .tabOrder: return "Tab Order"
        }
    }

    var symbol: String {
        switch self {
        case .browse: return "hand.point.up.left"
        case .select: return "cursorarrow"
        case .editContent: return "character.cursor.ibeam"
        case .selectArea: return "rectangle.dashed"
        case .textBox: return "textbox"
        case .note: return "note.text"
        case .highlight: return "highlighter"
        case .underline: return "underline"
        case .strikeout: return "strikethrough"
        case .ink: return "scribble"
        case .rectangle: return "rectangle"
        case .oval: return "circle"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .link: return "link"
        case .textField: return "character.textbox"
        case .textArea: return "text.justify.left"
        case .checkbox: return "checkmark.square"
        case .radio: return "circle.inset.filled"
        case .dropdown: return "chevron.up.chevron.down"
        case .listBox: return "list.bullet.rectangle"
        case .button: return "button.horizontal"
        case .tabOrder: return "list.number"
        }
    }

    enum Group { case mode, markup, form }
    var group: Group {
        switch self {
        case .browse, .select, .editContent, .selectArea: return .mode
        case .textField, .textArea, .checkbox, .radio, .dropdown, .listBox, .button, .tabOrder: return .form
        default: return .markup
        }
    }

    var isTextMarkup: Bool { self == .highlight || self == .underline || self == .strikeout }

    /// Tools that create something by dragging out a rectangle (or clicking for a default size).
    var createsBox: Bool {
        switch self {
        case .textBox, .rectangle, .oval, .link, .textField, .textArea, .checkbox, .radio, .dropdown, .listBox, .button: return true
        default: return false
        }
    }

    var defaultSize: CGSize {
        switch self {
        case .textBox: return CGSize(width: 180, height: 40)
        case .rectangle, .oval: return CGSize(width: 120, height: 80)
        case .link: return CGSize(width: 120, height: 20)
        case .textField: return CGSize(width: 180, height: 22)
        case .textArea: return CGSize(width: 240, height: 72)
        case .checkbox, .radio: return CGSize(width: 16, height: 16)
        case .dropdown: return CGSize(width: 160, height: 22)
        case .listBox: return CGSize(width: 160, height: 80)
        case .button: return CGSize(width: 90, height: 24)
        default: return CGSize(width: 100, height: 60)
        }
    }

    var help: String {
        switch self {
        case .browse: return "Select text, follow links and fill in forms."
        case .select: return "Click an annotation or form field to select it. Drag to move, drag handles to resize, drag the round handle of a text box or text field to rotate it (fields turn in quarter turns)."
        case .editContent: return "Click text to edit it, drag text or images to move them, click empty space to add text. Drag the round handle to rotate."
        case .selectArea: return "Drag across part of a page to select it, then drag the selection to move it. Cut, Copy, Paste and Delete work on it."
        case .highlight, .underline, .strikeout: return "Drag across text to mark it."
        case .ink: return "Drag to draw freehand."
        case .note: return "Click to add a note."
        case .line, .arrow: return "Drag to draw."
        case .textBox: return "Click to place, or drag to set the size. Return starts a new line; ⌘Return or a click elsewhere finishes."
        case .textArea: return "A text field for several lines. Click to place, or drag to set the size."
        case .tabOrder: return "Click form fields in the order Tab should visit them."
        default: return "Click to place, or drag to set the size."
        }
    }
}
