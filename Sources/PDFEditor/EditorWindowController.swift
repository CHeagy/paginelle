import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

final class EditorWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    let controller: EditorController
    let pdfView: EditorPDFView
    private let split = NSSplitViewController()
    private let sidebar: PageSidebarController
    private var sidebarItem: NSSplitViewItem!
    private var inspectorItem: NSSplitViewItem!

    init(document: PDFEditorDocument) {
        controller = EditorController(document: document)
        document.editor = controller
        pdfView = EditorPDFView(controller: controller)
        controller.pdfView = pdfView
        sidebar = PageSidebarController(controller: controller)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 760, height: 480)
        window.toolbarStyle = .unified
        Theme.style(window)
        super.init(window: window)
        window.delegate = self

        // Centre: tool strip above the PDF.
        let center = NSViewController()
        let container = NSView()
        let strip = NSHostingView(rootView: ToolStrip(c: controller))
        strip.translatesAutoresizingMaskIntoConstraints = false
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(strip)
        container.addSubview(pdfView)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            strip.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: strip.bottomAnchor),
            pdfView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            pdfView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        center.view = container

        let inspector = NSHostingController(rootView: InspectorView(c: controller))
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 150
        sidebarItem.maximumThickness = 260
        let centerItem = NSSplitViewItem(viewController: center)
        centerItem.minimumThickness = 360
        inspectorItem = NSSplitViewItem(inspectorWithViewController: BelowTitlebarController(inspector))
        inspectorItem.minimumThickness = 260
        inspectorItem.maximumThickness = 360
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(centerItem)
        split.addSplitViewItem(inspectorItem)
        split.splitView.autosaveName = "PDFEditorSplit"
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1280, height: 860))

        let toolbar = NSToolbar(identifier: "PDFEditorToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar

        pdfView.document = document.pdf
        controller.onPagesChanged = { [weak self] _ in
            self?.sidebar.reload()
            self?.pdfView.layoutDocumentView()
        }
        controller.onPageReplaced = { [weak self] i in self?.sidebar.reloadPage(i) }
        controller.onOverlayChanged = { [weak self] in
            self?.pdfView.overlay.needsDisplay = true
            self?.sidebar.scheduleThumbnailRefresh()
        }
        controller.onNeedsOwnerPassword = { [weak self] in self?.askForOwnerPassword() }
        controller.onShowSecurity = { [weak self] in self?.showSecurity(nil) }
        controller.tool = controller.isRestricted ? .browse : .select
        window.setFrameAutosaveName("PDFEditorWindow")
        if !window.setFrameUsingName("PDFEditorWindow") { window.center() }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if controller.pdf.isLocked { DispatchQueue.main.async { self.askForPassword() } }
    }

    private var doc: PDFEditorDocument { controller.document }

    // MARK: Encrypted files

    private func askForPassword(failed: Bool = false) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = failed ? "That password didn't work" : "This PDF is password protected"
        alert.informativeText = "Enter the password to open “\(doc.displayName ?? "this document")”."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] resp in
            guard let self else { return }
            if resp == .alertFirstButtonReturn {
                let pw = field.stringValue
                if self.controller.pdf.unlock(withPassword: pw) {
                    if self.controller.pdf.permissionsStatus == .owner {
                        self.doc.ownerPassword = pw
                        // Owner and open passwords are the same when nothing is limited.
                        if self.doc.encryption?.allowsEverything ?? true { self.doc.openPassword = pw }
                    } else {
                        self.doc.openPassword = pw
                    }
                    self.controller.documentReloaded()
                    if self.controller.isRestricted { self.controller.tool = .browse }
                } else {
                    self.askForPassword(failed: true)
                }
            } else {
                self.doc.close()
            }
        }
    }

    /// Asks for the owner password of a PDF that limits changes.
    func askForOwnerPassword(failed: Bool = false) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = failed ? "That isn't the owner password" : "This PDF limits changes"
        alert.informativeText = "Enter its owner password to edit it or change its security."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Unlock")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] resp in
            guard let self, resp == .alertFirstButtonReturn else { return }
            if !self.controller.unlockAsOwner(field.stringValue) {
                DispatchQueue.main.async { self.askForOwnerPassword(failed: true) }
            }
        }
    }

    /// False, after asking for the owner password, when the PDF limits changes.
    private func mayEdit() -> Bool {
        guard controller.isRestricted else { return true }
        askForOwnerPassword()
        return false
    }

    // MARK: Toolbar

    private let zoomID = NSToolbarItem.Identifier("zoom")
    private let pageID = NSToolbarItem.Identifier("pageNumber")
    private let editTextID = NSToolbarItem.Identifier("editText")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, zoomID, .flexibleSpace, editTextID, .inspectorTrackingSeparator, .flexibleSpace, .toggleInspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case zoomID:
            let group = NSToolbarItemGroup(itemIdentifier: id, images: [
                NSImage(systemSymbolName: "minus.magnifyingglass", accessibilityDescription: "Zoom Out")!,
                NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: "Zoom In")!,
            ], selectionMode: .momentary, labels: ["Zoom Out", "Zoom In"], target: self, action: #selector(zoomSegment(_:)))
            group.label = "Zoom"
            return group
        case editTextID:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Edit Text"
            item.toolTip = "Edit the page's text and images"
            item.image = NSImage(systemSymbolName: "character.cursor.ibeam", accessibilityDescription: "Edit Text")
            item.isBordered = true
            item.target = self
            item.action = #selector(toggleEditContent(_:))
            return item
        default:
            return nil
        }
    }

    @objc private func zoomSegment(_ sender: NSToolbarItemGroup) {
        if sender.selectedIndex == 0 { pdfView.zoomOut(nil) } else { pdfView.zoomIn(nil) }
    }

    @objc func toggleEditContent(_ sender: Any?) {
        controller.tool = controller.tool == .editContent ? .select : .editContent
    }

    // MARK: Targets

    /// Pages the page commands act on: the sidebar selection, or the current page.
    private var targetPages: IndexSet {
        let sel = controller.selectedPageIndexes.filteredIndexSet { $0 < controller.pdf.pageCount }
        if !sel.isEmpty { return sel }
        if let p = pdfView.currentPage { return IndexSet(integer: controller.pdf.index(for: p)) }
        return IndexSet(integer: 0)
    }

    // MARK: View

    @objc func toggleSidebar(_ sender: Any?) { split.toggleSidebar(sender) }
    @objc func toggleInspector(_ sender: Any?) { split.toggleInspector(sender) }
    @objc func zoomActual(_ sender: Any?) { pdfView.scaleFactor = 1 }
    @objc func zoomFit(_ sender: Any?) { pdfView.autoScales = true }
    @objc func zoomIn(_ sender: Any?) { pdfView.zoomIn(sender) }
    @objc func zoomOut(_ sender: Any?) { pdfView.zoomOut(sender) }
    @objc func setDisplayMode(_ sender: NSMenuItem) {
        pdfView.displayMode = [PDFDisplayMode.singlePage, .singlePageContinuous, .twoUp, .twoUpContinuous][sender.tag]
    }
    @objc func chooseTool(_ sender: NSMenuItem) {
        if let t = Tool(rawValue: sender.tag) { controller.tool = t }
    }
    @objc func previousPage(_ sender: Any?) { pdfView.goToPreviousPage(sender) }
    @objc func nextPage(_ sender: Any?) { pdfView.goToNextPage(sender) }

    // MARK: Pages

    @objc func rotateLeft(_ sender: Any?) {
        guard mayEdit() else { return }
        controller.rotate(targetPages, by: -90)
    }
    @objc func rotateRight(_ sender: Any?) {
        guard mayEdit() else { return }
        controller.rotate(targetPages, by: 90)
    }

    /// Keyboard and menu alternative to dragging thumbnails.
    @objc func movePagesUp(_ sender: Any?) {
        guard mayEdit() else { return }
        let pages = targetPages
        guard let first = pages.first, first > 0 else { return }
        controller.movePages(pages, to: first - 1)
    }

    @objc func movePagesDown(_ sender: Any?) {
        guard mayEdit() else { return }
        let pages = targetPages
        guard let last = pages.last, last < controller.pdf.pageCount - 1 else { return }
        controller.movePages(pages, to: last + 2)
    }

    @objc func insertBlankPage(_ sender: Any?) {
        guard mayEdit() else { return }
        let after = targetPages.last ?? 0
        let size = controller.pdf.page(at: after)?.bounds(for: .mediaBox).size ?? CGSize(width: 612, height: 792)
        controller.insert([PageFactory.blankPage(size: size)], at: after + 1, actionName: "Insert Blank Page")
        if let p = controller.pdf.page(at: after + 1) { pdfView.go(to: p) }
    }

    @objc func insertPagesFromFile(_ sender: Any?) {
        guard mayEdit() else { return }
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .image]
        panel.allowsMultipleSelection = true
        panel.message = "Choose PDFs or images to insert after the current page."
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard let self, resp == .OK else { return }
            var after = self.targetPages.last ?? 0
            for url in panel.urls {
                let before = self.controller.pdf.pageCount
                self.controller.insertPDF(at: url, after: after)
                after += self.controller.pdf.pageCount - before
            }
        }
    }

    @objc func duplicatePages(_ sender: Any?) {
        guard mayEdit() else { return }
        let idx = targetPages
        let copies = idx.compactMap { controller.pdf.page(at: $0)?.copy() as? PDFPage }
        controller.insert(copies, at: (idx.last ?? 0) + 1, actionName: "Duplicate Page")
    }

    @objc func deletePages(_ sender: Any?) {
        guard mayEdit() else { return }
        controller.removePages(at: targetPages, actionName: targetPages.count > 1 ? "Delete Pages" : "Delete Page")
        controller.selectedPageIndexes = []
    }

    @objc func extractPages(_ sender: Any?) {
        guard mayEdit() else { return }
        guard let window else { return }
        let idx = targetPages
        let out = PDFDocument()
        for (k, i) in idx.enumerated() {
            if let p = controller.pdf.page(at: i)?.copy() as? PDFPage { out.insert(p, at: k) }
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let base = (doc.displayName as NSString?)?.deletingPathExtension ?? "Document"
        panel.nameFieldStringValue = idx.count == 1 ? "\(base) – page \(idx.first! + 1).pdf" : "\(base) – \(idx.count) pages.pdf"
        panel.beginSheetModal(for: window) { resp in
            if resp == .OK, let url = panel.url { out.write(to: url) }
        }
    }

    @objc func cropToSelection(_ sender: Any?) {
        guard mayEdit() else { return }
        if controller.tool == .browse { controller.tool = .select }
        pdfView.overlay.cropMode = true
        window?.makeFirstResponder(pdfView.overlay)
    }

    @objc func removeCrop(_ sender: Any?) {
        guard mayEdit() else { return }
        for i in targetPages {
            if let p = controller.pdf.page(at: i) { controller.setCrop(p, to: nil) }
        }
    }

    // MARK: Content

    @objc func insertImage(_ sender: Any?) {
        guard mayEdit() else { return }
        guard let window, let page = pdfView.currentPage else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose an image to place on the page."
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard let self, resp == .OK, let url = panel.url else { return }
            self.controller.insertImage(from: url, on: page, center: nil)
        }
    }

    @objc func showFindReplace(_ sender: Any?) {
        guard mayEdit() else { return }
        guard let window else { return }
        let host = NSHostingController(rootView: FindReplaceView(c: controller, close: { [weak window] in
            if let sheet = window?.attachedSheet { window?.endSheet(sheet) }
        }))
        let sheet = NSWindow(contentViewController: host)
        window.beginSheet(sheet)
    }

    @objc func showSecurity(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        guard controller.canChangeSecurity else { askForOwnerPassword(); return }
        let host = NSHostingController(rootView: SecuritySheet(c: controller, close: { [weak window] in
            if let sheet = window?.attachedSheet { window?.endSheet(sheet) }
        }))
        window.beginSheet(NSWindow(contentViewController: host))
    }

    @objc func showDocumentProperties(_ sender: Any?) {
        controller.selectedAnnotation = nil
        controller.contentSelection = nil
        if inspectorItem.isCollapsed { split.toggleInspector(nil) }
    }

    // MARK: Export and print

    @objc func printDocument(_ sender: Any?) {
        pdfView.print(with: doc.printInfo, autoRotate: true)
    }

    @objc func exportFlattened(_ sender: Any?) {
        guard mayEdit() else { return }
        guard let window else { return }
        controller.commitPendingEdits()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let base = (doc.displayName as NSString?)?.deletingPathExtension ?? "Document"
        panel.nameFieldStringValue = "\(base) (flattened).pdf"
        panel.message = "Annotations and form fields are drawn into the pages and can no longer be edited."
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard let self, resp == .OK, let url = panel.url else { return }
            if let data = self.controller.pdf.dataRepresentation(options: [PDFDocumentWriteOption.burnInAnnotationsOption: true]) {
                try? data.write(to: url)
            }
        }
    }

    @objc func exportWithPassword(_ sender: Any?) {
        guard mayEdit() else { return }
        guard let window else { return }
        controller.commitPendingEdits()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let base = (doc.displayName as NSString?)?.deletingPathExtension ?? "Document"
        panel.nameFieldStringValue = "\(base) (protected).pdf"
        let openField = NSSecureTextField(frame: NSRect(x: 150, y: 36, width: 220, height: 22))
        let ownerField = NSSecureTextField(frame: NSRect(x: 150, y: 6, width: 220, height: 22))
        let l1 = NSTextField(labelWithString: "Password to open:")
        l1.frame = NSRect(x: 10, y: 38, width: 135, height: 18); l1.alignment = .right
        let l2 = NSTextField(labelWithString: "Password to edit:")
        l2.frame = NSRect(x: 10, y: 8, width: 135, height: 18); l2.alignment = .right
        let acc = NSView(frame: NSRect(x: 0, y: 0, width: 390, height: 66))
        [l1, l2, openField, ownerField].forEach(acc.addSubview)
        panel.accessoryView = acc
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard let self, resp == .OK, let url = panel.url else { return }
            var opts: [PDFDocumentWriteOption: Any] = [:]
            if !openField.stringValue.isEmpty { opts[.userPasswordOption] = openField.stringValue }
            let owner = ownerField.stringValue.isEmpty ? openField.stringValue : ownerField.stringValue
            if !owner.isEmpty { opts[.ownerPasswordOption] = owner }
            if !self.controller.pdf.write(to: url, withOptions: opts) {
                self.controller.presentError("The protected copy couldn't be written.")
            }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(chooseTool(_:)):
            item.state = controller.tool.rawValue == item.tag ? .on : .off
        case #selector(setDisplayMode(_:)):
            let modes: [PDFDisplayMode] = [.singlePage, .singlePageContinuous, .twoUp, .twoUpContinuous]
            item.state = modes[item.tag] == pdfView.displayMode ? .on : .off
        case #selector(toggleSidebar(_:)):
            item.title = sidebarItem.isCollapsed ? "Show Pages" : "Hide Pages"
        case #selector(toggleInspector(_:)):
            item.title = inspectorItem.isCollapsed ? "Show Inspector" : "Hide Inspector"
        case #selector(movePagesUp(_:)):
            return (targetPages.first ?? 0) > 0
        case #selector(movePagesDown(_:)):
            return (targetPages.last ?? Int.max) < controller.pdf.pageCount - 1
        case #selector(deletePages(_:)):
            return controller.pdf.pageCount > targetPages.count
        case #selector(previousPage(_:)):
            return pdfView.canGoToPreviousPage
        case #selector(nextPage(_:)):
            return pdfView.canGoToNextPage
        default:
            break
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        controller.commitPendingEdits()
    }
}

/// Holds a view controller's view below the title bar instead of under it.
///
/// An inspector item extends under the title bar, and SwiftUI then draws
/// the inspector's content lower than it hit-tests it, by about the title
/// bar's height: hover, tap and drag land on the wrong rows. Keeping the
/// hosting view out of the title bar leaves it no inset to get wrong.
final class BelowTitlebarController: NSViewController {
    private let content: NSViewController

    init(_ content: NSViewController) {
        self.content = content
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = Theme.panel.cgColor
        addChild(content)
        let v = content.view
        v.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            v.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            v.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        view = container
    }
}
