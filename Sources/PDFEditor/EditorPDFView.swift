import AppKit
import PDFKit

/// PDFKit's view with an overlay on top that implements the editing tools.
/// In the Read tool the overlay steps aside and PDFKit handles everything
/// (text selection, links, form filling).
final class EditorPDFView: PDFView {
    let overlay: OverlayView
    unowned let controller: EditorController

    init(controller: EditorController) {
        self.controller = controller
        overlay = OverlayView(controller: controller)
        super.init(frame: .zero)
        autoScales = true
        displayMode = .singlePageContinuous
        displaysPageBreaks = true
        backgroundColor = NSColor.windowBackgroundColor
        overlay.pdfView = self
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        let nc = NotificationCenter.default
        for name in [Notification.Name.PDFViewScaleChanged, .PDFViewPageChanged, .PDFViewDocumentChanged, .PDFViewDisplayModeChanged] {
            nc.addObserver(self, selector: #selector(viewChanged(_:)), name: name, object: self)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeScrolling()
        gestureRecognizers.forEach(routeThroughGate)
        updateGestureRecognizers()
        // Keep the overlay above PDFKit's own subviews.
        if subviews.last !== overlay {
            overlay.removeFromSuperview()
            addSubview(overlay)
        }
    }

    /// Sits between PDFKit's gesture recognisers and PDFKit: PDFKit's clicks
    /// would edit a turned text field upright, and the overlay fills those in
    /// itself.
    private lazy var gate = GestureGate { [unowned self] g in
        !(controller.tool == .browse && overlay.takesFormClick(at: g.location(in: overlay)))
    }

    private func routeThroughGate(_ g: NSGestureRecognizer) {
        guard let d = g.delegate as? NSObject, d !== gate else { return }
        gate.original = d
        g.delegate = gate
    }

    override func addGestureRecognizer(_ g: NSGestureRecognizer) {
        super.addGestureRecognizer(g)
        routeThroughGate(g)
        g.isEnabled = controller.tool == .browse && !overlay.cropMode
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if subview !== overlay, overlay.superview === self {
            overlay.removeFromSuperview()
            addSubview(overlay)
        }
    }

    /// The clip view whose scrolling the overlay follows.
    private weak var observedClip: NSClipView?

    /// Redraws the overlay whenever the page scrolls. PDFView builds its
    /// scroll view lazily (there may be none until it has a document), so
    /// this is called again whenever the view or its document changes.
    private func observeScrolling() {
        guard let clip = scrollView?.contentView, clip !== observedClip else { return }
        let nc = NotificationCenter.default
        if let old = observedClip { nc.removeObserver(self, name: NSView.boundsDidChangeNotification, object: old) }
        clip.postsBoundsChangedNotifications = true
        nc.addObserver(self, selector: #selector(viewChanged(_:)), name: NSView.boundsDidChangeNotification, object: clip)
        observedClip = clip
    }

    override var document: PDFDocument? {
        didSet { observeScrolling() }
    }

    override func layout() {
        super.layout()
        observeScrolling()
    }

    @objc private func viewChanged(_ n: Notification) {
        observeScrolling()
        overlay.viewDidScrollOrZoom()
        if n.name == .PDFViewPageChanged, let p = currentPage, let d = document {
            controller.currentPageIndex = d.index(for: p)
        }
    }

    var scrollView: NSScrollView? {
        documentView?.enclosingScrollView ?? subviews.lazy.compactMap { $0 as? NSScrollView }.first
    }

    var scrollPosition: CGPoint {
        get { scrollView?.contentView.bounds.origin ?? .zero }
        set {
            guard let sv = scrollView else { return }
            layoutDocumentView()
            sv.contentView.scroll(to: newValue)
            sv.reflectScrolledClipView(sv.contentView)
        }
    }

    func toolChanged() {
        overlay.toolChanged()
        updateGestureRecognizers()
        clearSelection()
        if controller.tool == .browse {
            window?.makeFirstResponder(self)
        } else {
            window?.makeFirstResponder(overlay)
        }
    }

    /// Gesture recognizers on a view's ancestors see mouse events before the
    /// view itself, and can hold them back or keep them. PDFView has its own
    /// click, press and pan recognizers (form filling, text selection) that
    /// would take the overlay's clicks, so they're on only in Read & Fill.
    func updateGestureRecognizers() {
        let passive = controller.tool == .browse && !overlay.cropMode
        for g in gestureRecognizers { g.isEnabled = passive }
    }

    // Page coordinates <-> overlay coordinates.
    func overlayRect(_ r: CGRect, on page: PDFPage) -> CGRect {
        overlay.convert(convert(r, from: page), from: self)
    }
    func overlayPoint(_ p: CGPoint, on page: PDFPage) -> CGPoint {
        overlay.convert(convert(p, from: page), from: self)
    }
    func pagePoint(_ overlayPoint: CGPoint, on page: PDFPage) -> CGPoint {
        convert(convert(overlayPoint, from: overlay), to: page)
    }
    func page(atOverlayPoint p: CGPoint) -> PDFPage? {
        page(for: convert(p, from: overlay), nearest: true)
    }
}

/// A gesture recogniser delegate that can refuse to let a recogniser begin,
/// and otherwise passes everything to the recogniser's original delegate.
final class GestureGate: NSObject, NSGestureRecognizerDelegate {
    weak var original: NSObject?
    private let allow: (NSGestureRecognizer) -> Bool

    init(allow: @escaping (NSGestureRecognizer) -> Bool) {
        self.allow = allow
    }

    func gestureRecognizerShouldBegin(_ g: NSGestureRecognizer) -> Bool {
        guard allow(g) else { return false }
        guard let o = original, o.responds(to: #selector(gestureRecognizerShouldBegin(_:))) else { return true }
        return (o as AnyObject).gestureRecognizerShouldBegin?(g) ?? true
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { original }
}
