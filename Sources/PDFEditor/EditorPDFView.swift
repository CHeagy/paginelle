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
        backgroundColor = Theme.canvas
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
        watchZoomScrolls()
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
        sharpenAnnotationsSoon()
    }

    // Adding or changing an annotation gives it a new layer, made at one
    // pixel per point.
    override func annotationsChanged(on page: PDFPage) {
        super.annotationsChanged(on: page)
        sharpenAnnotationsSoon()
        overlay.syncInlineEditor()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        sharpenAnnotationsSoon()
    }

    @objc private func viewChanged(_ n: Notification) {
        observeScrolling()
        overlay.viewDidScrollOrZoom()
        sharpenAnnotationsSoon()
        if n.name == .PDFViewPageChanged, let p = currentPage, let d = document {
            controller.currentPageIndex = d.index(for: p)
        }
    }

    // MARK: ⌘-scroll zoom

    private var zoomScrollMonitor: Any?

    /// ⌘ with the scroll wheel (or a two-finger scroll) zooms about the
    /// pointer. Watched for the whole window, as in Read & Fill Forms the
    /// overlay steps aside and scrolls go straight to PDFKit's views.
    private func watchZoomScrolls() {
        if let m = zoomScrollMonitor { NSEvent.removeMonitor(m); zoomScrollMonitor = nil }
        guard window != nil else { return }
        zoomScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === window,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command),
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return event }
            zoom(by: event)
            return nil
        }
    }

    private func zoom(by event: NSEvent) {
        // Lines from a mouse wheel; points, many times a second, from a trackpad.
        let dy = event.scrollingDeltaY
        guard dy != 0, let doc = documentView, let sv = scrollView else { return }
        let step = event.hasPreciseScrollingDeltas ? 0.005 : 0.1
        let target = min(max(scaleFactor * exp(dy * step), minScaleFactor), maxScaleFactor)
        guard abs(target - scaleFactor) > 0.0001 else { return }

        // Keep the point of the page under the pointer where it is,
        // scrolling by however far PDFKit now shows it from the pointer.
        let p = convert(event.locationInWindow, from: nil)
        guard let page = page(for: p, nearest: true) else { return }
        let onPage = convert(p, to: page)
        autoScales = false
        scaleFactor = target
        layoutDocumentView()
        let clip = sv.contentView
        for _ in 0..<3 {
            let now = convert(onPage, from: page)
            let dx = now.x - p.x, dy = now.y - p.y
            if abs(dx) < 0.25 && abs(dy) < 0.25 { break }
            // On-screen points per point of the document view.
            let mag = clip.frame.width / max(clip.bounds.width, 1)
            let ySign: CGFloat = doc.isFlipped == isFlipped ? 1 : -1
            let origin = CGPoint(x: clip.bounds.minX + dx / mag, y: clip.bounds.minY + ySign * dy / mag)
            clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin)
            sv.reflectScrolledClipView(clip)
        }
    }

    // PDFKit draws annotations into layers of their own at one pixel per
    // point and stretches them with the page, so text in annotations is
    // soft on a Retina screen and blocky when zoomed in, while the page
    // itself is redrawn sharp. These set each annotation layer's resolution
    // to the pixels it covers on screen, and redraw it when that changes.

    private var sharpenPending = false

    /// Sharpens annotation layers once PDFKit has made any it needs (it
    /// makes them lazily, as pages come into view and annotations change,
    /// sometimes a moment later), so this looks again shortly after.
    func sharpenAnnotationsSoon() {
        guard !sharpenPending else { return }
        sharpenPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            sharpenPending = false
            sharpenAnnotationLayers()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.sharpenAnnotationLayers() }
    }

    private func sharpenAnnotationLayers() {
        guard let root = layer, let window else { return }
        let backing = window.backingScaleFactor
        // Keep a layer's bitmap to a sensible size however far in it is zoomed.
        let maxPixels: CGFloat = 4096
        func visit(_ l: CALayer) {
            if NSStringFromClass(type(of: l)).contains("AnnotationEffect"), l.bounds.width > 0, l.bounds.height > 0 {
                let onScreen = l.convert(l.bounds, to: root)
                var scale = max(onScreen.width / l.bounds.width, onScreen.height / l.bounds.height) * backing
                scale = min(scale, maxPixels / max(l.bounds.width, l.bounds.height))
                scale = max(scale, backing)
                // Redraw only on a real change, so scrolling doesn't redraw.
                if abs(scale - l.contentsScale) / l.contentsScale > 0.05 {
                    l.contentsScale = scale
                    l.setNeedsDisplay()
                }
            }
            l.sublayers?.forEach(visit)
        }
        visit(root)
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
