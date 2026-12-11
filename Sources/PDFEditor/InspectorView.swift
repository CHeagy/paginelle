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
                if c.tool == .tabOrder {
                    TabOrderInspector(c: c)
                } else if c.tool == .selectArea {
                    AreaInspector(c: c)
                } else if let a = c.selectedAnnotation {
                    AnnotationInspector(c: c, a: a)
                        .id(ObjectIdentifier(a))
                } else if let sel = c.contentSelection {
                    ContentInspector(c: c, sel: sel)
                        .id(selectionID(sel))
                } else {
                    ToolDefaultsInspector(c: c)
                    Group {
                        PageInspector(c: c)
                        DocumentInspector(c: c)
                    }
                    .disabled(c.isRestricted)
                    SecurityInspector(c: c)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tint(.brandBlue)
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

/// An angle as shown on screen, with buttons for quarter turns. `turn` gets
/// the change in degrees, anticlockwise.
struct RotationRow: View {
    let angle: Double
    let turn: (Double) -> Void
    var body: some View {
        Row(label: "Rotation") {
            NumberField(value: angle == 0 ? 0 : angle, format: "%.1f") { v in
                var d = (v - angle).truncatingRemainder(dividingBy: 360)
                if d > 180 { d -= 360 }
                if d <= -180 { d += 360 }
                if abs(d) > 0.001 { turn(d) }
            }
            UnitLabel("°")
            Button { turn(90) } label: { Image(systemName: "rotate.left") }.help("Rotate 90° anticlockwise")
            Button { turn(-90) } label: { Image(systemName: "rotate.right") }.help("Rotate 90° clockwise")
        }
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
                Row(label: "Font size") {
                    NumberField(value: Double(a.font?.pointSize ?? 12), format: "%.0f") { v in
                        let f = a.font ?? .systemFont(ofSize: 12)
                        c.set(a, \.font, NSFont(descriptor: f.fontDescriptor, size: CGFloat(max(4, v))), actionName: "Font Size")
                    }
                    UnitLabel("pt")
                }
                Row(label: "Alignment") {
                    Picker("", selection: c.binding(a, \.alignment, "Alignment")) {
                        Image(systemName: "text.alignleft").tag(NSTextAlignment.left)
                        Image(systemName: "text.aligncenter").tag(NSTextAlignment.center)
                        Image(systemName: "text.alignright").tag(NSTextAlignment.right)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 120)
                }
                Row(label: "Border width") { LengthField(points: Double(a.borderWidth)) { c.set(a, \.borderWidth, CGFloat(max(0, min($0, Double(min(a.bounds.width, a.bounds.height)) / 2))), actionName: "Border") } }
                Row(label: "Line spacing") {
                    NumberField(value: Double(a.lineSpacing), format: "%.2f") { c.setLineSpacing(a, to: CGFloat($0)) }
                    Menu {
                        ForEach([("Single", 1.0), ("1.15", 1.15), ("1.5", 1.5), ("Double", 2.0)], id: \.1) { name, v in
                            Button(name) { c.setLineSpacing(a, to: CGFloat(v)) }
                        }
                    } label: { Text("lines") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Line spacing, as a multiple of single spacing")
                }
                RotationRow(angle: Double(TurnGeometry.normalised(a.turn))) { d in c.turnTextBox(a, to: a.turn + CGFloat(d)) }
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
            LengthField(points: Double(a.borderWidth)) { c.set(a, \.borderWidth, CGFloat(max(0.1, $0)), actionName: "Line Width") }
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
                LengthField(points: Double(b.minX), width: 56) { v in place(CGRect(x: v, y: b.minY, width: b.width, height: b.height), "Move") }
                Text("Y").foregroundStyle(.secondary)
                LengthField(points: Double(b.minY), width: 56) { v in place(CGRect(x: b.minX, y: v, width: b.width, height: b.height), "Move") }
            }
            if let t = a as? TurnedTextBox, t.turn != 0 {
                let box = t.unturnedBox
                let resize: (CGFloat, CGFloat) -> Void = { w, h in
                    c.setTurnedGeometry(t, box: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h), angle: t.turn, actionName: "Resize")
                }
                HStack {
                    Text("W").foregroundStyle(.secondary)
                    LengthField(points: Double(box.width), width: 56) { v in resize(max(8, CGFloat(v)), box.height) }
                    Text("H").foregroundStyle(.secondary)
                    LengthField(points: Double(box.height), width: 56) { v in resize(box.width, max(8, CGFloat(v))) }
                }
                Text("Width and height of the box before rotation; X and Y are the corner of the area it covers.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if !a.isLine && !a.isTextMarkup && !a.isInk {
                HStack {
                    Text("W").foregroundStyle(.secondary)
                    LengthField(points: Double(b.width), width: 56) { v in place(CGRect(x: b.minX, y: b.minY, width: max(2, v), height: b.height), "Resize") }
                    Text("H").foregroundStyle(.secondary)
                    LengthField(points: Double(b.height), width: 56) { v in place(CGRect(x: b.minX, y: b.minY, width: b.width, height: max(2, v)), "Resize") }
                }
            }
        }
    }
}

struct TextEditorField: View {
    let value: String
    let commit: (String) -> Void
    @State private var text = ""
    /// Whether `text` holds typing done here that `value` doesn't have yet.
    @State private var edited = false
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
            .onChange(of: text) { _, _ in if focused { edited = true } }
            // Follow changes made elsewhere (such as typing on the page), so
            // a stale copy is never written back over them.
            .onChange(of: value) { _, v in if !focused { text = v; edited = false } }
            .onChange(of: focused) { _, f in if !f { save() } }
            .onDisappear { save() }
    }

    private func save() {
        guard edited else { return }
        edited = false
        if text != value { commit(text) }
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
                Row(label: "Border width") { LengthField(points: Double(a.borderWidth)) { c.set(a, \.borderWidth, CGFloat(max(0, min($0, Double(min(a.bounds.width, a.bounds.height)) / 2))), actionName: "Border") } }
                if a.widgetFieldType != .button || a.widgetControlType == .pushButtonControl {
                    Row(label: "Text colour") { ColorPicker("", selection: c.optionalColorBinding(a, \.fontColor, "Text Colour")).labelsHidden() }
                    Row(label: "Font size") {
                        NumberField(value: Double(a.font?.pointSize ?? 12), format: "%.0f") { v in
                            let f = a.font ?? NSFont(name: "Helvetica", size: 12)!
                            c.set(a, \.font, NSFont(descriptor: f.fontDescriptor, size: CGFloat(max(4, v))), actionName: "Font Size")
                        }
                        UnitLabel("pt")
                    }
                }
            }
        }
    }

    @ViewBuilder private var typeSpecific: some View {
        switch a.widgetFieldType {
        case .text:
            Section(title: a.isMultiline ? "Text Area" : "Text Field") {
                if a.isMultiline {
                    Text("Value").foregroundStyle(.secondary)
                    TextEditorField(value: a.widgetStringValue ?? "") { c.set(a, \.widgetStringValue, $0, actionName: "Value") }
                } else {
                    Row(label: "Value") { CommitField(placeholder: "Default text", value: a.widgetStringValue ?? "") { c.set(a, \.widgetStringValue, $0, actionName: "Value") } }
                }
                Row(label: "Max length") {
                    NumberField(value: Double(a.maximumLength), format: "%.0f") { c.set(a, \.maximumLength, max(0, Int($0)), actionName: "Max Length") }
                }
                Toggle("Multiple lines", isOn: c.binding(a, \.isMultiline, "Multiline"))
                Toggle("Comb (one character per box)", isOn: c.binding(a, \.hasComb, "Comb"))
                Row(label: "Rotation") {
                    Text("\(a.fieldTurn)°").monospacedDigit().frame(minWidth: 36, alignment: .leading)
                    Button { c.turnField(a, by: 90) } label: { Image(systemName: "rotate.left") }.help("Rotate 90° anticlockwise")
                    Button { c.turnField(a, by: -90) } label: { Image(systemName: "rotate.right") }.help("Rotate 90° clockwise")
                }
                Text("Form fields turn in quarter turns, the only kind PDF viewers keep when someone types in them.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
                Text(String(format: "x %.1f   y %.1f", start.x, start.y))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if line.notEditableReason == nil {
                    RotationRow(angle: PageGeometry.shownAngle(line.angle, on: page)) { d in c.rotateLine(line, on: page, by: d) }
                }
                Text("Drag the text on the page to move it, or use the arrow keys. Drag the round handle to rotate it; hold Shift to turn in 15° steps.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
        let quarter = image.angle.truncatingRemainder(dividingBy: 90)
        let turned = abs(quarter) > 0.5 && abs(quarter) < 89.5
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Image").font(.title3.weight(.semibold))
                Spacer()
                Button(role: .destructive) { c.deleteContentSelection() } label: { Image(systemName: "trash") }.help("Delete this image")
            }
            Section(title: "Position and Size") {
                HStack {
                    Text("X").foregroundStyle(.secondary)
                    LengthField(points: b.minX, width: 56) { place(CGRect(x: $0, y: b.minY, width: b.width, height: b.height)) }
                    Text("Y").foregroundStyle(.secondary)
                    LengthField(points: b.minY, width: 56) { place(CGRect(x: b.minX, y: $0, width: b.width, height: b.height)) }
                }
                HStack {
                    Text("W").foregroundStyle(.secondary)
                    // A turned image keeps its proportions; stretching the
                    // box around it would skew it.
                    LengthField(points: b.width, width: 56) { v in
                        let w = max(1, v)
                        place(CGRect(x: b.minX, y: b.minY, width: w, height: turned ? b.height * w / b.width : b.height))
                    }
                    Text("H").foregroundStyle(.secondary)
                    LengthField(points: b.height, width: 56) { v in
                        let h = max(1, v)
                        place(CGRect(x: b.minX, y: b.minY, width: turned ? b.width * h / b.height : b.width, height: h))
                    }
                }
                RotationRow(angle: PageGeometry.shownAngle(image.angle, on: page)) { d in c.rotateImage(image, on: page, by: d) }
                Text("Drag the image to move it; drag a corner to resize (hold Shift to stretch). Drag the round handle to rotate it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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

// MARK: - Select Area

struct AreaInspector: View {
    let c: EditorController

    var body: some View {
        let _ = c.revision
        VStack(alignment: .leading, spacing: 16) {
            Text("Select Area").font(.title3.weight(.semibold))
            if let sel = c.areaSelection {
                let shown = PageGeometry.shown(sel.rect, on: sel.page)
                Section(title: "Selection") {
                    Text(String(format: "%.0f × %.0f pt at x %.0f, y %.0f", shown.width, shown.height, shown.minX, shown.minY))
                        .font(.callout.monospacedDigit())
                    HStack {
                        Button("Cut") { c.cutArea() }
                        Button("Copy") { c.copyArea() }
                        Button("Delete", role: .destructive) { c.eraseArea() }
                    }
                    if let ep = c.editablePage(for: sel.page), !ep.hasContent(in: sel.rect) {
                        Text("Nothing on the page is drawn here.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section(title: "How it works") {
                Text("Drag across part of a page to select it. Drag the selection to move what's in it (hold Shift to keep to one direction), or nudge it with the arrow keys. Drag the handles to change the selection.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Moving, cutting and deleting change the page itself: text, pictures and drawings. Pictures are split at the edge of the selection, so the part you take is really removed. Comments and form fields stay where they are.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Paste puts a copied area, or a picture or PDF copied from another app, on the current page.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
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
                    UnitLabel("pt")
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
            // Colour, line width and text size for new items are in the
            // ribbon's Annotate tab.
            EmptyView()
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
            Text("\(c.pdf.pageCount) page\(c.pdf.pageCount == 1 ? "" : "s")")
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

// MARK: - Tab order

/// The current page's tab order as a list: drag rows to reorder, or sort
/// the fields by rows or columns.
struct TabOrderInspector: View {
    let c: EditorController
    /// The row being dragged and how far it has moved.
    @State private var drag: (id: ObjectIdentifier, dy: CGFloat)?
    private let rowHeight: CGFloat = 24

    var body: some View {
        let _ = c.revision
        let _ = c.tabSequenceNext
        if let page = c.pdf.page(at: min(c.currentPageIndex, max(0, c.pdf.pageCount - 1))) {
            let stops = c.tabStops(on: page)
            VStack(alignment: .leading, spacing: 12) {
                Text("Tab Order").font(.title3.weight(.semibold))
                Text("Page \(c.pdf.index(for: page) + 1) · \(stops.count) field\(stops.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
                if stops.isEmpty {
                    Text("This page has no form fields. Tab order applies page by page, so go to a page with fields.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    if let setting = c.fileTabSetting(for: page) {
                        Text(settingNote(setting))
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Click fields on the page in the order Tab should visit them; the next click becomes #\(c.nextTabNumber(on: page)). Option-click a field to carry on after it. Drag rows below, or right-click one, to fine-tune.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("By Rows") { c.sortTabOrder(by: .rows, on: page) }
                            .help("Top to bottom, left to right within each row, as the page is shown")
                        Button("By Columns") { c.sortTabOrder(by: .columns, on: page) }
                            .help("Left to right, top to bottom within each column, as the page is shown")
                        Button("Start Over") { c.restartTabSequence() }
                            .help("Make the next click field #1 again")
                    }
                    .controlSize(.small)
                    appleStatus(page)
                    stopList(stops, page: page)
                }
            }
        }
    }

    /// The stops as rows that can be dragged into a new order. The dragged
    /// row follows the pointer and the others slide out of its way.
    private func stopList(_ stops: [TabStop], page: PDFPage) -> some View {
        let from = drag.flatMap { d in stops.firstIndex { $0.id == d.id } }
        let to = from.map { f in max(0, min(stops.count - 1, f + Int((drag!.dy / rowHeight).rounded()))) }
        let list = VStack(spacing: 0) {
            ForEach(Array(stops.enumerated()), id: \.element.id) { i, stop in
                let dragged = i == from
                row(i, stop, page: page)
                    .frame(height: rowHeight)
                    .padding(.horizontal, 6)
                    .background(dragged ? Color(nsColor: .selectedContentBackgroundColor).opacity(0.35)
                                : (i.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.04)))
                    .offset(y: offset(of: i, from: from, to: to))
                    .zIndex(dragged ? 1 : 0)
                    .shadow(color: .black.opacity(dragged ? 0.25 : 0), radius: 3, y: 1)
                    .animation(.easeOut(duration: 0.12), value: to)
                    .gesture(
                        DragGesture(minimumDistance: 3)
                            .onChanged { v in
                                drag = (stop.id, v.translation.height)
                                c.tabOrderHover = stop.id
                            }
                            .onEnded { _ in
                                if let from, let to, from != to {
                                    c.moveTabStops(from: [from], to: to > from ? to + 1 : to, on: page)
                                }
                                drag = nil
                            }
                    )
                    .contextMenu { menu(i, count: stops.count, page: page) }
            }
        }
        .padding(.vertical, 4)
        let box = RoundedRectangle(cornerRadius: 6)
        let height = CGFloat(stops.count) * rowHeight + 8
        return Group {
            if height > 460 {
                ScrollView { list }.frame(height: 460)
            } else {
                list
            }
        }
        .background(box.fill(Color(nsColor: .controlBackgroundColor)))
        .clipShape(box)
        .overlay(box.stroke(Color.secondary.opacity(0.3)).allowsHitTesting(false))
    }

    /// Whether Preview will follow the order, and the fix when it won't.
    @ViewBuilder
    private func appleStatus(_ page: PDFPage) -> some View {
        if let m = c.appleMismatch(on: page) {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text("Preview and other Apple apps ignore this order and go by position: each field's bottom edge, top to bottom, then left to right. "
                         + (m.at == 1 ? "They'd start at #\(m.goesTo)." : "They'd go from #\(m.at - 1) to #\(m.goesTo)."))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                if let plan = c.appleAlignment(on: page) {
                    Button("Line Up for Preview") { c.lineUpForApple(on: page) }
                        .controlSize(.small)
                        .help("Moves fields up or down slightly so their positions put them in this order")
                    Text("Moves \(plan.moves.count) field\(plan.moves.count == 1 ? "" : "s") up or down by at most \(Self.points(plan.largestShift)).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Moving fields slightly can't fix this, because Apple's apps only go row by row. Acrobat and most other apps follow the order here.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if c.tabStops(on: page).count > 1 {
            Label("Preview follows this order too.", systemImage: "checkmark.circle")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private static func points(_ v: CGFloat) -> String {
        v < 1 ? String(format: "%.2f pt", v) : String(format: "%.1f pt", v)
    }

    /// While a row is dragged, the rows it passes move one place towards
    /// where it came from.
    private func offset(of i: Int, from: Int?, to: Int?) -> CGFloat {
        guard let from, let to, let drag else { return 0 }
        if i == from { return drag.dy }
        if from < to, i > from, i <= to { return -rowHeight }
        if to < from, i >= to, i < from { return rowHeight }
        return 0
    }

    @ViewBuilder
    private func menu(_ i: Int, count: Int, page: PDFPage) -> some View {
        Button("Move to Start") { c.moveTabStops(from: [i], to: 0, on: page) }.disabled(i == 0)
        Button("Move Up") { c.moveTabStops(from: [i], to: i - 1, on: page) }.disabled(i == 0)
        Button("Move Down") { c.moveTabStops(from: [i], to: i + 2, on: page) }.disabled(i == count - 1)
        Button("Move to End") { c.moveTabStops(from: [i], to: count, on: page) }.disabled(i == count - 1)
        Divider()
        Button("Continue After This Field") {
            let stops = c.tabStops(on: page)
            if stops.indices.contains(i) { c.continueTabOrder(after: stops[i].first, on: page) }
        }
    }

    private func row(_ i: Int, _ stop: TabStop, page: PDFPage) -> some View {
        HStack(spacing: 8) {
            Text("\(i + 1)")
                .font(.caption.monospacedDigit().weight(.bold))
                .foregroundStyle(.white)
                .frame(minWidth: 20, minHeight: 18)
                .background(Capsule().fill(c.tabOrderHover == stop.id ? Color.orange : Color.brandBlue))
            Image(systemName: symbol(for: stop.first)).foregroundStyle(.secondary).frame(width: 16)
            Text(stop.name).lineLimit(1).truncationMode(.middle)
            if stop.widgets.count > 1 {
                Text("\(stop.widgets.count) buttons").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { c.tabOrderHover = stop.id } else if c.tabOrderHover == stop.id { c.tabOrderHover = nil }
        }
        .onTapGesture { c.pdfView?.go(to: stop.bounds, on: page) }
        .help("\(stop.first.kind): click to show it on the page, drag to reorder, or right-click for more")
    }

    private func symbol(for a: PDFAnnotation) -> String {
        switch a.kind {
        case "Text Field": return Tool.textField.symbol
        case "Text Area": return Tool.textArea.symbol
        case "Checkbox": return Tool.checkbox.symbol
        case "Radio Button": return Tool.radio.symbol
        case "Dropdown": return Tool.dropdown.symbol
        case "List Box": return Tool.listBox.symbol
        case "Push Button": return Tool.button.symbol
        case "Signature Field": return "signature"
        default: return "rectangle.dashed"
        }
    }

    private func settingNote(_ setting: String) -> String {
        switch setting {
        case "R": return "This file tells viewers to tab through this page by rows, so that is the order shown. Changing it switches the page to your own order."
        case "C": return "This file tells viewers to tab through this page by columns, so that is the order shown. Changing it switches the page to your own order."
        default: return "This file tells viewers to follow the document's structure on this page, which can differ from the order shown. Changing it switches the page to your own order."
        }
    }
}
