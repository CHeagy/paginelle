import AppKit
import PDFKit
import Observation
import PDFCore

/// Text or an image in a page's content, as found by the PDF engine.
enum ContentSelection {
    case line(PDFPage, TextLine)
    case image(PDFPage, ImageItem)

    var page: PDFPage {
        switch self {
        case .line(let p, _), .image(let p, _): return p
        }
    }
    var bounds: CGRect {
        switch self {
        case .line(_, let l): return l.bounds
        case .image(_, let i): return i.bounds
        }
    }
}

/// Everything a document window edits: the PDF, the current tool and
/// selection, and the undoable operations on annotations, pages and content.
@Observable
final class EditorController {
    @ObservationIgnored unowned let document: PDFEditorDocument
    @ObservationIgnored weak var pdfView: EditorPDFView?
    @ObservationIgnored var onPagesChanged: ((_ reloadAll: Bool) -> Void)?
    @ObservationIgnored var onPageReplaced: ((Int) -> Void)?
    @ObservationIgnored var onOverlayChanged: (() -> Void)?
    /// Asks for the owner password of a PDF that limits changes.
    @ObservationIgnored var onNeedsOwnerPassword: (() -> Void)?
    /// Opens the Security sheet.
    @ObservationIgnored var onShowSecurity: (() -> Void)?

    var pdf: PDFDocument { document.pdf }

    var tool: Tool = .select {
        didSet {
            // A PDF that limits changes is read-only until its owner password is given.
            if tool != .browse, isRestricted {
                tool = .browse
                onNeedsOwnerPassword?()
                return
            }
            if !ribbonTab.tools.contains(tool) { ribbonTab = .tab(for: tool) }
            if oldValue != tool {
                selectedAnnotation = nil
                contentSelection = nil
                areaSelection = nil
                pdfView?.toolChanged()
            }
        }
    }
    var selectedAnnotation: PDFAnnotation? {
        didSet { if oldValue !== selectedAnnotation { revision += 1; onOverlayChanged?() } }
    }
    var contentSelection: ContentSelection? {
        didSet {
            revision += 1; onOverlayChanged?()
        }
    }
    /// Part of a page chosen with the Select Area tool.
    var areaSelection: AreaSelection? {
        didSet { revision += 1; onOverlayChanged?() }
    }
    /// The ribbon tab on show.
    var ribbonTab = RibbonTab.home
    /// Index into `DisplayModes.all` of the page layout.
    private(set) var displayModeIndex = 1

    func setDisplayMode(_ index: Int) {
        guard DisplayModes.all.indices.contains(index) else { return }
        displayModeIndex = index
        pdfView?.displayMode = DisplayModes.all[index].mode
    }

    /// Bumped on any change so the inspector re-reads annotation properties.
    var revision = 0
    var currentPageIndex = 0
    var selectedPageIndexes = IndexSet()

    // Tab order editing: where the next click-to-sequence click goes, and the
    // stop the pointer is over in the inspector's list.
    var tabSequenceNext = 0
    @ObservationIgnored var tabSequencePage: ObjectIdentifier?
    var tabOrderHover: ObjectIdentifier? {
        didSet { if oldValue != tabOrderHover { onOverlayChanged?() } }
    }

    // Defaults for new items.
    var strokeColor: NSColor = .systemRed
    var fillColor: NSColor? = nil
    var lineWidth: CGFloat = 2
    var highlightColor: NSColor = NSColor.systemYellow.withAlphaComponent(0.5)
    var textBoxFontSize: CGFloat = 14
    var newTextFontName = "Helvetica"
    var newTextSize: Double = 12
    var newTextColor: NSColor = .black

    @ObservationIgnored private var contentCache: [ObjectIdentifier: EditablePage] = [:]
    /// Documents the swapped-in pages came from; kept so their pages stay valid.
    @ObservationIgnored private var keepAlive: [PDFDocument] = []
    @ObservationIgnored private var coalesceKey: String?
    @ObservationIgnored private var coalesceTime = Date.distantPast

    init(document: PDFEditorDocument) {
        self.document = document
    }

    var undoManager: UndoManager? { document.undoManager }

    // MARK: - Security

    /// The open PDF limits changes and its owner password hasn't been given,
    /// so PDFKit refuses edits: the editing tools and commands ask for it.
    var isRestricted: Bool {
        _ = revision
        guard pdf.isEncrypted, !pdf.isLocked, pdf.permissionsStatus != .owner else { return false }
        return !(document.encryption?.allowsEverything ?? false)
    }

    /// Changing the protection of an encrypted file takes its owner password.
    var canChangeSecurity: Bool {
        _ = revision
        return !pdf.isEncrypted || pdf.permissionsStatus == .owner
    }

    /// A security change that hasn't been saved yet.
    var securityPending = false

    /// The protection the next save writes, as passwords known and limits.
    var effectiveSecurity: (protected: Bool, needsOpenPassword: Bool, permissions: Permissions?) {
        _ = revision
        if let s = document.newSecurity {
            return (s.isProtected, !s.openPassword.isEmpty, s.limits ? s.permissions : nil)
        }
        guard let info = document.encryption else { return (false, false, nil) }
        return (true, document.neededOpenPassword, info.allowsEverything ? nil : Permissions(info))
    }

    /// Tries a password as the owner password. True if it lifted the limits.
    func unlockAsOwner(_ password: String) -> Bool {
        _ = pdf.unlock(withPassword: password)
        // `unlock` succeeds for any password once a file is open; the
        // permission level says whether this one was the owner's.
        guard pdf.permissionsStatus == .owner else { return false }
        document.ownerPassword = password
        changed()
        return true
    }

    func setSecurity(_ settings: SecuritySettings?) {
        let old = document.newSecurity
        let oldPending = securityPending
        document.newSecurity = settings
        securityPending = true
        undoManager?.registerUndo(withTarget: self) { c in
            c.setSecurity(old)
            c.securityPending = oldPending
        }
        undoManager?.setActionName(settings?.isProtected == false ? "Remove Protection" : "Change Security")
        changed()
    }

    /// Called after a save that wrote `settings`.
    func securitySaved(_ settings: SecuritySettings?) {
        if settings == document.newSecurity { securityPending = false }
    }

    func changed() {
        revision += 1
        onOverlayChanged?()
    }

    func documentReloaded() {
        contentCache.removeAll()
        selectedAnnotation = nil
        contentSelection = nil
        areaSelection = nil
        pdfView?.document = pdf
        onPagesChanged?(true)
    }

    func commitPendingEdits() {
        pdfView?.overlay.commitInlineEditor()
    }

    /// Whether text is being typed into the page right now.
    var isEditingInline: Bool { pdfView?.overlay.isEditingInline ?? false }

    // MARK: - Annotations

    func add(_ annotation: PDFAnnotation, to page: PDFPage, actionName: String) {
        page.addAnnotation(annotation)
        undoManager?.registerUndo(withTarget: self) { $0.remove(annotation, actionName: actionName) }
        undoManager?.setActionName(actionName)
        pdfView?.annotationsChanged(on: page)
        changed()
    }

    func remove(_ annotation: PDFAnnotation, actionName: String = "Delete") {
        guard let page = annotation.page else { return }
        page.removeAnnotation(annotation)
        if selectedAnnotation === annotation { selectedAnnotation = nil }
        undoManager?.registerUndo(withTarget: self) { $0.add(annotation, to: page, actionName: actionName) }
        undoManager?.setActionName(actionName)
        pdfView?.annotationsChanged(on: page)
        changed()
    }

    /// Sets a property with undo. Repeated changes to the same property within
    /// a moment (typing, dragging a slider) undo as one step.
    func set<T>(_ annotation: PDFAnnotation, _ keyPath: ReferenceWritableKeyPath<PDFAnnotation, T>, _ value: T, actionName: String) {
        let old = annotation[keyPath: keyPath]
        annotation.discardStoredAppearance()
        annotation[keyPath: keyPath] = value
        let key = "\(ObjectIdentifier(annotation))-\(keyPath.hashValue)"
        let now = Date()
        if coalesceKey != key || now.timeIntervalSince(coalesceTime) > 1.5 {
            undoManager?.registerUndo(withTarget: self) { $0.set(annotation, keyPath, old, actionName: actionName) }
            undoManager?.setActionName(actionName)
        }
        coalesceKey = key
        coalesceTime = now
        if let page = annotation.page { pdfView?.annotationsChanged(on: page) }
        changed()
    }

    /// Ends coalescing so the next change is its own undo step.
    func breakCoalescing() { coalesceKey = nil }

    func setBounds(_ annotation: PDFAnnotation, from old: CGRect, to new: CGRect, actionName: String) {
        guard old != new else { return }
        if old.size != new.size { annotation.discardStoredAppearance() }
        annotation.bounds = new
        undoManager?.registerUndo(withTarget: self) { $0.setBounds(annotation, from: new, to: old, actionName: actionName) }
        undoManager?.setActionName(actionName)
        if let page = annotation.page { pdfView?.annotationsChanged(on: page) }
        changed()
    }

    /// Replaces an annotation with another (used where PDFKit needs a fresh
    /// object, e.g. after rescaling ink paths).
    func replace(_ old: PDFAnnotation, with new: PDFAnnotation, actionName: String) {
        guard let page = old.page else { return }
        page.removeAnnotation(old)
        page.addAnnotation(new)
        if selectedAnnotation === old { selectedAnnotation = new }
        undoManager?.registerUndo(withTarget: self) { $0.replace(new, with: old, actionName: actionName) }
        undoManager?.setActionName(actionName)
        pdfView?.annotationsChanged(on: page)
        changed()
    }

    func uniqueFieldName(_ base: String) -> String {
        var used = Set<String>()
        for i in 0..<pdf.pageCount {
            for a in pdf.page(at: i)?.annotations ?? [] { if let n = a.fieldName { used.insert(n) } }
        }
        var i = 1
        while used.contains("\(base) \(i)") { i += 1 }
        return "\(base) \(i)"
    }

    // MARK: - Pages

    func insert(_ pages: [PDFPage], at index: Int, actionName: String) {
        for (k, p) in pages.enumerated() { pdf.insert(p, at: index + k) }
        undoManager?.registerUndo(withTarget: self) { c in
            c.removePages(at: IndexSet(index..<(index + pages.count)), actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        onPagesChanged?(true)
        changed()
    }

    func removePages(at indexes: IndexSet, actionName: String) {
        guard !indexes.isEmpty, indexes.count < pdf.pageCount else {
            NSSound.beep()
            return
        }
        var removed: [(Int, PDFPage)] = []
        for i in indexes.reversed() {
            if let p = pdf.page(at: i) {
                removed.append((i, p))
                pdf.removePage(at: i)
            }
        }
        undoManager?.registerUndo(withTarget: self) { c in
            for (i, p) in removed.reversed() { c.pdf.insert(p, at: i) }
            c.undoManager?.registerUndo(withTarget: c) { $0.removePages(at: indexes, actionName: actionName) }
            c.onPagesChanged?(true)
            c.changed()
        }
        undoManager?.setActionName(actionName)
        selectedAnnotation = nil
        contentSelection = nil
        onPagesChanged?(true)
        changed()
    }

    func rotate(_ indexes: IndexSet, by degrees: Int) {
        for i in indexes {
            guard let p = pdf.page(at: i) else { continue }
            p.rotation = ((p.rotation + degrees) % 360 + 360) % 360
        }
        undoManager?.registerUndo(withTarget: self) { $0.rotate(indexes, by: -degrees) }
        undoManager?.setActionName("Rotate")
        pdfView?.layoutDocumentView()
        onPagesChanged?(true)
        changed()
    }

    /// Moves pages so the first lands at `destination` (an index in the
    /// document before the move).
    func movePages(_ indexes: IndexSet, to destination: Int) {
        let pages = indexes.compactMap { pdf.page(at: $0) }
        guard !pages.isEmpty else { return }
        let before = (0..<pdf.pageCount).compactMap { pdf.page(at: $0) }
        let target = destination - indexes.filter { $0 < destination }.count
        for i in indexes.reversed() { pdf.removePage(at: i) }
        for (k, p) in pages.enumerated() { pdf.insert(p, at: min(target + k, pdf.pageCount)) }
        undoManager?.registerUndo(withTarget: self) { c in c.restoreOrder(before) }
        undoManager?.setActionName(pages.count == 1 ? "Move Page" : "Move Pages")
        // Keep the moved pages selected so a second move acts on them again.
        // One selected page is tracked as the current page, more as a set.
        selectedPageIndexes = pages.count > 1 ? IndexSet(target..<(target + pages.count)) : []
        show(pages[0])
        onPagesChanged?(true)
        changed()
    }

    /// Makes `page` the current page after the page order has changed.
    private func show(_ page: PDFPage?) {
        guard let page, let view = pdfView else { return }
        view.layoutDocumentView()
        view.go(to: page)
    }

    private func restoreOrder(_ order: [PDFPage]) {
        let current = (0..<pdf.pageCount).compactMap { pdf.page(at: $0) }
        let shown = pdfView?.currentPage
        while pdf.pageCount > 0 { pdf.removePage(at: 0) }
        for (i, p) in order.enumerated() { pdf.insert(p, at: i) }
        undoManager?.registerUndo(withTarget: self) { $0.restoreOrder(current) }
        selectedPageIndexes = []
        show(shown)
        onPagesChanged?(true)
        changed()
    }

    func setCrop(_ page: PDFPage, to rect: CGRect?) {
        let old = page.bounds(for: .cropBox)
        let media = page.bounds(for: .mediaBox)
        page.setBounds(rect ?? media, for: .cropBox)
        undoManager?.registerUndo(withTarget: self) { $0.setCrop(page, to: old) }
        undoManager?.setActionName(rect == nil ? "Remove Crop" : "Crop")
        pdfView?.layoutDocumentView()
        if let i = Optional(pdf.index(for: page)) { onPageReplaced?(i) }
        changed()
    }

    // MARK: - Page content (the PDF engine)

    /// The engine's view of a page, built from a copy of the page saved alone.
    func editablePage(for page: PDFPage) -> EditablePage? {
        let key = ObjectIdentifier(page)
        if let p = contentCache[key] { return p }
        guard let data = isolatedData(for: page), let ep = try? EditablePage(data: data) else { return nil }
        contentCache[key] = ep
        return ep
    }

    private func isolatedData(for page: PDFPage) -> Data? {
        guard let copy = page.copy() as? PDFPage else { return nil }
        for a in copy.annotations { copy.removeAnnotation(a) }
        let single = PDFDocument()
        single.insert(copy, at: 0)
        return single.dataRepresentation()
    }

    /// Runs an engine edit on a page and swaps the result in, with undo.
    /// Returns the new page.
    @discardableResult
    func editContent(of page: PDFPage, actionName: String, _ body: (EditablePage) throws -> Data) -> PDFPage? {
        guard let ep = editablePage(for: page) else {
            presentError("This page's content couldn't be read.")
            return nil
        }
        do {
            let data = try body(ep)
            guard let newDoc = PDFDocument(data: data), let newPage = newDoc.page(at: 0) else {
                presentError("The edited page couldn't be read back.")
                return nil
            }
            keepAlive.append(newDoc)
            contentCache[ObjectIdentifier(newPage)] = try? EditablePage(data: data)
            swap(page, for: newPage, actionName: actionName)
            return newPage
        } catch {
            presentError("\(error)")
            return nil
        }
    }

    private func swap(_ old: PDFPage, for new: PDFPage, actionName: String) {
        let index = pdf.index(for: old)
        guard index != NSNotFound else { return }
        let scroll = pdfView?.scrollPosition
        new.rotation = old.rotation
        for a in old.annotations {
            old.removeAnnotation(a)
            new.addAnnotation(a)
        }
        pdf.removePage(at: index)
        pdf.insert(new, at: index)
        // The new page object is the same page as far as tab order goes.
        let (oldID, newID) = (ObjectIdentifier(old), ObjectIdentifier(new))
        if let s = document.fileTabSettings[oldID] { document.fileTabSettings[newID] = s }
        if document.customTabOrderPages.contains(oldID) { document.customTabOrderPages.insert(newID) }
        if let scroll { pdfView?.scrollPosition = scroll }
        undoManager?.registerUndo(withTarget: self) { $0.swap(new, for: old, actionName: actionName) }
        undoManager?.setActionName(actionName)
        if contentSelection?.page === old { contentSelection = nil }
        if areaSelection?.page === old { areaSelection = nil }
        onPageReplaced?(index)
        changed()
    }

    /// After an edit, select the line at a point on the new page, if any.
    func reselectLine(on page: PDFPage, near point: CGPoint) {
        guard let ep = editablePage(for: page) else { return }
        if let line = ep.lines.first(where: { $0.bounds.insetBy(dx: -1, dy: -1).contains(point) }) {
            contentSelection = .line(page, line)
        }
    }

    func deleteContentSelection() {
        guard let sel = contentSelection else { return }
        switch sel {
        case .line(let page, let line):
            editContent(of: page, actionName: "Delete Text") { try $0.delete(line) }
        case .image(let page, let image):
            editContent(of: page, actionName: "Delete Image") { try $0.delete(image) }
        }
        contentSelection = nil
    }

    func applyTextEdit(_ edit: TextEdit, to line: TextLine, on page: PDFPage, actionName: String) {
        guard !edit.isEmpty else { return }
        let anchor = CGPoint(x: line.bounds.midX + (edit.offset?.width ?? 0), y: line.bounds.midY + (edit.offset?.height ?? 0))
        if let newPage = editContent(of: page, actionName: actionName, { try $0.apply(edit, to: line) }) {
            reselectLine(on: newPage, near: anchor)
        }
    }

    /// Rewrites a block of page text, wrapped to the block's width.
    func applyParagraphEdit(_ text: String, to p: TextParagraph, on page: PDFPage) {
        let anchor = CGPoint(x: p.first.bounds.minX + 1, y: p.first.bounds.midY)
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Delete Text" : "Edit Text"
        if let newPage = editContent(of: page, actionName: name, { try $0.apply(text: text, to: p) }) {
            reselectLine(on: newPage, near: anchor)
        }
    }

    func addText(_ text: String, at point: CGPoint, on page: PDFPage) {
        let c = newTextColor.usingColorSpace(.deviceRGB) ?? .black
        let color = RGBColor(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent))
        // Turn the text with the page's rotation so it reads upright on screen.
        let angle = Double(page.rotation)
        if let newPage = editContent(of: page, actionName: "Add Text", {
            try $0.addText(text, at: point, fontName: newTextFontName, size: newTextSize, color: color, angle: angle)
        }) {
            let along = PageGeometry.pageVector(CGVector(dx: 2, dy: newTextSize * 0.3), on: newPage)
            reselectLine(on: newPage, near: CGPoint(x: point.x + along.dx, y: point.y + along.dy))
        }
    }

    func insertImage(from url: URL, on page: PDFPage, center: CGPoint?) {
        guard let data = try? Data(contentsOf: url) else {
            presentError("That file isn't an image that can be placed.")
            return
        }
        insertImage(data: data, on: page, center: center)
    }

    func insertImage(data: Data, on page: PDFPage, center: CGPoint?) {
        guard let image = NSImage(data: data) else {
            presentError("That file isn't an image that can be placed.")
            return
        }
        let crop = page.bounds(for: .cropBox)
        // Size the image against the page as it is shown, which for a page
        // rotated a quarter turn has width and height swapped.
        let sideways = (page.rotation / 90) % 2 != 0
        let shown = sideways ? CGSize(width: crop.height, height: crop.width) : crop.size
        var size = image.size
        let scale = min(1, shown.width * 0.6 / max(size.width, 1), shown.height * 0.6 / max(size.height, 1))
        size = CGSize(width: size.width * scale, height: size.height * scale)
        if sideways { size = CGSize(width: size.height, height: size.width) }
        let c = center ?? CGPoint(x: crop.midX, y: crop.midY)
        let rect = CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
        let rotation = page.rotation
        if let newPage = editContent(of: page, actionName: "Insert Image", { try $0.addImage(data, in: rect, pageRotation: rotation) }),
           let ep = editablePage(for: newPage), let img = ep.images.last {
            tool = .editContent
            contentSelection = .image(newPage, img)
        }
    }

    /// Replaces text throughout the document. Returns the number of replacements.
    func replaceAll(_ search: String, with replacement: String, caseSensitive: Bool) -> Int {
        guard !search.isEmpty else { return 0 }
        var total = 0
        undoManager?.beginUndoGrouping()
        for i in 0..<pdf.pageCount {
            guard let page = pdf.page(at: i), let ep = editablePage(for: page) else { continue }
            guard let result = try? ep.replaceAll(search, with: replacement, caseSensitive: caseSensitive) else { continue }
            total += result.count
            _ = editContent(of: page, actionName: "Replace All") { _ in result.data }
        }
        undoManager?.endUndoGrouping()
        undoManager?.setActionName("Replace All")
        return total
    }

    func presentError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn't make that change"
        alert.informativeText = message
        if let w = pdfView?.window { alert.beginSheetModal(for: w) } else { alert.runModal() }
    }
}

// MARK: - Annotation helpers

extension PDFAnnotation {
    var kind: String {
        if type == "Widget" {
            switch widgetFieldType {
            case .text: return isMultiline ? "Text Area" : "Text Field"
            case .choice: return isListChoice ? "List Box" : "Dropdown"
            case .signature: return "Signature Field"
            case .button:
                switch widgetControlType {
                case .checkBoxControl: return "Checkbox"
                case .radioButtonControl: return "Radio Button"
                default: return "Push Button"
                }
            default: return "Form Field"
            }
        }
        switch type ?? "" {
        case "FreeText": return "Text Box"
        case "Text": return "Note"
        case "Square": return "Rectangle"
        case "Circle": return "Oval"
        case "Line": return endLineStyle == .none && startLineStyle == .none ? "Line" : "Arrow"
        case "Ink": return "Drawing"
        case "Highlight": return "Highlight"
        case "Underline": return "Underline"
        case "StrikeOut": return "Strikethrough"
        case "Link": return "Link"
        case "Stamp": return "Stamp"
        case "Popup": return "Popup"
        default: return type ?? "Annotation"
        }
    }

    var isWidget: Bool { type == "Widget" }
    var isTextMarkup: Bool { ["Highlight", "Underline", "StrikeOut", "Squiggly"].contains(type ?? "") }
    var isLine: Bool { type == "Line" }
    var isInk: Bool { type == "Ink" }

    /// The field's /Ff flags.
    var fieldFlags: Int {
        get { (value(forAnnotationKey: .widgetFieldFlags) as? NSNumber)?.intValue ?? 0 }
        set { setValue(NSNumber(value: newValue), forAnnotationKey: .widgetFieldFlags) }
    }

    @objc var isRequiredField: Bool {
        get { fieldFlags & 2 != 0 }
        set { fieldFlags = newValue ? (fieldFlags | 2) : (fieldFlags & ~2) }
    }

    @objc var borderWidth: CGFloat {
        get { border?.lineWidth ?? 0 }
        set {
            let b = border ?? PDFBorder()
            b.lineWidth = newValue
            border = b
        }
    }

    @objc var isDashed: Bool {
        get { border?.style == .dashed }
        set {
            let b = border ?? PDFBorder()
            b.style = newValue ? .dashed : .solid
            if newValue { b.dashPattern = [4, 3] }
            border = b
        }
    }

    /// Absolute start and end points of a line annotation, in page space.
    var absoluteLinePoints: (CGPoint, CGPoint) {
        let o = bounds.origin
        return (CGPoint(x: startPoint.x + o.x, y: startPoint.y + o.y), CGPoint(x: endPoint.x + o.x, y: endPoint.y + o.y))
    }

    func setAbsoluteLinePoints(_ a: CGPoint, _ b: CGPoint) {
        let pad = max(borderWidth, 1) * 4 + 6
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -pad, dy: -pad)
        bounds = r
        startPoint = CGPoint(x: a.x - r.minX, y: a.y - r.minY)
        endPoint = CGPoint(x: b.x - r.minX, y: b.y - r.minY)
    }
}

extension PDFAnnotation {
    /// Drops the drawing a PDF file stored for this annotation, so PDFKit
    /// draws it from its properties again.
    ///
    /// PDFKit draws an annotation read from a file from that stored drawing,
    /// and many changes (a text box's alignment, font, text colour, border or
    /// size; a shape's border; a field's background) leave it in place, so
    /// they don't show and saving writes the old drawing back. Saving writes
    /// a fresh one. Checkboxes and radio buttons keep theirs: it holds their
    /// on and off looks.
    func discardStoredAppearance() {
        guard !(self is TurnedTextBox) else { return }
        switch type ?? "" {
        case "FreeText", "Square", "Circle", "Line", "Ink":
            break
        case "Widget":
            guard widgetFieldType == .text || widgetFieldType == .choice else { return }
        default:
            return
        }
        removeValue(forAnnotationKey: PDFAnnotationKey(rawValue: "/AP"))
    }
}
