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
        if let clip = scrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(viewChanged(_:)),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
        }
        // Keep the overlay above PDFKit's own subviews.
        if subviews.last !== overlay {
            overlay.removeFromSuperview()
            addSubview(overlay)
        }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if subview !== overlay, overlay.superview === self {
            overlay.removeFromSuperview()
            addSubview(overlay)
        }
    }

    @objc private func viewChanged(_ n: Notification) {
        overlay.viewDidScrollOrZoom()
        if n.name == .PDFViewPageChanged, let p = currentPage, let d = document {
            controller.currentPageIndex = d.index(for: p)
        }
    }

    var scrollView: NSScrollView? {
        documentView?.enclosingScrollView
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
        clearSelection()
        if controller.tool == .browse {
            window?.makeFirstResponder(self)
        } else {
            window?.makeFirstResponder(overlay)
        }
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
