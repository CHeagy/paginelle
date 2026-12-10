import SwiftUI
import PDFKit

/// The ribbon's tabs, each a set of related commands.
enum RibbonTab: String, CaseIterable, Identifiable {
    case home = "Home"
    case annotate = "Annotate"
    case forms = "Forms"
    case pages = "Pages"
    case view = "View"
    case protect = "Protect"

    var id: Self { self }

    /// The tools this tab has buttons for.
    var tools: [Tool] {
        switch self {
        case .home: return Tool.allCases.filter { $0.group == .mode }
        case .annotate: return Tool.allCases.filter { $0.group == .markup }
        case .forms: return [.browse] + Tool.allCases.filter { $0.group == .form }
        default: return []
        }
    }

    /// The tab to show when a tool is chosen from the keyboard or a menu.
    static func tab(for tool: Tool) -> RibbonTab {
        switch tool.group {
        case .mode: return .home
        case .markup: return .annotate
        case .form: return .forms
        }
    }
}

/// Tabs along the top of the window, and a band of grouped commands for the
/// chosen tab. Clicking the current tab, or the chevron, folds the band away.
struct Ribbon: View {
    static let bandHeight: CGFloat = 88
    @Bindable var c: EditorController
    @AppStorage("ribbonCollapsed") private var collapsed = false

    var body: some View {
        let _ = c.revision
        VStack(spacing: 0) {
            tabBar
            if !collapsed {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 0) { band }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                }
                .frame(height: Ribbon.bandHeight)
            }
            Rectangle().fill(Color.black.opacity(0.35)).frame(height: 1)
        }
        .background(Color.panel)
        .tint(.brandBlue)
    }

    // MARK: Tabs

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(RibbonTab.allCases) { tab in
                let current = c.ribbonTab == tab
                Button {
                    if current {
                        collapsed.toggle()
                    } else {
                        c.ribbonTab = tab
                        collapsed = false
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 12, weight: current ? .semibold : .regular))
                        .foregroundStyle(current ? Color.primary : Color.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) {
                            if current && !collapsed {
                                Capsule().fill(Color.brandBlue).frame(height: 2.5).padding(.horizontal, 10)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(current ? (collapsed ? "Show the ribbon" : "Hide the ribbon") : "")
            }
            Spacer()
            Button { collapsed.toggle() } label: {
                Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(collapsed ? "Show the ribbon" : "Hide the ribbon")
            .accessibilityLabel(collapsed ? "Show Ribbon" : "Hide Ribbon")
        }
        .padding(.horizontal, 8)
    }

    // MARK: Bands

    @ViewBuilder private var band: some View {
        switch c.ribbonTab {
        case .home: homeBand
        case .annotate: annotateBand
        case .forms: formsBand
        case .pages: pagesBand
        case .view: viewBand
        case .protect: protectBand
        }
    }

    @ViewBuilder private var homeBand: some View {
        RibbonGroup("Tools") { tools(RibbonTab.home.tools) }
        RibbonGroup("Clipboard") {
            RibbonButton("Paste", "doc.on.clipboard") { send(#selector(NSText.paste(_:))) }
            SmallButtons([
                ("Cut", "scissors", { send(#selector(NSText.cut(_:))) }),
                ("Copy", "doc.on.doc", { send(#selector(NSText.copy(_:))) }),
                ("Delete", "trash", { send(#selector(NSText.delete(_:))) }),
            ])
        }
        RibbonGroup("History") {
            RibbonButton("Undo", "arrow.uturn.backward") { send(Selector(("undo:"))) }
            RibbonButton("Redo", "arrow.uturn.forward") { send(Selector(("redo:"))) }
        }
        RibbonGroup("Edit") {
            RibbonButton("Find & Replace", "magnifyingglass") { send(#selector(EditorWindowController.showFindReplace(_:))) }
            RibbonButton("Insert Image", "photo.badge.plus") { send(#selector(EditorWindowController.insertImage(_:))) }
        }
        RibbonGroup("Document", last: true) {
            RibbonButton("Properties", "info.circle") { send(#selector(EditorWindowController.showDocumentProperties(_:))) }
            RibbonButton("Print", "printer") { send(#selector(EditorWindowController.printDocument(_:))) }
        }
    }

    @ViewBuilder private var annotateBand: some View {
        RibbonGroup("Text") { tools([.textBox, .note]) }
        RibbonGroup("Mark Text") { tools([.highlight, .underline, .strikeout]) }
        RibbonGroup("Shapes") { tools([.ink, .rectangle, .oval, .line, .arrow]) }
        RibbonGroup("Link") { tools([.link]) }
        RibbonGroup("Style for New Items", last: true) { StyleControls(c: c) }
    }

    @ViewBuilder private var formsBand: some View {
        RibbonGroup("Fill In") { tools([.browse]) }
        RibbonGroup("Fields") { tools([.textField, .textArea, .checkbox, .radio, .dropdown, .listBox, .button]) }
        RibbonGroup("Order", last: true) { tools([.tabOrder]) }
    }

    @ViewBuilder private var pagesBand: some View {
        RibbonGroup("Insert") {
            RibbonButton("Blank Page", "doc.badge.plus") { send(#selector(EditorWindowController.insertBlankPage(_:))) }
            RibbonButton("From File", "square.and.arrow.down.on.square") { send(#selector(EditorWindowController.insertPagesFromFile(_:))) }
            RibbonButton("Duplicate", "plus.square.on.square") { send(#selector(EditorWindowController.duplicatePages(_:))) }
        }
        RibbonGroup("Arrange") {
            RibbonButton("Rotate Left", "rotate.left") { send(#selector(EditorWindowController.rotateLeft(_:))) }
            RibbonButton("Rotate Right", "rotate.right") { send(#selector(EditorWindowController.rotateRight(_:))) }
            SmallButtons([
                ("Move Up", "arrow.up.square", { send(#selector(EditorWindowController.movePagesUp(_:))) }),
                ("Move Down", "arrow.down.square", { send(#selector(EditorWindowController.movePagesDown(_:))) }),
            ])
        }
        RibbonGroup("Remove") {
            RibbonButton("Delete", "trash") { send(#selector(EditorWindowController.deletePages(_:))) }
            RibbonButton("Extract", "square.and.arrow.up.on.square") { send(#selector(EditorWindowController.extractPages(_:))) }
        }
        RibbonGroup("Crop", last: true) {
            RibbonButton("Crop", "crop") { send(#selector(EditorWindowController.cropToSelection(_:))) }
            RibbonButton("Remove Crop", "arrow.up.left.and.arrow.down.right") { send(#selector(EditorWindowController.removeCrop(_:))) }
        }
    }

    @ViewBuilder private var viewBand: some View {
        RibbonGroup("Zoom") {
            RibbonButton("Zoom Out", "minus.magnifyingglass") { send(#selector(EditorWindowController.zoomOut(_:))) }
            RibbonButton("Zoom In", "plus.magnifyingglass") { send(#selector(EditorWindowController.zoomIn(_:))) }
            SmallButtons([
                ("Actual Size", "1.magnifyingglass", { send(#selector(EditorWindowController.zoomActual(_:))) }),
                ("Zoom to Fit", "arrow.up.left.and.down.right.magnifyingglass", { send(#selector(EditorWindowController.zoomFit(_:))) }),
            ])
        }
        RibbonGroup("Layout") {
            ForEach(Array(DisplayModes.all.enumerated()), id: \.offset) { i, mode in
                RibbonButton(mode.title, mode.symbol, isOn: c.displayModeIndex == i) { c.setDisplayMode(i) }
            }
        }
        RibbonGroup("Show") {
            RibbonButton("Pages", "sidebar.left") { send(#selector(EditorWindowController.toggleSidebar(_:))) }
            RibbonButton("Inspector", "sidebar.right") { send(#selector(EditorWindowController.toggleInspector(_:))) }
        }
        RibbonGroup("Go To", last: true) {
            RibbonButton("Previous", "chevron.up") { send(#selector(EditorWindowController.previousPage(_:))) }
            RibbonButton("Next", "chevron.down") { send(#selector(EditorWindowController.nextPage(_:))) }
        }
    }

    @ViewBuilder private var protectBand: some View {
        let s = c.effectiveSecurity
        RibbonGroup("Security") {
            RibbonButton("Settings", "lock.shield") { send(#selector(EditorWindowController.showSecurity(_:))) }
            if !c.canChangeSecurity {
                RibbonButton("Owner Password", "key") { c.onNeedsOwnerPassword?() }
            } else if s.protected {
                RibbonButton("Remove Protection", "lock.open") { c.setSecurity(.unprotected) }
            }
            Text(SecurityInspector.summary(s) + (c.securityPending ? "\nTakes effect when you save." : ""))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 170, alignment: .leading)
                .padding(.leading, 6)
                .padding(.top, 4)
        }
        RibbonGroup("Export", last: true) {
            RibbonButton("With Password", "lock.doc") { send(#selector(EditorWindowController.exportWithPassword(_:))) }
            RibbonButton("Flattened", "rectangle.stack") { send(#selector(EditorWindowController.exportFlattened(_:))) }
        }
    }

    // MARK: Helpers

    private func tools(_ list: [Tool]) -> some View {
        ForEach(list) { t in
            RibbonButton(t.shortTitle, t.symbol, isOn: c.tool == t, help: "\(t.title) — \(t.help)") { c.tool = t }
        }
    }

    /// Sends a command along the responder chain, as the menu bar does.
    private func send(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }
}

/// Page layouts in the order the View menu lists them.
enum DisplayModes {
    struct Mode { let title: String; let symbol: String; let mode: PDFDisplayMode }
    static let all = [
        Mode(title: "Single Page", symbol: "rectangle.portrait", mode: .singlePage),
        Mode(title: "Continuous", symbol: "rectangle.split.1x2", mode: .singlePageContinuous),
        Mode(title: "Two Pages", symbol: "rectangle.split.2x1", mode: .twoUp),
        Mode(title: "Two Continuous", symbol: "square.grid.2x2", mode: .twoUpContinuous),
    ]
}

// MARK: - Building blocks

/// A titled group of ribbon controls, with a divider after it.
struct RibbonGroup<Content: View>: View {
    let title: String
    let last: Bool
    @ViewBuilder let content: Content

    init(_ title: String, last: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.last = last
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 2) {
                HStack(alignment: .top, spacing: 2) { content }
                    .frame(height: 60, alignment: .top)
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            if !last {
                Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 66).padding(.top, 4)
            }
        }
    }
}

/// A large button: an icon over a short label.
struct RibbonButton: View {
    let title: String
    let symbol: String
    var isOn = false
    var help: String?
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, _ symbol: String, isOn: Bool = false, help: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.isOn = isOn
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 17))
                    .frame(height: 22)
                Text(RibbonButton.lines(title))
                    .font(.system(size: 10.5))
                    .multilineTextAlignment(.center)
                    .fixedSize()
            }
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .frame(minWidth: 46, minHeight: 58, alignment: .top)
            .padding(.horizontal, 3)
            .padding(.top, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(
                isOn ? Color.brandBlue : hovering ? Color.white.opacity(0.08) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help ?? title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// A long label split into two lines at the space nearest its middle.
    static func lines(_ s: String) -> String {
        guard s.count > 9 else { return s }
        let spaces = s.indices.filter { s[$0] == " " }
        let middle = s.count / 2
        guard let best = spaces.min(by: {
            abs(s.distance(from: s.startIndex, to: $0) - middle) < abs(s.distance(from: s.startIndex, to: $1) - middle)
        }) else { return s }
        var out = s
        out.replaceSubrange(best...best, with: "\n")
        return out
    }
}

/// Up to three small buttons stacked: an icon beside a label.
struct SmallButtons: View {
    let items: [(String, String, () -> Void)]

    init(_ items: [(String, String, () -> Void)]) { self.items = items }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                SmallButton(title: item.0, symbol: item.1, action: item.2)
            }
        }
    }
}

struct SmallButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).frame(width: 16)
                Text(title).font(.system(size: 11))
            }
            .padding(.horizontal, 5)
            .frame(height: 17)
            .background(RoundedRectangle(cornerRadius: 4).fill(hovering ? Color.white.opacity(0.08) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
    }
}

/// Colour, fill, line width and text size for new annotations and fields.
struct StyleControls: View {
    @Bindable var c: EditorController

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
            GridRow {
                label("Colour")
                ColorPicker("", selection: Binding(get: { Color(nsColor: c.strokeColor) }, set: { c.strokeColor = NSColor($0) }))
                    .labelsHidden()
                label("Fill")
                HStack(spacing: 4) {
                    Toggle("", isOn: Binding(get: { c.fillColor != nil }, set: { c.fillColor = $0 ? .white : nil }))
                        .labelsHidden()
                    ColorPicker("", selection: Binding(get: { Color(nsColor: c.fillColor ?? .white) }, set: { c.fillColor = NSColor($0) }))
                        .labelsHidden()
                        .disabled(c.fillColor == nil)
                }
                label("Text size")
                TextField("", value: Binding(get: { Double(c.textBoxFontSize) }, set: { c.textBoxFontSize = CGFloat($0) }), format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 44)
            }
            GridRow {
                label("Highlight")
                ColorPicker("", selection: Binding(get: { Color(nsColor: c.highlightColor) }, set: { c.highlightColor = NSColor($0) }))
                    .labelsHidden()
                label("Line")
                Picker("", selection: $c.lineWidth) {
                    ForEach([0.5, 1, 2, 3, 5, 8] as [CGFloat], id: \.self) { w in
                        Text("\(w, specifier: w < 1 ? "%.1f" : "%.0f") pt").tag(w)
                    }
                }
                .labelsHidden()
                .frame(width: 70)
            }
        }
        .controlSize(.small)
        .padding(.top, 4)
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.system(size: 11)).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }
}

extension Tool {
    /// A label short enough for a ribbon button.
    var shortTitle: String {
        switch self {
        case .browse: return "Read & Fill"
        case .select: return "Select"
        case .editContent: return "Edit Text"
        case .strikeout: return "Strike"
        case .radio: return "Radio"
        case .button: return "Button"
        default: return title
        }
    }
}
