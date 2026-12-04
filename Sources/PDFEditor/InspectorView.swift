import SwiftUI
import PDFKit
import PDFCore

/// The right-hand panel: properties of whatever is selected, or of the page
/// and document when nothing is.
struct InspectorView: View {
    @Bindable var c: EditorController

    var body: some View {
        let _ = c.revision
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let a = c.selectedAnnotation {
                    AnnotationInspector(c: c, a: a)
                        .id(ObjectIdentifier(a))
                } else if let sel = c.contentSelection {
                    ContentInspector(c: c, sel: sel)
                        .id(selectionID(sel))
                } else {
                    ToolDefaultsInspector(c: c)
                    PageInspector(c: c)
                    DocumentInspector(c: c)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func selectionID(_ s: ContentSelection) -> String {
        switch s {
        case .line(let p, let l): return "L\(ObjectIdentifier(p).hashValue)-\(l.id)"
        case .image(let p, let i): return "I\(ObjectIdentifier(p).hashValue)-\(i.id)"
        }
    }
}

// MARK: - Building blocks

struct Section<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Row<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
            content
        }
    }
}

/// A text field that applies its value on Return or when it loses focus.
struct CommitField: View {
    let placeholder: String
    let value: String
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onAppear { text = value }
            .onChange(of: value) { _, v in if !focused { text = v } }
            .onSubmit { commit(text) }
            .onChange(of: focused) { _, f in if !f && text != value { commit(text) } }
    }
}

struct NumberField: View {
    let value: Double
    var format: String = "%.1f"
    let commit: (Double) -> Void
    var body: some View {
        CommitField(placeholder: "", value: String(format: format, value)) { s in
            if let d = Double(s.replacingOccurrences(of: ",", with: ".")) { commit(d) }
        }
        .frame(width: 70)
    }
}

extension EditorController {
    func binding<T>(_ a: PDFAnnotation, _ kp: ReferenceWritableKeyPath<PDFAnnotation, T>, _ name: String) -> Binding<T> {
        Binding(get: { a[keyPath: kp] }, set: { self.set(a, kp, $0, actionName: name) })
    }

    func colorBinding(_ a: PDFAnnotation, _ kp: ReferenceWritableKeyPath<PDFAnnotation, NSColor>, _ name: String) -> Binding<Color> {
        Binding(get: { Color(nsColor: a[keyPath: kp]) }, set: { self.set(a, kp, NSColor($0), actionName: name) })
    }

    func optionalColorBinding(_ a: PDFAnnotation, _ kp: ReferenceWritableKeyPath<PDFAnnotation, NSColor?>, _ name: String) -> Binding<Color> {
        Binding(get: { Color(nsColor: a[keyPath: kp] ?? .clear) }, set: { self.set(a, kp, NSColor($0), actionName: name) })
    }
}

// MARK: - Annotations and form fields

struct AnnotationInspector: View {
    let c: EditorController
    let a: PDFAnnotation

    var body: some View {
        let _ = c.revision
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(a.kind).font(.title3.weight(.semibold))
                Spacer()
                Button(role: .destructive) { c.remove(a) } label: { Image(systemName: "trash") }
                    .help("Delete")
            }
            if a.isWidget {
                WidgetInspector(c: c, a: a)
            } else {
                appearance
                content
            }
            geometry
        }
    }

    @ViewBuilder private var appearance: some View {
        Section(title: "Appearance") {
            switch a.type ?? "" {
            case "FreeText":
                Row(label: "Text colour") { ColorPicker("", selection: c.optionalColorBinding(a, \.fontColor, "Text Colour")).labelsHidden() }
                Row(label: "Background") { ColorPicker("", selection: c.colorBinding(a, \.color, "Background")).labelsHidden() }
                Row(label: "Font") {
                    FontFamilyPicker(selection: Binding(
                        get: { a.font?.familyName ?? "Helvetica" },
                        set: { fam in
                            let size = a.font?.pointSize ?? 12
                            c.set(a, \.font, NSFont(name: fam, size: size) ?? NSFontManager.shared.font(withFamily: fam, traits: [], weight: 5, size: size), actionName: "Font")
                        }))
                }
                Row(label: "Size") {
                    NumberField(value: Double(a.font?.pointSize ?? 12), format: "%.0f") { v in
                        let f = a.font ?? .systemFont(ofSize: 12)
                        c.set(a, \.font, NSFont(descriptor: f.fontDescriptor, size: CGFloat(max(4, v))), actionName: "Font Size")
                    }
                }
                Row(label: "Alignment") {
                    Picker("", selection: c.binding(a, \.alignment, "Alignment")) {
                        Image(systemName: "text.alignleft").tag(NSTextAlignment.left)
                        Image(systemName: "text.aligncenter").tag(NSTextAlignment.center)
                        Image(systemName: "text.alignright").tag(NSTextAlignment.right)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 120)
                }
                Row(label: "Border") { NumberField(value: Double(a.borderWidth), format: "%.1f") { c.set(a, \.borderWidth, CGFloat(max(0, $0)), actionName: "Border") } }
            case "Square", "Circle":
                Row(label: "Stroke") { ColorPicker("", selection: c.colorBinding(a, \.color, "Stroke Colour")).labelsHidden() }
                Row(label: "Fill") {
                    Toggle("", isOn: Binding(get: { a.interiorColor != nil },
                                             set: { c.set(a, \.interiorColor, $0 ? NSColor.white : nil, actionName: "Fill") }))
                    .labelsHidden()
                    if a.interiorColor != nil {
                        ColorPicker("", selection: c.optionalColorBinding(a, \.interiorColor, "Fill Colour")).labelsHidden()
                    }
                }
                lineWidthRow
                Row(label: "Dashed") { Toggle("", isOn: c.binding(a, \.isDashed, "Dashes")).labelsHidden() }
            case "Line":
                Row(label: "Colour") {
                    ColorPicker("", selection: Binding(get: { Color(nsColor: a.color) }, set: {
                        c.set(a, \.color, NSColor($0), actionName: "Colour")
                        c.set(a, \.interiorColor, NSColor($0), actionName: "Colour")
                    })).labelsHidden()
                }
                lineWidthRow
                Row(label: "Start") { endPicker(\.startLineStyle) }
                Row(label: "End") { endPicker(\.endLineStyle) }
                Row(label: "Dashed") { Toggle("", isOn: c.binding(a, \.isDashed, "Dashes")).labelsHidden() }
            case "Ink":
                Row(label: "Colour") { ColorPicker("", selection: c.colorBinding(a, \.color, "Colour")).labelsHidden() }
                lineWidthRow
            case "Link":
                EmptyView()
            default:
                Row(label: "Colour") { ColorPicker("", selection: c.colorBinding(a, \.color, "Colour")).labelsHidden() }
            }
        }
    }

    private var lineWidthRow: some View {
        Row(label: "Line width") {
            NumberField(value: Double(a.borderWidth), format: "%.1f") { c.set(a, \.borderWidth, CGFloat(max(0.1, $0)), actionName: "Line Width") }
        }
    }

    private func endPicker(_ kp: ReferenceWritableKeyPath<PDFAnnotation, PDFLineStyle>) -> some View {
        Picker("", selection: c.binding(a, kp, "Line Ends")) {
            Text("None").tag(PDFLineStyle.none)
            Text("Open arrow").tag(PDFLineStyle.openArrow)
            Text("Closed arrow").tag(PDFLineStyle.closedArrow)
            Text("Circle").tag(PDFLineStyle.circle)
            Text("Square").tag(PDFLineStyle.square)
            Text("Diamond").tag(PDFLineStyle.diamond)
        }.labelsHidden().frame(width: 140)
    }

    @ViewBuilder private var content: some View {
        switch a.type ?? "" {
        case "FreeText", "Text", "Square", "Circle", "Highlight", "Underline", "StrikeOut", "Ink", "Line":
            Section(title: a.type == "FreeText" ? "Text" : "Comment") {
                TextEditorField(value: a.contents ?? "") { c.set(a, \.contents, $0, actionName: "Edit Text") }
                if a.type == "Text" {
                    Row(label: "Icon") {
                        Picker("", selection: c.binding(a, \.iconType, "Icon")) {
                            Text("Comment").tag(PDFTextAnnotationIconType.comment)
                            Text("Note").tag(PDFTextAnnotationIconType.note)
                            Text("Key").tag(PDFTextAnnotationIconType.key)
                            Text("Help").tag(PDFTextAnnotationIconType.help)
                            Text("Paragraph").tag(PDFTextAnnotationIconType.paragraph)
                            Text("Insert").tag(PDFTextAnnotationIconType.insert)
                        }.labelsHidden().frame(width: 140)
                    }
                }
                Row(label: "Author") { CommitField(placeholder: "Name", value: a.userName ?? "") { c.set(a, \.userName, $0, actionName: "Author") } }
            }
        case "Link":
            Section(title: "Link") {
                Picker("", selection: Binding(
                    get: { a.destination != nil && a.url == nil ? 1 : 0 },
                    set: { kind in
                        if kind == 0 {
                            c.set(a, \.destination, nil, actionName: "Link")
                            c.set(a, \.url, URL(string: "https://"), actionName: "Link")
                        } else if let first = c.pdf.page(at: 0) {
                            c.set(a, \.url, nil, actionName: "Link")
                            c.set(a, \.destination, PDFDestination(page: first, at: CGPoint(x: 0, y: first.bounds(for: .cropBox).maxY)), actionName: "Link")
                        }
                    })) {
                    Text("Web address").tag(0)
                    Text("Page").tag(1)
                }.pickerStyle(.segmented).labelsHidden()
                if a.destination != nil && a.url == nil {
                    Row(label: "Page") {
                        NumberField(value: Double((a.destination?.page.map { c.pdf.index(for: $0) } ?? 0) + 1), format: "%.0f") { v in
                            let i = max(0, min(c.pdf.pageCount - 1, Int(v) - 1))
                            if let p = c.pdf.page(at: i) {
                                c.set(a, \.destination, PDFDestination(page: p, at: CGPoint(x: 0, y: p.bounds(for: .cropBox).maxY)), actionName: "Link")
                            }
                        }
                    }
                } else {
                    Row(label: "URL") { CommitField(placeholder: "https://", value: a.url?.absoluteString ?? "") { c.set(a, \.url, URL(string: $0), actionName: "Link") } }
                }
            }
        default:
            EmptyView()
        }
    }

    private var geometry: some View {
        // Numbers are in shown coordinates (see PageGeometry); setBounds
        // still gets page space.
        let page = a.page
        let b = page.map { PageGeometry.shown(a.bounds, on: $0) } ?? a.bounds
        let place: (CGRect, String) -> Void = { r, name in
            let target = page.map { PageGeometry.pageSpace(r, on: $0) } ?? r
            c.setBounds(a, from: a.bounds, to: target, actionName: name)
        }
        return Section(title: "Position") {
            HStack {
                Text("X").foregroundStyle(.secondary)
                NumberField(value: Double(b.minX)) { v in place(CGRect(x: v, y: b.minY, width: b.width, height: b.height), "Move") }
                Text("Y").foregroundStyle(.secondary)
                NumberField(value: Double(b.minY)) { v in place(CGRect(x: b.minX, y: v, width: b.width, height: b.height), "Move") }
            }
            if !a.isLine && !a.isTextMarkup && !a.isInk {
                HStack {
                    Text("W").foregroundStyle(.secondary)
                    NumberField(value: Double(b.width)) { v in place(CGRect(x: b.minX, y: b.minY, width: max(2, v), height: b.height), "Resize") }
                    Text("H").foregroundStyle(.secondary)
                    NumberField(value: Double(b.height)) { v in place(CGRect(x: b.minX, y: b.minY, width: b.width, height: max(2, v)), "Resize") }
                }
            }
        }
    }
}

struct TextEditorField: View {
    let value: String
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .frame(minHeight: 70, maxHeight: 160)
            .scrollContentBackground(.hidden)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            .focused($focused)
            .onAppear { text = value }
            .onChange(of: focused) { _, f in if !f && text != value { commit(text) } }
            .onDisappear { if text != value { commit(text) } }
    }
}

struct WidgetInspector: View {
    let c: EditorController
    let a: PDFAnnotation

    var body: some View {
        let _ = c.revision
        VStack(alignment: .leading, spacing: 16) {
            Section(title: "Field") {
                Row(label: a.widgetControlType == .radioButtonControl ? "Group" : "Name") {
                    CommitField(placeholder: "Field name", value: a.fieldName ?? "") { c.set(a, \.fieldName, $0, actionName: "Field Name") }
                }
                Row(label: "Tooltip") {
                    CommitField(placeholder: "Shown on hover", value: (a.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/TU")) as? String) ?? "") { v in
                        a.setValue(v as NSString, forAnnotationKey: PDFAnnotationKey(rawValue: "/TU"))
                        c.changed()
                    }
                }
                Toggle("Read only", isOn: c.binding(a, \.isReadOnly, "Read Only"))
                Toggle("Required", isOn: c.binding(a, \.isRequiredField, "Required"))
            }
            typeSpecific
            Section(title: "Appearance") {
                Row(label: "Background") { ColorPicker("", selection: c.optionalColorBinding(a, \.backgroundColor, "Background")).labelsHidden() }
                Row(label: "Border") { ColorPicker("", selection: c.colorBinding(a, \.color, "Border Colour")).labelsHidden() }
                Row(label: "Border width") { NumberField(value: Double(a.borderWidth), format: "%.1f") { c.set(a, \.borderWidth, CGFloat(max(0, $0)), actionName: "Border") } }
                if a.widgetFieldType != .button || a.widgetControlType == .pushButtonControl {
                    Row(label: "Text colour") { ColorPicker("", selection: c.optionalColorBinding(a, \.fontColor, "Text Colour")).labelsHidden() }
                    Row(label: "Font size") {
                        NumberField(value: Double(a.font?.pointSize ?? 12), format: "%.0f") { v in
                            let f = a.font ?? NSFont(name: "Helvetica", size: 12)!
                            c.set(a, \.font, NSFont(descriptor: f.fontDescriptor, size: CGFloat(max(4, v))), actionName: "Font Size")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var typeSpecific: some View {
        switch a.widgetFieldType {
        case .text:
            Section(title: "Text Field") {
                Row(label: "Value") { CommitField(placeholder: "Default text", value: a.widgetStringValue ?? "") { c.set(a, \.widgetStringValue, $0, actionName: "Value") } }
                Row(label: "Max length") {
                    NumberField(value: Double(a.maximumLength), format: "%.0f") { c.set(a, \.maximumLength, max(0, Int($0)), actionName: "Max Length") }
                }
                Toggle("Multiple lines", isOn: c.binding(a, \.isMultiline, "Multiline"))
                Toggle("Comb (one character per box)", isOn: c.binding(a, \.hasComb, "Comb"))
                Row(label: "Alignment") {
                    Picker("", selection: c.binding(a, \.alignment, "Alignment")) {
                        Image(systemName: "text.alignleft").tag(NSTextAlignment.left)
                        Image(systemName: "text.aligncenter").tag(NSTextAlignment.center)
                        Image(systemName: "text.alignright").tag(NSTextAlignment.right)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 120)
                }
            }
        case .choice:
            Section(title: a.isListChoice ? "List Box" : "Dropdown") {
                Text("Choices, one per line").font(.caption).foregroundStyle(.secondary)
                TextEditorField(value: (a.choices ?? []).joined(separator: "\n")) { v in
                    let list = v.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    c.set(a, \.choices, list, actionName: "Choices")
                }
                Row(label: "Selected") {
                    Picker("", selection: c.binding(a, \.widgetStringValue, "Value")) {
                        Text("None").tag(String?.none)
                        ForEach(a.choices ?? [], id: \.self) { Text($0).tag(String?.some($0)) }
                    }.labelsHidden()
                }
                Toggle("Show as list", isOn: c.binding(a, \.isListChoice, "List Style"))
            }
        case .button:
            switch a.widgetControlType {
            case .checkBoxControl, .radioButtonControl:
                Section(title: a.widgetControlType == .checkBoxControl ? "Checkbox" : "Radio Button") {
                    Row(label: "Export value") {
                        CommitField(placeholder: "Yes", value: a.buttonWidgetStateString) { c.set(a, \.buttonWidgetStateString, $0.isEmpty ? "Yes" : $0, actionName: "Export Value") }
                    }
                    Toggle(a.widgetControlType == .checkBoxControl ? "Checked" : "Selected", isOn: Binding(
                        get: { a.buttonWidgetState == .onState },
                        set: { c.set(a, \.buttonWidgetState, $0 ? .onState : .offState, actionName: "State") }))
                    if a.widgetControlType == .radioButtonControl {
                        Text("Radio buttons with the same group name act together.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            default:
                Section(title: "Button") {
                    Row(label: "Caption") { CommitField(placeholder: "Button", value: a.caption ?? "") { c.set(a, \.caption, $0, actionName: "Caption") } }
                }
            }
        default:
            EmptyView()
        }
    }
}

// MARK: - Page content

struct ContentInspector: View {
    let c: EditorController
    let sel: ContentSelection

    var body: some View {
        switch sel {
        case .line(let page, let line): LineInspector(c: c, page: page, line: line)
        case .image(let page, let img): ImageInspector(c: c, page: page, image: img)
        }
    }
}

struct LineInspector: View {
    let c: EditorController
    let page: PDFPage
    let line: TextLine
    @State private var text = ""
    @State private var size = 12.0
    @State private var color = Color.black
    @State private var family = ""
    @State private var face = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Text").font(.title3.weight(.semibold))
                Spacer()
                Button(role: .destructive) { c.deleteContentSelection() } label: { Image(systemName: "trash") }.help("Delete this text")
            }
            if let reason = line.notEditableReason {
                Text(reason).foregroundStyle(.secondary)
            }
            Section(title: "Content") {
                TextField("Text", text: $text, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
            }
            Section(title: "Style") {
                Row(label: "Font") { FontFamilyPicker(selection: $family) }
                Row(label: "Style") { FontFacePicker(family: family, selection: $face) }
                Row(label: "Size") {
                    TextField("", value: $size, format: .number.precision(.fractionLength(0...1)))
                        .textFieldStyle(.roundedBorder).frame(width: 60)
                    Stepper("", value: $size, in: 1...400, step: 1).labelsHidden()
                }
                Row(label: "Colour") { ColorPicker("", selection: $color, supportsOpacity: false).labelsHidden() }
                Text(fontNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Revert") { load() }
                Spacer()
                Button("Apply") { apply() }.keyboardShortcut(.defaultAction).disabled(line.notEditableReason != nil)
            }
            Section(title: "Position") {
                // Where the baseline starts and which way it runs, as shown.
                let start = line.baselineStart.applying(PageGeometry.shownTransform(for: page))
                Text(String(format: "x %.1f   y %.1f   (%.1f°)", start.x, start.y, PageGeometry.shownAngle(line.angle, on: page)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Text("Drag the text on the page to move it, or use the arrow keys.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { load() }
    }

    private var originalFamily: String {
        let ct = FontMatcher.ctFont(forPDFName: line.font.baseFont, flags: line.font.flags, size: 12)
        return CTFontCopyFamilyName(ct) as String
    }

    private var fontNote: String {
        let installed = FontMatcher.installedFont(forPDFName: line.font.baseFont, size: 12) != nil
        var s = "In the file: \(line.font.baseFont.isEmpty ? "unnamed font" : line.font.baseFont)"
        if line.font.isSubset { s += " (partial copy)" }
        s += ". Characters the file's copy lacks are typeset in "
        s += installed ? "the installed \(line.font.baseFont)." : "\(originalFamily), the closest installed font."
        return s
    }

    private func load() {
        text = line.text
        size = (line.visualFontSize * 10).rounded() / 10
        let col = line.color
        color = Color(red: col.r, green: col.g, blue: col.b)
        family = originalFamily
        face = ""
    }

    private func apply() {
        var edit = TextEdit()
        if text != line.text { edit.text = text.replacingOccurrences(of: "\n", with: " ") }
        if abs(size - line.visualFontSize) > 0.05 { edit.visualFontSize = size }
        let ns = NSColor(color).usingColorSpace(.deviceRGB) ?? .black
        let rgb = RGBColor(r: Double(ns.redComponent), g: Double(ns.greenComponent), b: Double(ns.blueComponent))
        let orig = line.color
        if abs(rgb.r - orig.r) + abs(rgb.g - orig.g) + abs(rgb.b - orig.b) > 0.01 { edit.color = rgb }
        if family != originalFamily || !face.isEmpty {
            edit.fontName = FontFacePicker.postScriptName(family: family, face: face)
        }
        c.applyTextEdit(edit, to: line, on: page, actionName: "Change Text")
    }
}

struct ImageInspector: View {
    let c: EditorController
    let page: PDFPage
    let image: ImageItem

    var body: some View {
        // Shown coordinates (see PageGeometry), so the numbers match what is
        // on screen even on a rotated or cropped page.
        let b = PageGeometry.shown(image.bounds, on: page)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Image").font(.title3.weight(.semibold))
                Spacer()
                Button(role: .destructive) { c.deleteContentSelection() } label: { Image(systemName: "trash") }.help("Delete this image")
            }
            Section(title: "Position and Size") {
                HStack {
                    Text("X").foregroundStyle(.secondary)
                    NumberField(value: b.minX) { place(CGRect(x: $0, y: b.minY, width: b.width, height: b.height)) }
                    Text("Y").foregroundStyle(.secondary)
                    NumberField(value: b.minY) { place(CGRect(x: b.minX, y: $0, width: b.width, height: b.height)) }
                }
                HStack {
                    Text("W").foregroundStyle(.secondary)
                    NumberField(value: b.width) { place(CGRect(x: b.minX, y: b.minY, width: max(1, $0), height: b.height)) }
                    Text("H").foregroundStyle(.secondary)
                    NumberField(value: b.height) { place(CGRect(x: b.minX, y: b.minY, width: b.width, height: max(1, $0))) }
                }
                Text("Drag the image to move it; drag a corner to resize (hold Shift to stretch).").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func place(_ shown: CGRect) {
        let r = PageGeometry.pageSpace(shown, on: page)
        if let np = c.editContent(of: page, actionName: "Move Image", { try $0.transform(image, to: r) }),
           let img = c.editablePage(for: np)?.images.first(where: { abs($0.bounds.minX - r.minX) < 0.5 && abs($0.bounds.minY - r.minY) < 0.5 }) {
            c.contentSelection = .image(np, img)
        }
    }
}

// MARK: - Fonts

struct FontFamilyPicker: View {
    @Binding var selection: String
    static let families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }.sorted()

    var body: some View {
        Picker("", selection: $selection) {
            if !FontFamilyPicker.families.contains(selection) { Text(selection).tag(selection) }
            ForEach(FontFamilyPicker.families, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
        .frame(maxWidth: 180)
    }
}

struct FontFacePicker: View {
    let family: String
    @Binding var selection: String

    var body: some View {
        let faces = FontFacePicker.faces(family)
        Picker("", selection: $selection) {
            Text("Same as before").tag("")
            ForEach(faces, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
        .frame(maxWidth: 180)
    }

    static func faces(_ family: String) -> [String] {
        (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).compactMap { $0.count > 1 ? $0[1] as? String : nil }
    }

    static func postScriptName(family: String, face: String) -> String {
        let members = NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []
        if !face.isEmpty, let m = members.first(where: { ($0[1] as? String) == face }), let ps = m[0] as? String { return ps }
        if let regular = members.first(where: { ["Regular", "Roman", "Book", "Medium"].contains(($0[1] as? String) ?? "") }), let ps = regular[0] as? String {
            return ps
        }
        return (members.first?[0] as? String) ?? family
    }
}

// MARK: - Nothing selected

struct ToolDefaultsInspector: View {
    @Bindable var c: EditorController

    var body: some View {
        switch c.tool {
        case .editContent:
            Section(title: "New Text") {
                Text("Click empty space on the page to type new text.").font(.caption).foregroundStyle(.secondary)
                Row(label: "Font") {
                    FontFamilyPicker(selection: Binding(
                        get: { NSFont(name: c.newTextFontName, size: 12)?.familyName ?? "Helvetica" },
                        set: { c.newTextFontName = FontFacePicker.postScriptName(family: $0, face: "") }))
                }
                Row(label: "Style") {
                    FontFacePicker(family: NSFont(name: c.newTextFontName, size: 12)?.familyName ?? "Helvetica", selection: Binding(
                        get: { "" },
                        set: { c.newTextFontName = FontFacePicker.postScriptName(family: NSFont(name: c.newTextFontName, size: 12)?.familyName ?? "Helvetica", face: $0) }))
                }
                Row(label: "Size") {
                    TextField("", value: $c.newTextSize, format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                    Stepper("", value: $c.newTextSize, in: 1...400).labelsHidden()
                }
                Row(label: "Colour") {
                    ColorPicker("", selection: Binding(get: { Color(nsColor: c.newTextColor) }, set: { c.newTextColor = NSColor($0) }), supportsOpacity: false).labelsHidden()
                }
            }
        case .browse:
            Section(title: "Reading") {
                Text("Select text, click links and fill in form fields. Choose another tool to edit.").font(.caption).foregroundStyle(.secondary)
            }
        default:
            Section(title: "New Items") {
                Row(label: "Stroke") { ColorPicker("", selection: Binding(get: { Color(nsColor: c.strokeColor) }, set: { c.strokeColor = NSColor($0) })).labelsHidden() }
                Row(label: "Fill") {
                    Toggle("", isOn: Binding(get: { c.fillColor != nil }, set: { c.fillColor = $0 ? .white : nil })).labelsHidden()
                    if c.fillColor != nil {
                        ColorPicker("", selection: Binding(get: { Color(nsColor: c.fillColor ?? .white) }, set: { c.fillColor = NSColor($0) })).labelsHidden()
                    }
                }
                Row(label: "Line width") {
                    TextField("", value: Binding(get: { Double(c.lineWidth) }, set: { c.lineWidth = CGFloat($0) }), format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                }
                Row(label: "Highlight") { ColorPicker("", selection: Binding(get: { Color(nsColor: c.highlightColor) }, set: { c.highlightColor = NSColor($0) })).labelsHidden() }
                Row(label: "Text size") {
                    TextField("", value: Binding(get: { Double(c.textBoxFontSize) }, set: { c.textBoxFontSize = CGFloat($0) }), format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                }
            }
        }
    }
}

struct PageInspector: View {
    let c: EditorController

    var body: some View {
        let _ = c.revision
        if let page = c.pdf.page(at: min(c.currentPageIndex, max(0, c.pdf.pageCount - 1))) {
            let media = page.bounds(for: .mediaBox)
            let crop = page.bounds(for: .cropBox)
            let shown = PageGeometry.shownSize(of: page)
            let sideways = (page.rotation / 90) % 2 != 0
            Section(title: "Page \(c.pdf.index(for: page) + 1) of \(c.pdf.pageCount)") {
                Text(String(format: "%.0f × %.0f pt  (%.2f × %.2f in)", shown.width, shown.height, shown.width / 72, shown.height / 72))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if crop != media {
                    Text("Cropped from \(Int(sideways ? media.height : media.width)) × \(Int(sideways ? media.width : media.height)) pt").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button { c.rotate(IndexSet(integer: c.pdf.index(for: page)), by: -90) } label: { Label("Rotate Left", systemImage: "rotate.left") }
                    Button { c.rotate(IndexSet(integer: c.pdf.index(for: page)), by: 90) } label: { Label("Rotate Right", systemImage: "rotate.right") }
                }
                .labelStyle(.iconOnly)
                Text("\(page.annotations.count) annotation\(page.annotations.count == 1 ? "" : "s") on this page").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct DocumentInspector: View {
    let c: EditorController
    struct Field { let label: String; let key: PDFDocumentAttribute }
    static let fields = [
        Field(label: "Title", key: .titleAttribute), Field(label: "Author", key: .authorAttribute),
        Field(label: "Subject", key: .subjectAttribute), Field(label: "Keywords", key: .keywordsAttribute),
    ]

    var body: some View {
        let _ = c.revision
        Section(title: "Document") {
            ForEach(DocumentInspector.fields, id: \.label) { field in
                Row(label: field.label) {
                    CommitField(placeholder: field.label, value: attribute(field.key)) { setAttribute(field.key, $0) }
                }
            }
            Text("\(c.pdf.pageCount) page\(c.pdf.pageCount == 1 ? "" : "s")" + (c.document.wasEncrypted ? " · password protected" : ""))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func attribute(_ key: PDFDocumentAttribute) -> String {
        let v = c.pdf.documentAttributes?[key]
        if let a = v as? [String] { return a.joined(separator: ", ") }
        return v as? String ?? ""
    }

    private func setAttribute(_ key: PDFDocumentAttribute, _ value: String) {
        let old = c.pdf.documentAttributes ?? [:]
        var attrs = old
        attrs[key] = key == .keywordsAttribute ? value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } as Any : value
        c.pdf.documentAttributes = attrs
        c.undoManager?.registerUndo(withTarget: c) { ctl in
            ctl.pdf.documentAttributes = old
            ctl.changed()
        }
        c.undoManager?.setActionName("Document Properties")
        c.changed()
    }
}

// MARK: - Find and replace

struct FindReplaceView: View {
    let c: EditorController
    let close: () -> Void
    @State private var find = ""
    @State private var replace = ""
    @State private var caseSensitive = false
    @State private var status = ""
    @State private var lastSelection: PDFSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find and Replace").font(.headline)
            TextField("Find", text: $find).textFieldStyle(.roundedBorder)
            TextField("Replace with", text: $replace).textFieldStyle(.roundedBorder)
            Toggle("Match case", isOn: $caseSensitive)
            Text("Replace All rewrites the text in the pages themselves.").font(.caption).foregroundStyle(.secondary)
            if !status.isEmpty { Text(status).font(.caption) }
            HStack {
                Button("Done") { close() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Find Next") { findNext() }.disabled(find.isEmpty)
                Button("Replace All") {
                    c.pdfView?.clearSelection()
                    let n = c.replaceAll(find, with: replace, caseSensitive: caseSensitive)
                    status = n == 0 ? "No matches in editable text." : "Replaced \(n) occurrence\(n == 1 ? "" : "s")."
                }
                .disabled(find.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func findNext() {
        let opts: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        if let s = c.pdf.findString(find, fromSelection: lastSelection, withOptions: opts) {
            lastSelection = s
            c.pdfView?.setCurrentSelection(s, animate: true)
            c.pdfView?.scrollSelectionToVisible(nil)
            status = ""
        } else {
            lastSelection = nil
            status = "No more matches."
        }
    }
}
