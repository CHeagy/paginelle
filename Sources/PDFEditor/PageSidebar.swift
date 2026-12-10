import AppKit
import PDFKit

private let pageDragType = NSPasteboard.PasteboardType("com.claireheagy.pdfeditor.page-index")

/// Page thumbnails: click to go to a page, drag to reorder, drop PDFs or
/// images to insert, right-click for page commands.
final class PageSidebarController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    unowned let controller: EditorController
    private let collection = NSCollectionView()
    private let cache = NSCache<NSString, NSImage>()
    private var syncingSelection = false
    private var refreshWork: DispatchWorkItem?

    init(controller: EditorController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 140, height: 190)
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.backgroundColors = [Theme.panel]
        collection.register(ThumbnailItem.self, forItemWithIdentifier: ThumbnailItem.id)
        collection.registerForDraggedTypes([pageDragType, .fileURL])
        collection.setDraggingSourceOperationMask(.move, forLocal: true)
        collection.setDraggingSourceOperationMask(.copy, forLocal: false)
        collection.menu = pageMenu()

        let scroll = NSScrollView()
        scroll.documentView = collection
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.panel
        // A navy backing for the whole column, title bar area included, over the
        // sidebar's own translucent material.
        let backing = NSView()
        backing.wantsLayer = true
        backing.layer?.backgroundColor = Theme.panel.cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false
        backing.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: backing.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: backing.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: backing.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: backing.trailingAnchor),
        ])
        view = backing

        NotificationCenter.default.addObserver(self, selector: #selector(currentPageChanged), name: .PDFViewPageChanged, object: nil)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if let layout = collection.collectionViewLayout as? NSCollectionViewFlowLayout {
            let w = max(90, view.bounds.width - 24)
            let size = NSSize(width: w, height: w * 1.3 + 22)
            if layout.itemSize != size { layout.itemSize = size }
        }
    }

    private func pageMenu() -> NSMenu {
        let m = NSMenu()
        let items: [(String, Selector)] = [
            ("Rotate Left", #selector(EditorWindowController.rotateLeft(_:))),
            ("Rotate Right", #selector(EditorWindowController.rotateRight(_:))),
            ("-", #selector(NSObject.description)),
            ("Insert Blank Page After", #selector(EditorWindowController.insertBlankPage(_:))),
            ("Insert Pages from File…", #selector(EditorWindowController.insertPagesFromFile(_:))),
            ("Duplicate", #selector(EditorWindowController.duplicatePages(_:))),
            ("Extract…", #selector(EditorWindowController.extractPages(_:))),
            ("-", #selector(NSObject.description)),
            ("Delete", #selector(EditorWindowController.deletePages(_:))),
        ]
        for (t, s) in items {
            if t == "-" { m.addItem(.separator()) } else { m.addItem(withTitle: t, action: s, keyEquivalent: "") }
        }
        return m
    }

    func reload() {
        cache.removeAllObjects()
        collection.reloadData()
        let sel = controller.selectedPageIndexes.filteredIndexSet { $0 < controller.pdf.pageCount }
        if sel.count > 1 {
            syncingSelection = true
            collection.selectionIndexPaths = Set(sel.map { IndexPath(item: $0, section: 0) })
            syncingSelection = false
        } else {
            selectCurrentPage()
        }
    }

    func reloadPage(_ i: Int) {
        cache.removeAllObjects()
        guard i < collection.numberOfItems(inSection: 0) else { reload(); return }
        collection.reloadItems(at: [IndexPath(item: i, section: 0)])
    }

    /// Annotation edits change how a page looks; redraw the current one shortly.
    func scheduleThumbnailRefresh() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let page = self.controller.pdfView?.currentPage else { return }
            let i = self.controller.pdf.index(for: page)
            guard i != NSNotFound, i < self.collection.numberOfItems(inSection: 0) else { return }
            self.cache.removeObject(forKey: self.key(for: page))
            if let item = self.collection.item(at: IndexPath(item: i, section: 0)) as? ThumbnailItem {
                item.thumbnail.image = self.thumbnail(for: page)
            }
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    @objc private func currentPageChanged(_ n: Notification) {
        guard (n.object as? PDFView) === controller.pdfView else { return }
        selectCurrentPage()
    }

    private func selectCurrentPage() {
        guard let page = controller.pdfView?.currentPage else { return }
        let i = controller.pdf.index(for: page)
        guard i != NSNotFound, i < collection.numberOfItems(inSection: 0) else { return }
        let ip = IndexPath(item: i, section: 0)
        if collection.selectionIndexPaths.count <= 1, !collection.selectionIndexPaths.contains(ip) {
            syncingSelection = true
            collection.selectionIndexPaths = [ip]
            collection.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
            syncingSelection = false
            controller.selectedPageIndexes = []
        }
    }

    private func key(for page: PDFPage) -> NSString {
        "\(ObjectIdentifier(page).hashValue)-\(page.rotation)-\(page.bounds(for: .cropBox))" as NSString
    }

    private func thumbnail(for page: PDFPage) -> NSImage {
        let k = key(for: page)
        if let img = cache.object(forKey: k) { return img }
        let img = page.thumbnail(of: NSSize(width: 240, height: 320), for: .cropBox)
        cache.setObject(img, forKey: k)
        return img
    }

    // MARK: Data source

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        controller.pdf.pageCount
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: ThumbnailItem.id, for: indexPath) as! ThumbnailItem
        if let page = controller.pdf.page(at: indexPath.item) {
            item.thumbnail.image = thumbnail(for: page)
            item.label.stringValue = page.label ?? "\(indexPath.item + 1)"
        }
        return item
    }

    // MARK: Selection

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        selectionChanged()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        selectionChanged()
    }

    private func selectionChanged() {
        guard !syncingSelection else { return }
        let sel = IndexSet(collection.selectionIndexPaths.map(\.item))
        controller.selectedPageIndexes = sel.count > 1 ? sel : []
        if let last = sel.last, let page = controller.pdf.page(at: last) {
            controller.pdfView?.go(to: page)
        }
    }

    // MARK: Drag and drop

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(indexPath.item), forType: pageDragType)
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        dropOperation.pointee = .before
        if controller.isRestricted { return [] }
        if draggingInfo.draggingSource as? NSCollectionView === collection { return .move }
        return draggingInfo.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        guard !controller.isRestricted else { return false }
        if draggingInfo.draggingSource as? NSCollectionView === collection {
            let moving = IndexSet(collection.selectionIndexPaths.map(\.item))
            let src = moving.isEmpty ? IndexSet((draggingInfo.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: pageDragType).flatMap(Int.init) }) : moving
            guard !src.isEmpty else { return false }
            controller.movePages(src, to: indexPath.item)
            return true
        }
        let urls = draggingInfo.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        var after = indexPath.item - 1
        for url in urls {
            let before = controller.pdf.pageCount
            controller.insertPDF(at: url, after: after)
            after += controller.pdf.pageCount - before
        }
        return !urls.isEmpty
    }
}

final class ThumbnailItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("ThumbnailItem")
    let thumbnail = NSImageView()
    let label = NSTextField(labelWithString: "")

    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.wantsLayer = true
        thumbnail.layer?.shadowOpacity = 0.25
        thumbnail.layer?.shadowRadius = 2
        thumbnail.layer?.shadowOffset = CGSize(width: 0, height: -1)
        label.alignment = .center
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(thumbnail)
        v.addSubview(label)
        NSLayoutConstraint.activate([
            thumbnail.topAnchor.constraint(equalTo: v.topAnchor, constant: 4),
            thumbnail.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 6),
            thumbnail.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -6),
            thumbnail.bottomAnchor.constraint(equalTo: label.topAnchor, constant: -3),
            label.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            label.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -2),
        ])
        view = v
    }

    override var isSelected: Bool {
        didSet { updateSelection() }
    }

    private func updateSelection() {
        view.layer?.cornerRadius = 6
        view.layer?.backgroundColor = isSelected ? Theme.blue.withAlphaComponent(0.35).cgColor : nil
        label.textColor = isSelected ? .labelColor : .secondaryLabelColor
    }
}
