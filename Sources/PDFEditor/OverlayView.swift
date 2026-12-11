import AppKit
import PDFKit
import PDFCore

/// A handle on one side or corner of a box, named in page space so that it
/// still works on rotated pages. -1 / 0 / 1 = min / middle / max.
struct BoxHandle: Equatable {
    var x: Int
    var y: Int
    static let all: [BoxHandle] = [(-1, -1), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0)].map { BoxHandle(x: $0.0, y: $0.1) }

    func point(in r: CGRect) -> CGPoint {
        CGPoint(x: x < 0 ? r.minX : (x > 0 ? r.maxX : r.midX), y: y < 0 ? r.minY : (y > 0 ? r.maxY : r.midY))
    }

    /// The box after dragging this handle to `p`.
    func resize(_ r: CGRect, to p: CGPoint, minSize: CGFloat = 4) -> CGRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        if x < 0 { minX = min(p.x, maxX - minSize) }
        if x > 0 { maxX = max(p.x, minX + minSize) }
        if y < 0 { minY = min(p.y, maxY - minSize) }
        if y > 0 { maxY = max(p.y, minY + minSize) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

private enum Drag {
    case none
    case moveAnnotation(PDFAnnotation, startBounds: CGRect, start: CGPoint)
    case resizeAnnotation(PDFAnnotation, BoxHandle, startBounds: CGRect, current: CGRect)
    case lineEnd(PDFAnnotation, isStart: Bool, old: (CGRect, CGPoint, CGPoint))
    case create(Tool, PDFPage, start: CGPoint, current: CGPoint)
    case ink(PDFPage, [CGPoint])
    case markup(Tool, PDFPage, start: CGPoint)
    case contentLine(PDFPage, TextLine, start: CGPoint, current: CGPoint, viewStart: CGPoint, dragged: Bool)
    case contentImage(PDFPage, ImageItem, BoxHandle?, start: CGPoint, current: CGRect, dragged: Bool)
    case contentEmpty(PDFPage, start: CGPoint, viewStart: CGPoint)
    case crop(PDFPage, start: CGPoint, current: CGPoint)
    case areaMarquee(PDFPage, start: CGPoint, current: CGPoint)
    case areaMove(AreaSelection, start: CGPoint, current: CGPoint, snapshot: CGImage?)
    case areaResize(AreaSelection, BoxHandle, current: CGRect)
    case rotate(RotateTarget, centre: CGPoint, start: CGFloat, base: CGFloat, delta: CGFloat)
    case resizeTurned(TurnedTextBox, BoxHandle, startBox: CGRect, current: CGRect)
}

/// Something with a rotation handle: page text, a page image or a text box.
private enum RotateTarget {
    case line(PDFPage, TextLine)
    case image(PDFPage, ImageItem)
    case annotation(PDFAnnotation)

    var page: PDFPage? {
        switch self {
        case .line(let p, _), .image(let p, _): return p
        case .annotation(let a): return a.page
        }
    }
    /// Corners in page space: bottom-left, bottom-right, top-right, top-left.
    var corners: [CGPoint] {
        switch self {
        case .line(_, let l): return l.quad
        case .image(_, let i): return i.quad
        case .annotation(let a): return a.drawnCorners
        }
    }
    /// The point it turns about (the engine turns text and images about the
    /// middle of their bounds).
    var centre: CGPoint {
        switch self {
        case .line(_, let l): return CGPoint(x: l.bounds.midX, y: l.bounds.midY)
        case .image(_, let i): return CGPoint(x: i.bounds.midX, y: i.bounds.midY)
        case .annotation(let a): return CGPoint(x: a.bounds.midX, y: a.bounds.midY)
        }
    }
    /// Current angle, degrees anticlockwise in page space.
    var angle: CGFloat {
        switch self {
        case .line(_, let l): return CGFloat(l.angle)
        case .image(_, let i): return CGFloat(i.angle)
        case .annotation(let a): return a.canTurnField ? CGFloat(a.fieldTurn) : a.turn
        }
    }
    /// Fields turn only in quarter turns.
    var quarterTurns: Bool {
        if case .annotation(let a) = self { return a.canTurnField }
        return false
    }
}

private final class InlineEditor {
    enum Kind {
        case line(TextLine)
        /// A block of page text, rewritten and wrapped as a whole.
        case paragraph(TextParagraph)
        case newText(CGPoint)
        case freeText(PDFAnnotation)
        /// Filling in a turned text field.
        case field(PDFAnnotation)
    }
    let kind: Kind
    let page: PDFPage
    let field: NSTextField
    /// Where new text's baseline starts, in page space.
    var origin: CGPoint {
        if case .newText(let p) = kind { return p }
        return .zero
    }
    /// The box being edited, in page space. A text box grows downward as
    /// lines are added.
    var pageRect: CGRect
    var pageFontSize: CGFloat
    var baseFont: NSFont
    /// Whether Return starts a new line rather than finishing.
    var takesLineBreaks: Bool {
        switch kind {
        case .freeText, .paragraph: return true
        case .field(let a): return a.isMultiline
        default: return false
        }
    }
    init(kind: Kind, page: PDFPage, field: NSTextField, pageRect: CGRect, pageFontSize: CGFloat, baseFont: NSFont) {
        self.kind = kind; self.page = page; self.field = field; self.pageRect = pageRect
        self.pageFontSize = pageFontSize; self.baseFont = baseFont
    }
}

/// Draws selection and tool feedback over the PDF and turns mouse and
/// keyboard input into edits.
final class OverlayView: NSView, NSTextFieldDelegate, NSMenuItemValidation {
    unowned let controller: EditorController
    weak var pdfView: EditorPDFView!
    private var drag: Drag = .none
    private var hoverLine: Int?
    /// The block the hovered line belongs to, outlined so it's clear a
    /// click edits all of it.
    private var hoverBlock: CGRect?
    private var hoverImage: Int?
    private var hoverPage: PDFPage?
    private var inline: InlineEditor?
    /// Set by "Crop to Selection": the next drag picks the crop box. While
    /// it is on, a banner says what to do and the page under the pointer is
    /// outlined.
    var cropMode = false {
        didSet {
            guard oldValue != cropMode else { return }
            cropHoverPage = nil
            pdfView?.updateGestureRecognizers()
            if !cropMode, case .crop = drag { drag = .none }
            window?.invalidateCursorRects(for: self)
            if cropMode, let window {
                // Outline the page under the pointer straight away.
                let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
                if bounds.contains(p) { cropHoverPage = pdfView?.page(atOverlayPoint: p) }
                NSCursor.crosshair.set()
            }
            needsDisplay = true
        }
    }
    private var cropHoverPage: PDFPage?
    static var clipboard: PDFAnnotation?

    private let handleSize: CGFloat = 8

    init(controller: EditorController) {
        self.controller = controller
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Plumbing

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The overlay covers the whole PDF view, scroll bars included;
        // clicks on a scroll bar are the scroll bar's.
        if isOverScroller(convert(point, from: superview)) { return nil }
        if controller.tool == .browse && !cropMode {
            // PDFKit fills in forms itself, except turned text fields, which
            // it would edit upright.
            if inline != nil, let v = super.hitTest(point), v !== self { return v }
            return takesFormClick(at: convert(point, from: superview)) ? self : nil
        }
        return super.hitTest(point)
    }

    /// Whether an overlay point is on one of the PDF view's scroll bars.
    private func isOverScroller(_ p: CGPoint) -> Bool {
        guard let sv = pdfView?.scrollView else { return false }
        for case let s? in [sv.horizontalScroller, sv.verticalScroller] where !s.isHidden {
            if s.convert(s.bounds, to: self).contains(p) { return true }
        }
        return false
    }

    /// In the Read tool, whether a click at this overlay point is the
    /// overlay's (a turned text field, or the field filling one in) rather
    /// than PDFKit's.
    func takesFormClick(at p: CGPoint) -> Bool {
        if let ed = inline, ed.field.frame.insetBy(dx: -2, dy: -2).contains(p) { return true }
        return turnedField(at: p) != nil
    }

    /// A turned text field that can be filled in, under an overlay point.
    private func turnedField(at p: CGPoint) -> (PDFAnnotation, PDFPage)? {
        guard let page = pdfView.page(atOverlayPoint: p) else { return nil }
        let pp = pdfView.pagePoint(p, on: page)
        guard let a = page.annotations.reversed().first(where: {
            $0.canTurnField && $0.fieldTurn != 0 && !$0.isReadOnly && $0.shouldDisplay && $0.bounds.contains(pp)
        }) else { return nil }
        return (a, page)
    }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) { pdfView.scrollView?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { pdfView.magnify(with: event) }
    override func smartMagnify(with event: NSEvent) { pdfView.smartMagnify(with: event) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
    }

    func toolChanged() {
        commitInlineEditor()
        drag = .none
        cropMode = false
        hoverLine = nil; hoverImage = nil; hoverBlock = nil
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    func viewDidScrollOrZoom() {
        layoutInlineEditor()
        needsDisplay = true
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch controller.tool {
        case .browse, .select, .tabOrder: cursor = .arrow
        case .selectArea: cursor = .crosshair
        case .editContent, .highlight, .underline, .strikeout: cursor = .iBeam
        default: cursor = .crosshair
        }
        addCursorRect(bounds, cursor: cropMode ? .crosshair : cursor)
    }

    // MARK: Hit testing

    private func handleRects(for rect: CGRect, on page: PDFPage) -> [(BoxHandle, CGRect)] {
        BoxHandle.all.map { h in
            let p = pdfView.overlayPoint(h.point(in: rect), on: page)
            return (h, CGRect(x: p.x - handleSize / 2, y: p.y - handleSize / 2, width: handleSize, height: handleSize))
        }
    }

    private func handle(at p: CGPoint, for rect: CGRect, on page: PDFPage) -> BoxHandle? {
        handleRects(for: rect, on: page).first { $0.1.insetBy(dx: -3, dy: -3).contains(p) }?.0
    }

    private func canResize(_ a: PDFAnnotation) -> Bool {
        !a.isTextMarkup && !a.isLine && a.type != "Text" && a.type != "Popup"
    }

    private func annotation(at pp: CGPoint, on page: PDFPage) -> PDFAnnotation? {
        let tol = 4 / max(pdfView.scaleFactor, 0.1)
        for a in page.annotations.reversed() where a.type != "Popup" && a.shouldDisplay {
            if a.isLine {
                let (s, e) = a.absoluteLinePoints
                if distance(pp, toSegment: s, e) < tol + a.borderWidth { return a }
            } else if a.turn != 0 {
                if TurnGeometry.contains(a.drawnCorners, pp) { return a }
            } else if a.bounds.insetBy(dx: -tol, dy: -tol).contains(pp) {
                return a
            }
        }
        return nil
    }

    private func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        // Ignore stray events that land outside this view (synthetic events
        // sent to a background window can do this).
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if inline != nil { commitInlineEditor() }
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        guard let page = pdfView.page(atOverlayPoint: p) else { return }
        let pp = pdfView.pagePoint(p, on: page)
        if cropMode {
            drag = .crop(page, start: pp, current: pp)
            return
        }
        if let target = rotateTarget, let tp = target.page {
            let knob = rotationKnob(for: target.corners, on: tp).knob
            if hypot(knob.x - p.x, knob.y - p.y) < handleSize + 2 {
                let c = target.centre
                let q = pdfView.pagePoint(p, on: tp)
                drag = .rotate(target, centre: c, start: Self.degrees(from: c, to: q), base: target.angle, delta: 0)
                return
            }
        }

        switch controller.tool {
        case .browse:
            if let (a, fp) = turnedField(at: p) { beginEditing(.field(a), on: fp) }
        case .tabOrder:
            // Click fields in order; Option-click to carry on after a field.
            if let a = page.annotations.reversed().first(where: { $0.isWidget && $0.bounds.insetBy(dx: -2, dy: -2).contains(pp) }) {
                if event.modifierFlags.contains(.option) {
                    controller.continueTabOrder(after: a, on: page)
                } else {
                    controller.placeNextInTabOrder(a, on: page)
                }
            }
            drag = .none
        case .select:
            if let a = controller.selectedAnnotation, let ap = a.page {
                if a.isLine {
                    let (s, e) = a.absoluteLinePoints
                    for (isStart, pt) in [(true, s), (false, e)] {
                        let vp = pdfView.overlayPoint(pt, on: ap)
                        if hypot(vp.x - p.x, vp.y - p.y) < handleSize {
                            drag = .lineEnd(a, isStart: isStart, old: (a.bounds, a.startPoint, a.endPoint))
                            return
                        }
                    }
                } else if let t = a as? TurnedTextBox, t.turn != 0 {
                    if let h = turnedHandle(at: p, for: t, on: ap) {
                        drag = .resizeTurned(t, h, startBox: t.unturnedBox, current: t.unturnedBox)
                        return
                    }
                } else if canResize(a), let h = handle(at: p, for: a.bounds, on: ap) {
                    drag = .resizeAnnotation(a, h, startBounds: a.bounds, current: a.bounds)
                    return
                }
            }
            if let a = annotation(at: pp, on: page) {
                controller.selectedAnnotation = a
                if event.clickCount == 2, a.type == "FreeText" {
                    beginEditing(.freeText(a), on: page)
                    return
                }
                drag = .moveAnnotation(a, startBounds: a.bounds, start: pp)
            } else {
                controller.selectedAnnotation = nil
                drag = .none
            }
        case .editContent:
            // A click in the grey area around the page still finds the nearest page;
            // don't select or start new text off the page.
            guard page.bounds(for: .cropBox).contains(pp) else {
                controller.contentSelection = nil
                drag = .none
                return
            }
            contentMouseDown(page: page, pp: pp, viewPoint: p)
        case .selectArea:
            if let sel = controller.areaSelection {
                if let h = handle(at: p, for: sel.rect, on: sel.page) {
                    drag = .areaResize(sel, h, current: sel.rect)
                    return
                }
                let sp = pdfView.pagePoint(p, on: sel.page)
                if sel.rect.contains(sp) {
                    let scale = pdfView.scaleFactor * (window?.backingScaleFactor ?? 2)
                    drag = .areaMove(sel, start: sp, current: sp, snapshot: AreaSnapshot.image(of: sel.page, rect: sel.rect, scale: scale))
                    NSCursor.closedHand.set()
                    return
                }
            }
            controller.areaSelection = nil
            let crop = page.bounds(for: .cropBox)
            drag = .areaMarquee(page, start: Self.clamp(pp, to: crop), current: Self.clamp(pp, to: crop))
        case .ink:
            drag = .ink(page, [pp])
        case .highlight, .underline, .strikeout:
            drag = .markup(controller.tool, page, start: pp)
        case .note:
            let a = AnnotationFactory.note(at: pp)
            controller.add(a, to: page, actionName: "Add Note")
            controller.tool = .select
            controller.selectedAnnotation = a
        default:
            drag = .create(controller.tool, page, start: pp, current: pp)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        autoscroll(with: event)
        switch drag {
        case .none:
            break
        case .moveAnnotation(let a, let startBounds, let start):
            guard let page = a.page else { return }
            let pp = pdfView.pagePoint(p, on: page)
            a.bounds = startBounds.offsetBy(dx: pp.x - start.x, dy: pp.y - start.y)
            pdfView.annotationsChanged(on: page)
        case .resizeAnnotation(let a, let h, let startBounds, _):
            guard let page = a.page else { return }
            let r = h.resize(startBounds, to: pdfView.pagePoint(p, on: page))
            drag = .resizeAnnotation(a, h, startBounds: startBounds, current: r)
            if !a.isInk {
                a.discardStoredAppearance()
                a.bounds = r
                pdfView.annotationsChanged(on: page)
            }
        case .lineEnd(let a, let isStart, _):
            guard let page = a.page else { return }
            let pp = pdfView.pagePoint(p, on: page)
            let (s, e) = a.absoluteLinePoints
            a.setAbsoluteLinePoints(isStart ? pp : s, isStart ? e : pp)
            pdfView.annotationsChanged(on: page)
        case .create(let t, let page, let start, _):
            drag = .create(t, page, start: start, current: pdfView.pagePoint(p, on: page))
        case .ink(let page, var pts):
            pts.append(pdfView.pagePoint(p, on: page))
            drag = .ink(page, pts)
        case .markup(_, let page, let start):
            let pp = pdfView.pagePoint(p, on: page)
            pdfView.setCurrentSelection(page.selection(from: start, to: pp), animate: false)
        case .contentLine(let page, let line, let start, _, let viewStart, var dragged):
            if hypot(p.x - viewStart.x, p.y - viewStart.y) > 3 { dragged = true }
            drag = .contentLine(page, line, start: start, current: pdfView.pagePoint(p, on: page), viewStart: viewStart, dragged: dragged)
        case .contentImage(let page, let img, let h, let start, _, _):
            let pp = pdfView.pagePoint(p, on: page)
            let r: CGRect
            if let h {
                var nr = h.resize(img.bounds, to: pp)
                if h.x != 0 && h.y != 0 && (!event.modifierFlags.contains(.shift) || Self.isTurned(img)) {
                    // Corner handles keep the aspect ratio unless Shift is held.
                    let ar = img.bounds.width / max(img.bounds.height, 0.01)
                    let w = max(nr.width, nr.height * ar)
                    let anchor = BoxHandle(x: -h.x, y: -h.y).point(in: img.bounds)
                    nr = CGRect(x: h.x > 0 ? anchor.x : anchor.x - w, y: h.y > 0 ? anchor.y : anchor.y - w / ar, width: w, height: w / ar)
                }
                r = nr
            } else {
                r = img.bounds.offsetBy(dx: pp.x - start.x, dy: pp.y - start.y)
            }
            drag = .contentImage(page, img, h, start: start, current: r, dragged: true)
        case .contentEmpty:
            break
        case .crop(let page, let start, _):
            drag = .crop(page, start: start, current: pdfView.pagePoint(p, on: page))
        case .areaMarquee(let page, let start, _):
            drag = .areaMarquee(page, start: start, current: Self.clamp(pdfView.pagePoint(p, on: page), to: page.bounds(for: .cropBox)))
        case .areaMove(let sel, let start, _, let snap):
            var q = pdfView.pagePoint(p, on: sel.page)
            if event.modifierFlags.contains(.shift) {
                // Keep to one direction.
                if abs(q.x - start.x) > abs(q.y - start.y) { q.y = start.y } else { q.x = start.x }
            }
            drag = .areaMove(sel, start: start, current: q, snapshot: snap)
        case .areaResize(let sel, let h, _):
            let r = h.resize(sel.rect, to: pdfView.pagePoint(p, on: sel.page), minSize: 2)
            drag = .areaResize(sel, h, current: r.intersection(sel.page.bounds(for: .cropBox)))
        case .rotate(let target, let c, let start, let base, _):
            guard let page = target.page else { break }
            var delta = TurnGeometry.normalised(Self.degrees(from: c, to: pdfView.pagePoint(p, on: page)) - start)
            if target.quarterTurns {
                delta = (delta / 90).rounded() * 90
            } else if event.modifierFlags.contains(.shift) {
                delta = TurnGeometry.normalised(((base + delta) / 15).rounded() * 15 - base)
            }
            drag = .rotate(target, centre: c, start: start, base: base, delta: delta)
        case .resizeTurned(let t, let h, let startBox, _):
            guard let page = t.page else { break }
            let c0 = CGPoint(x: startBox.midX, y: startBox.midY)
            let local = TurnGeometry.rotate(pdfView.pagePoint(p, on: page), about: c0, by: -t.turn)
            let nr = h.resize(startBox, to: local, minSize: 8)
            let centre = TurnGeometry.rotate(CGPoint(x: nr.midX, y: nr.midY), about: c0, by: t.turn)
            let box = CGRect(x: centre.x - nr.width / 2, y: centre.y - nr.height / 2, width: nr.width, height: nr.height)
            t.setGeometry(box: box, angle: t.turn)
            pdfView.annotationsChanged(on: page)
            drag = .resizeTurned(t, h, startBox: startBox, current: box)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let current = drag
        drag = .none
        defer { needsDisplay = true }
        switch current {
        case .none:
            break
        case .moveAnnotation(let a, let startBounds, _):
            controller.setBounds(a, from: startBounds, to: a.bounds, actionName: "Move")
        case .resizeAnnotation(let a, _, let startBounds, let r):
            if a.isInk {
                if r != startBounds { controller.replace(a, with: AnnotationFactory.scaledInk(a, to: r), actionName: "Resize") }
            } else {
                controller.setBounds(a, from: startBounds, to: a.bounds, actionName: "Resize")
            }
        case .lineEnd(let a, _, let old):
            let new = (a.bounds, a.startPoint, a.endPoint)
            controller.setLineGeometry(a, from: old, to: new)
        case .create(let tool, let page, let start, let end):
            create(tool, on: page, from: start, to: end)
        case .ink(let page, let pts):
            if let a = AnnotationFactory.ink(points: pts, controller: controller) {
                controller.add(a, to: page, actionName: "Draw")
            }
        case .markup(let tool, let page, _):
            if let sel = pdfView.currentSelection,
               let a = AnnotationFactory.markup(tool, selection: sel, page: page, controller: controller) {
                controller.add(a, to: page, actionName: tool.title)
            }
            pdfView.clearSelection()
        case .contentLine(let page, let line, let start, let end, _, let dragged):
            if dragged {
                let off = CGSize(width: end.x - start.x, height: end.y - start.y)
                controller.applyTextEdit(TextEdit(offset: off), to: line, on: page, actionName: "Move Text")
            } else if line.notEditableReason == nil {
                beginEditing(editKind(for: line, on: page), on: page, clickAt: start)
            } else {
                controller.presentError(line.notEditableReason!)
            }
        case .contentImage(let page, let img, _, _, let r, let dragged):
            if dragged, r != img.bounds {
                if let newPage = controller.editContent(of: page, actionName: "Move Image", { try $0.transform(img, to: r) }),
                   let ep = controller.editablePage(for: newPage),
                   let moved = ep.images.first(where: { abs($0.bounds.minX - r.minX) < 0.5 && abs($0.bounds.minY - r.minY) < 0.5 }) {
                    controller.contentSelection = .image(newPage, moved)
                }
            }
        case .contentEmpty(let page, let start, let viewStart):
            if hypot(p.x - viewStart.x, p.y - viewStart.y) < 3 {
                let down = PageGeometry.pageVector(CGVector(dx: 0, dy: -controller.newTextSize * 0.35), on: page)
                beginEditing(.newText(CGPoint(x: start.x + down.dx, y: start.y + down.dy)), on: page)
            }
        case .crop(let page, let start, let end):
            cropMode = false
            let r = CGRect.spanning(start, end).intersection(page.bounds(for: .mediaBox))
            if r.width > 10, r.height > 10 { controller.setCrop(page, to: r) }
        case .areaMarquee(let page, let start, let end):
            let r = CGRect.spanning(start, end)
            let scale = pdfView.scaleFactor
            if r.width * scale > 3, r.height * scale > 3 {
                controller.areaSelection = AreaSelection(page: page, rect: r)
            }
        case .areaMove(let sel, let start, let end, _):
            let d = CGVector(dx: end.x - start.x, dy: end.y - start.y)
            if hypot(d.dx, d.dy) * pdfView.scaleFactor > 1 { controller.moveArea(by: d) }
            window?.invalidateCursorRects(for: self)
        case .areaResize(let sel, _, let r):
            if r.width > 0.5, r.height > 0.5 { controller.areaSelection = AreaSelection(page: sel.page, rect: r) }
        case .rotate(let target, _, _, _, let delta):
            guard abs(delta) > 0.05 else { break }
            switch target {
            case .line(let page, let line): controller.rotateLine(line, on: page, by: Double(delta))
            case .image(let page, let img): controller.rotateImage(img, on: page, by: Double(delta))
            case .annotation(let a) where a.canTurnField: controller.turnField(a, by: Int(delta))
            case .annotation(let a): controller.turnTextBox(a, to: a.turn + delta)
            }
        case .resizeTurned(let t, _, let startBox, let box):
            t.setGeometry(box: startBox, angle: t.turn)
            controller.setTurnedGeometry(t, box: box, angle: t.turn, actionName: "Resize")
        }
    }

    // MARK: Rotation and area helpers

    /// What the rotation handle turns: the selected text box, or the selected
    /// page text or image.
    private var rotateTarget: RotateTarget? {
        guard inline == nil else { return nil }
        switch controller.tool {
        case .select:
            if let a = controller.selectedAnnotation, a.canTurn || a.canTurnField, a.page != nil { return .annotation(a) }
        case .editContent:
            switch controller.contentSelection {
            case .line(let page, let line)? where line.notEditableReason == nil: return .line(page, line)
            case .image(let page, let img)?: return .image(page, img)
            default: break
            }
        default: break
        }
        return nil
    }

    /// Where the rotation handle sits: a knob on a short stalk above the
    /// middle of the item's top edge, in overlay coordinates.
    private func rotationKnob(for corners: [CGPoint], on page: PDFPage) -> (stalk: CGPoint, knob: CGPoint) {
        let q = corners.map { pdfView.overlayPoint($0, on: page) }
        let top = CGPoint(x: (q[2].x + q[3].x) / 2, y: (q[2].y + q[3].y) / 2)
        let bottom = CGPoint(x: (q[0].x + q[1].x) / 2, y: (q[0].y + q[1].y) / 2)
        var dx = top.x - bottom.x, dy = top.y - bottom.y
        let len = hypot(dx, dy)
        if len < 0.5 { dx = 0; dy = 1 } else { dx /= len; dy /= len }
        return (top, CGPoint(x: top.x + dx * 22, y: top.y + dy * 22))
    }

    private static func degrees(from c: CGPoint, to p: CGPoint) -> CGFloat {
        atan2(p.y - c.y, p.x - c.x) * 180 / .pi
    }

    private static func clamp(_ p: CGPoint, to r: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
    }

    /// An image turned by something other than a quarter turn, whose side
    /// handles would skew it.
    private static func isTurned(_ img: ImageItem) -> Bool {
        let a = img.angle.truncatingRemainder(dividingBy: 90)
        return abs(a) > 0.5 && abs(a) < 89.5
    }

    private func turnedHandlePoints(for t: PDFAnnotation, on page: PDFPage) -> [(BoxHandle, CGPoint)] {
        let box = t.unturnedBox
        let c = CGPoint(x: box.midX, y: box.midY)
        return BoxHandle.all.map { h in (h, pdfView.overlayPoint(TurnGeometry.rotate(h.point(in: box), about: c, by: t.turn), on: page)) }
    }

    private func turnedHandle(at p: CGPoint, for t: PDFAnnotation, on page: PDFPage) -> BoxHandle? {
        turnedHandlePoints(for: t, on: page).first { hypot($0.1.x - p.x, $0.1.y - p.y) < handleSize / 2 + 3 }?.0
    }

    /// Page space to overlay coordinates for `page`.
    private func pageToOverlay(_ page: PDFPage) -> CGAffineTransform {
        let o = pdfView.overlayPoint(.zero, on: page)
        let x = pdfView.overlayPoint(CGPoint(x: 100, y: 0), on: page)
        let y = pdfView.overlayPoint(CGPoint(x: 0, y: 100), on: page)
        return CGAffineTransform(a: (x.x - o.x) / 100, b: (x.y - o.y) / 100, c: (y.x - o.x) / 100, d: (y.y - o.y) / 100, tx: o.x, ty: o.y)
    }

    /// Where pasted content goes: next to the selected area, or the middle of
    /// what is visible of the current page.
    private func pasteTarget() -> (PDFPage, CGPoint)? {
        if let sel = controller.areaSelection {
            let v = PageGeometry.pageVector(CGVector(dx: 12, dy: -12), on: sel.page)
            return (sel.page, CGPoint(x: sel.rect.midX + v.dx, y: sel.rect.midY + v.dy))
        }
        guard let page = pdfView.currentPage else { return nil }
        let crop = page.bounds(for: .cropBox)
        return (page, Self.clamp(pdfView.pagePoint(CGPoint(x: bounds.midX, y: bounds.midY), on: page), to: crop))
    }

    private func create(_ tool: Tool, on page: PDFPage, from start: CGPoint, to end: CGPoint) {
        let clickOnly = hypot(end.x - start.x, end.y - start.y) * pdfView.scaleFactor < 4
        if tool == .line || tool == .arrow {
            let e = clickOnly ? CGPoint(x: start.x + 100, y: start.y) : end
            let a = AnnotationFactory.line(from: start, to: e, arrow: tool == .arrow, controller: controller)
            controller.add(a, to: page, actionName: tool.title)
            controller.tool = .select
            controller.selectedAnnotation = a
            return
        }
        var rect: CGRect
        if clickOnly {
            let s = tool.defaultSize
            rect = CGRect(x: start.x, y: start.y - s.height, width: s.width, height: s.height)
            if tool == .checkbox || tool == .radio { rect = rect.offsetBy(dx: -s.width / 2, dy: s.height / 2) }
        } else {
            rect = CGRect.spanning(start, end)
        }
        guard let a = AnnotationFactory.make(tool, in: rect, controller: controller) else { return }
        controller.add(a, to: page, actionName: "Add \(tool.title)")
        controller.tool = .select
        controller.selectedAnnotation = a
        if tool == .textBox { beginEditing(.freeText(a), on: page) }
    }

    private func contentMouseDown(page: PDFPage, pp: CGPoint, viewPoint p: CGPoint) {
        guard let ep = controller.editablePage(for: page) else {
            controller.presentError("This page's content couldn't be read.")
            return
        }
        if case .image(let sp, let img)? = controller.contentSelection, sp === page,
           let h = handle(at: p, for: img.bounds, on: page), !Self.isTurned(img) || (h.x != 0 && h.y != 0) {
            drag = .contentImage(page, img, h, start: pp, current: img.bounds, dragged: false)
            return
        }
        let tol = 2 / max(pdfView.scaleFactor, 0.1)
        if let line = ep.lines.last(where: { $0.bounds.insetBy(dx: -tol, dy: -tol).contains(pp) }) {
            controller.contentSelection = .line(page, line)
            drag = .contentLine(page, line, start: pp, current: pp, viewStart: p, dragged: false)
        } else if let img = ep.images.last(where: { $0.bounds.contains(pp) }) {
            controller.contentSelection = .image(page, img)
            drag = .contentImage(page, img, nil, start: pp, current: img.bounds, dragged: false)
        } else {
            controller.contentSelection = nil
            drag = .contentEmpty(page, start: pp, viewStart: p)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if isOverScroller(p) {
            if hoverLine != nil || hoverImage != nil {
                hoverLine = nil; hoverImage = nil; hoverBlock = nil
                needsDisplay = true
            }
            NSCursor.arrow.set()
            return
        }
        if cropMode {
            let page = pdfView.page(atOverlayPoint: p)
            if page !== cropHoverPage {
                cropHoverPage = page
                needsDisplay = true
            }
            NSCursor.crosshair.set()
            return
        }
        if controller.tool == .tabOrder {
            var hovered: ObjectIdentifier?
            if let pg = pdfView.page(atOverlayPoint: p) {
                let pp = pdfView.pagePoint(p, on: pg)
                if let a = pg.annotations.reversed().first(where: { $0.isWidget && $0.bounds.insetBy(dx: -2, dy: -2).contains(pp) }) {
                    hovered = controller.tabStops(on: pg).first(where: { $0.widgets.contains(a) })?.id
                }
            }
            controller.tabOrderHover = hovered
            (hovered == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
            return
        }
        if controller.tool == .selectArea {
            if let sel = controller.areaSelection, sel.rect.contains(pdfView.pagePoint(p, on: sel.page)) {
                NSCursor.openHand.set()
            } else {
                NSCursor.crosshair.set()
            }
            return
        }
        guard controller.tool == .editContent else { return }
        var line: Int? = nil, image: Int? = nil
        var page: PDFPage? = nil
        if let pg = pdfView.page(atOverlayPoint: p), let ep = controller.editablePage(for: pg) {
            let pp = pdfView.pagePoint(p, on: pg)
            page = pg
            line = ep.lines.last(where: { $0.bounds.contains(pp) })?.id
            if line == nil { image = ep.images.last(where: { $0.bounds.contains(pp) })?.id }
        }
        if line != hoverLine || image != hoverImage || page !== hoverPage {
            hoverLine = line; hoverImage = image; hoverPage = page
            hoverBlock = nil
            if let page, let id = line, let l = controller.editablePage(for: page)?.lines.first(where: { $0.id == id }),
               case .paragraph(let para) = editKind(for: l, on: page) {
                hoverBlock = para.bounds
            }
            needsDisplay = true
        }
        if image != nil { NSCursor.openHand.set() } else { NSCursor.iBeam.set() }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isOverScroller(convert(event.locationInWindow, from: nil)) { NSCursor.arrow.set(); return }
        if cropMode || controller.tool == .selectArea { NSCursor.crosshair.set() }
        else if controller.tool == .editContent { NSCursor.iBeam.set() } else { super.cursorUpdate(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        if controller.tool == .selectArea {
            if controller.areaSelection != nil {
                m.addItem(withTitle: "Cut", action: #selector(cut(_:)), keyEquivalent: "")
                m.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
                m.addItem(withTitle: "Delete", action: #selector(delete(_:)), keyEquivalent: "")
            }
            if controller.canPasteContent { m.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "") }
            return m.items.isEmpty ? nil : m
        }
        if controller.selectedAnnotation != nil || controller.contentSelection != nil {
            m.addItem(withTitle: "Delete", action: #selector(delete(_:)), keyEquivalent: "")
        }
        if controller.selectedAnnotation != nil {
            m.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
            m.addItem(withTitle: "Duplicate", action: #selector(duplicateSelection(_:)), keyEquivalent: "")
        }
        if OverlayView.clipboard != nil {
            m.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        }
        return m.items.isEmpty ? nil : m
    }

    // MARK: Keyboard and edit commands

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 51, 117: deleteSelection()
        case 123: nudge(dx: -step, dy: 0)
        case 124: nudge(dx: step, dy: 0)
        case 125: nudge(dx: 0, dy: -step)
        case 126: nudge(dx: 0, dy: step)
        case 53:
            controller.selectedAnnotation = nil
            controller.contentSelection = nil
            controller.areaSelection = nil
            cropMode = false
        case 36:
            if case .line(let page, let line)? = controller.contentSelection {
                beginEditing(editKind(for: line, on: page), on: page)
            } else if let a = controller.selectedAnnotation, a.type == "FreeText", let page = a.page {
                beginEditing(.freeText(a), on: page)
            }
        default: super.keyDown(with: event)
        }
    }

    /// Moves the selection by (dx, dy) as shown on screen.
    private func nudge(dx shownDX: CGFloat, dy shownDY: CGFloat) {
        let page = controller.selectedAnnotation?.page ?? controller.contentSelection?.page
        let v = page.map { PageGeometry.pageVector(CGVector(dx: shownDX, dy: shownDY), on: $0) } ?? CGVector(dx: shownDX, dy: shownDY)
        let dx = v.dx, dy = v.dy
        if controller.tool == .selectArea {
            if let sel = controller.areaSelection {
                let w = PageGeometry.pageVector(CGVector(dx: shownDX, dy: shownDY), on: sel.page)
                controller.moveArea(by: w)
            }
            return
        }
        if let a = controller.selectedAnnotation {
            controller.setBounds(a, from: a.bounds, to: a.bounds.offsetBy(dx: dx, dy: dy), actionName: "Move")
        } else if let sel = controller.contentSelection {
            switch sel {
            case .line(let page, let line):
                controller.applyTextEdit(TextEdit(offset: CGSize(width: dx, height: dy)), to: line, on: page, actionName: "Move Text")
            case .image(let page, let img):
                let r = img.bounds.offsetBy(dx: dx, dy: dy)
                if let np = controller.editContent(of: page, actionName: "Move Image", { try $0.transform(img, to: r) }),
                   let moved = controller.editablePage(for: np)?.images.first(where: { abs($0.bounds.minX - r.minX) < 0.5 }) {
                    controller.contentSelection = .image(np, moved)
                }
            }
        }
    }

    func deleteSelection() {
        if controller.tool == .selectArea {
            if controller.areaSelection != nil { controller.eraseArea() } else { NSSound.beep() }
            return
        }
        if let a = controller.selectedAnnotation {
            controller.remove(a)
        } else if controller.contentSelection != nil {
            controller.deleteContentSelection()
        } else {
            NSSound.beep()
        }
    }

    @objc func delete(_ sender: Any?) { deleteSelection() }

    @objc func copy(_ sender: Any?) {
        if controller.tool == .selectArea {
            controller.copyArea()
            return
        }
        if let a = controller.selectedAnnotation {
            OverlayView.clipboard = a is TurnedTextBox ? TurnedTextBox(copying: a, box: a.unturnedBox, angle: a.turn) : a.copy() as? PDFAnnotation
        }
        else if case .line(_, let line)? = controller.contentSelection {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line.text, forType: .string)
        }
    }

    @objc func cut(_ sender: Any?) {
        if controller.tool == .selectArea {
            controller.cutArea()
            return
        }
        copy(sender)
        deleteSelection()
    }

    @objc func paste(_ sender: Any?) {
        // Page content (a PDF or an image from any app) in the content tools;
        // annotations elsewhere.
        if controller.tool == .selectArea || controller.tool == .editContent || OverlayView.clipboard == nil {
            if controller.canPasteContent, let (page, centre) = pasteTarget() {
                controller.pasteContent(on: page, at: centre)
                return
            }
        }
        guard let src = OverlayView.clipboard, let page = controller.selectedAnnotation?.page ?? pdfView.currentPage else { return }
        pasteCopy(of: src, on: page)
    }

    @objc func duplicateSelection(_ sender: Any?) {
        guard let a = controller.selectedAnnotation, let page = a.page else { return }
        pasteCopy(of: a, on: page)
    }

    private func pasteCopy(of src: PDFAnnotation, on page: PDFPage) {
        if src.turn != 0 {
            let n = TurnedTextBox(copying: src, box: src.unturnedBox.offsetBy(dx: 12, dy: -12), angle: src.turn)
            controller.add(n, to: page, actionName: "Paste")
            controller.selectedAnnotation = n
            OverlayView.clipboard = TurnedTextBox(copying: n, box: n.unturnedBox, angle: n.turn)
            return
        }
        guard let n = src.copy() as? PDFAnnotation else { return }
        n.bounds = src.bounds.offsetBy(dx: 12, dy: -12)
        if n.isWidget, n.widgetControlType != .radioButtonControl, let name = n.fieldName {
            n.fieldName = controller.uniqueFieldName(name.trimmingCharacters(in: .decimalDigits.union(.whitespaces)))
        }
        controller.add(n, to: page, actionName: "Paste")
        controller.selectedAnnotation = n
        OverlayView.clipboard = n.copy() as? PDFAnnotation
    }

    override func selectAll(_ sender: Any?) {}

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(delete(_:)), #selector(cut(_:)), #selector(copy(_:)):
            if controller.tool == .selectArea { return controller.areaSelection != nil }
            return controller.selectedAnnotation != nil || controller.contentSelection != nil
        case #selector(paste(_:)):
            if controller.tool == .selectArea || controller.tool == .editContent { return controller.canPasteContent || OverlayView.clipboard != nil }
            return OverlayView.clipboard != nil || controller.canPasteContent
        case #selector(selectAll(_:)):
            return false
        default:
            return true
        }
    }

    // MARK: Inline text editing

    /// Editing a line of page text edits the block it's part of, when the
    /// page is upright and the text level; otherwise just the line.
    private func editKind(for line: TextLine, on page: PDFPage) -> InlineEditor.Kind {
        guard page.rotation % 360 == 0, abs(line.angle) < 0.5, line.notEditableReason == nil,
              let ep = controller.editablePage(for: page) else { return .line(line) }
        let p = ep.paragraph(around: line)
        return p.isBlock || p.wrapWidth.isFinite ? .paragraph(p) : .line(line)
    }

    private func beginEditing(_ kind: InlineEditor.Kind, on page: PDFPage, clickAt: CGPoint? = nil) {
        commitInlineEditor()
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.white
        field.focusRingType = .none
        field.textColor = .black
        field.delegate = self
        field.cell?.wraps = false
        field.cell?.isScrollable = true

        let pageRect: CGRect
        let size: CGFloat
        let font: NSFont
        switch kind {
        case .line(let line):
            field.stringValue = line.text
            size = CGFloat(line.visualFontSize)
            font = FontMatcher.ctFont(forPDFName: line.font.baseFont, flags: line.font.flags, size: 12) as NSFont
            let c = line.color
            field.textColor = NSColor(calibratedRed: c.r, green: c.g, blue: c.b, alpha: 1)
            pageRect = line.bounds
        case .paragraph(let p):
            field.stringValue = p.text
            size = CGFloat(p.visualFontSize)
            font = FontMatcher.ctFont(forPDFName: p.first.font.baseFont, flags: p.first.font.flags, size: 12) as NSFont
            let c = p.first.color
            field.textColor = NSColor(calibratedRed: c.r, green: c.g, blue: c.b, alpha: 1)
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.usesSingleLineMode = false
            // The field's text sits about 3 pt in from its edges.
            let b = p.bounds
            let left = p.first.baselineStart.x + CGFloat(p.lineStart)
            let width = p.wrapWidth.isFinite ? CGFloat(p.wrapWidth) : b.maxX - left
            pageRect = CGRect(x: left - 3, y: b.minY - 2, width: width + 6, height: b.height + 4)
        case .newText(let pt):
            field.stringValue = ""
            size = CGFloat(controller.newTextSize)
            font = NSFont(name: controller.newTextFontName, size: 12) ?? .systemFont(ofSize: 12)
            field.textColor = controller.newTextColor
            field.placeholderString = "Type text"
            pageRect = CGRect(x: pt.x, y: pt.y - size * 0.3, width: size * 8, height: size * 1.3)
        case .freeText(let a):
            field.stringValue = a.contents ?? ""
            size = a.font?.pointSize ?? 12
            font = a.font ?? .systemFont(ofSize: 12)
            field.textColor = a.fontColor ?? .black
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.usesSingleLineMode = false
            field.alignment = a.alignment
            field.backgroundColor = Self.editingBackground(for: a)
            pageRect = a.bounds
        case .field(let a):
            field.stringValue = a.widgetStringValue ?? ""
            let box = a.unturnedFieldBox
            // A size of 0 means "fit the field".
            let given = a.font?.pointSize ?? 0
            size = given > 0 ? given : min(12, max(6, box.height * 0.6))
            font = a.font ?? NSFont(name: "Helvetica", size: 12) ?? .systemFont(ofSize: 12)
            field.textColor = a.fontColor ?? .black
            field.alignment = a.alignment
            if a.isMultiline {
                field.cell?.wraps = true
                field.cell?.isScrollable = false
                field.usesSingleLineMode = false
            }
            pageRect = a.bounds
        }
        let ed = InlineEditor(kind: kind, page: page, field: field, pageRect: pageRect, pageFontSize: size, baseFont: font)
        inline = ed
        addSubview(field)
        layoutInlineEditor()
        window?.makeFirstResponder(field)
        if field.frameCenterRotation != 0 { (field.currentEditor() as? NSTextView)?.drawsBackground = false }
        // Line spacing and the like are set on the open editor's text.
        if case .freeText = kind { syncInlineEditor() }
        if let editor = field.currentEditor() {
            let count = (field.stringValue as NSString).length
            var loc = count
            if let click = clickAt, case .line(let line) = kind {
                // How far along the baseline the click was.
                let a = line.angle * .pi / 180
                let dir = CGVector(dx: cos(a), dy: sin(a))
                let b = line.bounds
                let length = abs(dir.dx) >= abs(dir.dy) ? b.width : b.height
                let along = (click.x - line.baselineStart.x) * dir.dx + (click.y - line.baselineStart.y) * dir.dy
                let frac = length > 0 ? along / length : 1
                loc = max(0, min(count, Int((frac * CGFloat(count)).rounded())))
            }
            if let click = clickAt, case .paragraph = kind, let tv = editor as? NSTextView {
                let p = tv.convert(pdfView.overlayPoint(click, on: page), from: self)
                loc = max(0, min(count, tv.characterIndexForInsertion(at: p)))
            }
            editor.selectedRange = NSRange(location: loc, length: 0)
        }
        needsDisplay = true
    }

    private func layoutInlineEditor() {
        guard let ed = inline, pdfView != nil else { return }
        let scale = pdfView.scaleFactor
        let font = NSFont(descriptor: ed.baseFont.fontDescriptor, size: max(4, ed.pageFontSize * scale)) ?? ed.baseFont
        if ed.field.font != font { ed.field.font = font }
        let r = pdfView.overlayRect(ed.pageRect, on: ed.page)
        var turned: (box: CGRect, angle: CGFloat)?
        switch ed.kind {
        case .freeText(let a) where a.turn != 0: turned = (a.unturnedBox, a.turn)
        case .field(let a): turned = (a.unturnedFieldBox, CGFloat(a.fieldTurn))
        default: break
        }
        if case .paragraph(let p) = ed.kind {
            let needed = fittedHeight(ed)
            if needed > ed.pageRect.height + 0.5 {
                ed.pageRect = CGRect(x: ed.pageRect.minX, y: ed.pageRect.maxY - needed, width: ed.pageRect.width, height: needed)
            }
            ed.field.frameCenterRotation = 0
            ed.field.frame = pdfView.overlayRect(ed.pageRect, on: ed.page)
            // Space the lines as the page does.
            if let tv = ed.field.currentEditor() as? NSTextView, let storage = tv.textStorage {
                let para = NSMutableParagraphStyle()
                para.minimumLineHeight = CGFloat(p.leading) * scale
                para.maximumLineHeight = CGFloat(p.leading) * scale
                if (storage.length == 0 ? tv.typingAttributes[.paragraphStyle] : storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil)) as? NSParagraphStyle != para {
                    storage.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: storage.length))
                    tv.defaultParagraphStyle = para
                    tv.typingAttributes[.paragraphStyle] = para
                }
            }
            return
        }
        if case .freeText = ed.kind, turned == nil {
            // Grow the box to fit the text, keeping its top edge.
            let needed = fittedHeight(ed)
            if needed > ed.pageRect.height + 0.5 {
                ed.pageRect = CGRect(x: ed.pageRect.minX, y: ed.pageRect.maxY - needed, width: ed.pageRect.width, height: needed)
            }
            ed.field.frameCenterRotation = 0
            ed.field.frame = pdfView.overlayRect(ed.pageRect, on: ed.page)
            return
        }
        if let (box, turn) = turned {
            // Lay the field over the box as turned on screen.
            ed.field.frameCenterRotation = 0
            let c = pdfView.overlayPoint(CGPoint(x: box.midX, y: box.midY), on: ed.page)
            let w = box.width * scale, h = box.height * scale
            ed.field.frame = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
            // AppKit doesn't clip a turned field's editor to the field, so its
            // background would run on past the box.
            ed.field.wantsLayer = true
            ed.field.layer?.masksToBounds = true
            (ed.field.currentEditor() as? NSTextView)?.drawsBackground = false
            ed.field.frameCenterRotation = CGFloat(PageGeometry.shownAngle(Double(turn), on: ed.page))
            return
        }
        // Lay the field along the text as it appears on screen: `angle` is
        // the baseline's direction on screen, `start` the middle of the text's
        // height where it begins, and `length` how long the text is now.
        let angle: Double
        let start: CGPoint
        let length: CGFloat
        let up = CGFloat(ed.pageFontSize * 0.35) * scale
        switch ed.kind {
        case .line(let line):
            angle = PageGeometry.shownAngle(line.angle, on: ed.page)
            let a = angle * .pi / 180
            let dir = CGVector(dx: cos(a), dy: sin(a))
            length = abs(dir.dx) >= abs(dir.dy) ? r.width : r.height
            start = CGPoint(x: r.midX - dir.dx * length / 2, y: r.midY - dir.dy * length / 2)
        default:
            // New text reads upright on screen and starts at the click.
            angle = 0
            length = r.width
            let base = pdfView.overlayPoint(ed.origin, on: ed.page)
            start = CGPoint(x: base.x, y: base.y + up)
        }
        let a = angle * .pi / 180
        let dir = CGVector(dx: cos(a), dy: sin(a))
        let textWidth = (ed.field.stringValue as NSString).size(withAttributes: [.font: font]).width + font.pointSize
        let w = max(length + 6, textWidth, 40)
        let h = ceil(font.ascender - font.descender + 4)
        // The field starts 3 pt before the text; place its centre accordingly.
        let centre = CGPoint(x: start.x + dir.dx * (w / 2 - 3), y: start.y + dir.dy * (w / 2 - 3))
        ed.field.frameCenterRotation = 0
        ed.field.frame = CGRect(x: centre.x - w / 2, y: centre.y - h / 2, width: w, height: h).integral
        ed.field.frameCenterRotation = CGFloat(angle)
    }

    func controlTextDidChange(_ obj: Notification) {
        layoutInlineEditor()
        // A new line starts with the editor's defaults; keep every line in
        // the box's alignment.
        guard let ed = inline, let editor = ed.field.currentEditor() as? NSTextView, let storage = editor.textStorage else { return }
        let alignment: NSTextAlignment
        switch ed.kind {
        case .freeText(let a), .field(let a): alignment = a.alignment
        default: return
        }
        let spacing: CGFloat
        if case .freeText(let a) = ed.kind { spacing = a.lineSpacing } else { spacing = 0 }
        var mixed = false
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { v, _, stop in
            let p = v as? NSParagraphStyle
            if p?.alignment ?? .natural != alignment || (p?.lineHeightMultiple ?? 0) != spacing { mixed = true; stop.pointee = true }
        }
        guard mixed else { return }
        let para = NSMutableParagraphStyle()
        para.alignment = alignment
        para.lineHeightMultiple = spacing
        storage.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: storage.length))
        editor.defaultParagraphStyle = para
        editor.typingAttributes[.paragraphStyle] = para
    }

    /// The height, in page space, a text box needs for the text being typed.
    private func fittedHeight(_ ed: InlineEditor) -> CGFloat {
        let font = NSFont(descriptor: ed.baseFont.fontDescriptor, size: ed.pageFontSize) ?? ed.baseFont
        var text = ed.field.stringValue
        // An empty last line still takes room.
        if text.isEmpty || text.hasSuffix("\n") { text += " " }
        var attrs: [NSAttributedString.Key: Any] = [.font: font]
        let para = NSMutableParagraphStyle()
        switch ed.kind {
        case .paragraph(let p):
            para.minimumLineHeight = CGFloat(p.leading)
            para.maximumLineHeight = CGFloat(p.leading)
        case .freeText(let a):
            para.lineHeightMultiple = a.lineSpacing
        default: break
        }
        attrs[.paragraphStyle] = para
        let r = (text as NSString).boundingRect(
            with: CGSize(width: max(10, ed.pageRect.width - 6), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs)
        return ceil(r.height) + 6
    }

    /// What a text box being edited sits on: its own background, or white
    /// when it has none, so the text drawn underneath doesn't show through.
    static func editingBackground(for a: PDFAnnotation) -> NSColor {
        guard a.hasBackground, let c = a.color.usingColorSpace(.sRGB), c.alphaComponent > 0.05 else {
            return NSColor.white.withAlphaComponent(0.95)
        }
        return NSColor.white.blended(withFraction: c.alphaComponent, of: c.withAlphaComponent(1)) ?? .white
    }

    /// Brings the editor on the page in line with the annotation it edits,
    /// after a change in the inspector (alignment, colour, font, size).
    func syncInlineEditor() {
        guard let ed = inline else { return }
        let a: PDFAnnotation
        switch ed.kind {
        case .freeText(let x): a = x
        case .field(let x): a = x
        default: return
        }
        if let f = a.font, f.pointSize > 0 {
            ed.baseFont = f
            ed.pageFontSize = f.pointSize
        }
        if case .freeText = ed.kind, ed.field.frameCenterRotation == 0 {
            ed.pageRect = CGRect(x: a.bounds.minX, y: ed.pageRect.maxY - ed.pageRect.height, width: a.bounds.width, height: ed.pageRect.height)
        }
        layoutInlineEditor()
        let colour = a.fontColor ?? .black
        // Setting a field's alignment or colours while it's being edited
        // ends the editing, so restyle the open editor's text instead.
        guard let editor = ed.field.currentEditor() as? NSTextView, let storage = editor.textStorage else {
            ed.field.alignment = a.alignment
            ed.field.textColor = colour
            if case .freeText = ed.kind { ed.field.backgroundColor = Self.editingBackground(for: a) }
            return
        }
        let para = NSMutableParagraphStyle()
        para.alignment = a.alignment
        if case .freeText = ed.kind { para.lineHeightMultiple = a.lineSpacing }
        var attrs: [NSAttributedString.Key: Any] = [.paragraphStyle: para, .foregroundColor: colour]
        if let font = ed.field.font { attrs[.font] = font }
        storage.addAttributes(attrs, range: NSRange(location: 0, length: storage.length))
        editor.defaultParagraphStyle = para
        editor.typingAttributes.merge(attrs) { $1 }
        if case .freeText = ed.kind, editor.drawsBackground { editor.backgroundColor = Self.editingBackground(for: a) }
        editor.needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) {
            // In a text box or multi-line field Return starts a new line, and
            // ⌘Return finishes.
            let command = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
            if let ed = inline, ed.takesLineBreaks, !command {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            commitInlineEditor()
            return true
        }
        if sel == Selector(("noop:")), let e = NSApp.currentEvent, e.type == .keyDown,
           e.keyCode == 36 || e.keyCode == 76, e.modifierFlags.contains(.command) {
            commitInlineEditor()
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            cancelInlineEditor()
            return true
        }
        return false
    }

    func commitInlineEditor() {
        // Views belong to the main thread; an editor ended from elsewhere
        // would stay on screen, cut off from what it was editing.
        guard Thread.isMainThread, let ed = inline else { return }
        inline = nil
        let text = ed.field.stringValue
        ed.field.delegate = nil
        ed.field.removeFromSuperview()
        window?.makeFirstResponder(self)
        switch ed.kind {
        case .line(let line):
            if text != line.text {
                controller.applyTextEdit(TextEdit(text: text), to: line, on: ed.page, actionName: "Edit Text")
            }
        case .paragraph(let p):
            if text != p.text {
                controller.applyParagraphEdit(text, to: p, on: ed.page)
            }
        case .newText(let pt):
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                controller.addText(text, at: pt, on: ed.page)
            }
        case .freeText(let a):
            if text != (a.contents ?? "") {
                controller.breakCoalescing()
                controller.set(a, \.contents, text, actionName: "Edit Text Box")
                controller.breakCoalescing()
            }
            // The box grew to fit the lines typed.
            if a.turn == 0, ed.pageRect.height > a.bounds.height + 0.5 {
                controller.setBounds(a, from: a.bounds, to: ed.pageRect, actionName: "Edit Text Box")
            }
        case .field(let a):
            var value = text
            if a.maximumLength > 0 { value = String(value.prefix(a.maximumLength)) }
            if value != (a.widgetStringValue ?? "") {
                controller.breakCoalescing()
                controller.set(a, \.widgetStringValue, value, actionName: "Fill In Field")
                controller.breakCoalescing()
            }
        }
        needsDisplay = true
    }

    func cancelInlineEditor() {
        guard let ed = inline else { return }
        inline = nil
        ed.field.delegate = nil
        ed.field.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    var isEditingInline: Bool { inline != nil }

    // MARK: Drop files

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedURLs(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedURLs(sender)
        let p = convert(sender.draggingLocation, from: nil)
        guard let page = pdfView.page(atOverlayPoint: p) else { return false }
        let pp = pdfView.pagePoint(p, on: page)
        for url in urls {
            if url.pathExtension.lowercased() == "pdf" {
                controller.insertPDF(at: url, after: controller.pdf.index(for: page))
            } else {
                controller.insertImage(from: url, on: page, center: pp)
            }
        }
        return true
    }

    private func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { u in
            let ext = u.pathExtension.lowercased()
            return ext == "pdf" || ["png", "jpg", "jpeg", "tif", "tiff", "gif", "heic", "bmp", "webp"].contains(ext)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let pdfView else { return }
        let accent = Theme.blue

        if controller.tool == .tabOrder {
            drawTabOrder(accent: accent)
        } else if controller.tool == .editContent && !cropMode {
            drawContentBoxes(accent: accent)
        } else if controller.tool == .selectArea && !cropMode {
            drawAreaSelection(accent: accent)
        } else if let a = controller.selectedAnnotation, let page = a.page {
            drawAnnotationSelection(a, on: page, accent: accent)
        }

        switch drag {
        case .create(let tool, let page, let start, let current):
            accent.setStroke()
            if tool == .line || tool == .arrow {
                let path = NSBezierPath()
                path.move(to: pdfView.overlayPoint(start, on: page))
                path.line(to: pdfView.overlayPoint(current, on: page))
                path.lineWidth = max(1, controller.lineWidth * pdfView.scaleFactor)
                controller.strokeColor.setStroke()
                path.stroke()
            } else {
                let r = pdfView.overlayRect(CGRect.spanning(start, current), on: page)
                let path = tool == .oval ? NSBezierPath(ovalIn: r) : NSBezierPath(rect: r)
                path.lineWidth = 1
                path.setLineDash([4, 3], count: 2, phase: 0)
                path.stroke()
            }
        case .ink(let page, let pts):
            guard let first = pts.first else { break }
            let path = NSBezierPath()
            path.move(to: pdfView.overlayPoint(first, on: page))
            for p in pts.dropFirst() { path.line(to: pdfView.overlayPoint(p, on: page)) }
            path.lineWidth = max(1, controller.lineWidth * pdfView.scaleFactor)
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            controller.strokeColor.setStroke()
            path.stroke()
        case .resizeAnnotation(let a, _, _, let r) where a.isInk:
            if let page = a.page {
                let path = NSBezierPath(rect: pdfView.overlayRect(r, on: page))
                path.setLineDash([4, 3], count: 2, phase: 0)
                accent.setStroke()
                path.stroke()
            }
        case .contentLine(let page, let line, let start, let current, _, true):
            let r = line.bounds.offsetBy(dx: current.x - start.x, dy: current.y - start.y)
            let path = NSBezierPath(rect: pdfView.overlayRect(r, on: page))
            path.lineWidth = 1.5
            path.setLineDash([4, 3], count: 2, phase: 0)
            accent.setStroke()
            path.stroke()
        case .rotate(let target, let c, _, let base, let delta):
            guard let page = target.page else { break }
            let pts = target.corners.map { pdfView.overlayPoint(TurnGeometry.rotate($0, about: c, by: delta), on: page) }
            let path = NSBezierPath()
            path.move(to: pts[0])
            for q in pts.dropFirst() { path.line(to: q) }
            path.close()
            path.lineWidth = 1.5
            path.setLineDash([4, 3], count: 2, phase: 0)
            accent.setStroke()
            path.stroke()
            let shownAngle = PageGeometry.shownAngle(Double(base + delta), on: page)
            let box = CGRect.enclosing(pts)
            drawTag(String(format: "%.0f°", shownAngle == -0 ? 0 : shownAngle), below: box)
        case .contentImage(let page, _, _, _, let r, true):
            let path = NSBezierPath(rect: pdfView.overlayRect(r, on: page))
            path.lineWidth = 1.5
            path.setLineDash([4, 3], count: 2, phase: 0)
            accent.setStroke()
            path.stroke()
        case .crop(let page, let start, let current):
            let r = pdfView.overlayRect(CGRect.spanning(start, current), on: page)
            NSColor.black.withAlphaComponent(0.25).setFill()
            let full = pdfView.overlayRect(page.bounds(for: .cropBox), on: page)
            let shade = NSBezierPath(rect: full)
            shade.append(NSBezierPath(rect: r).reversed)
            shade.fill()
            let path = NSBezierPath(rect: r)
            path.setLineDash([5, 3], count: 2, phase: 0)
            NSColor.white.setStroke()
            path.stroke()
            // Size of the area being kept, as the page is shown.
            let kept = PageGeometry.shown(CGRect.spanning(start, current).intersection(page.bounds(for: .mediaBox)), on: page)
            if kept.width > 0, kept.height > 0 {
                drawTag(String(format: "%.0f × %.0f pt", kept.width, kept.height), below: r)
            }
        default:
            if cropMode, let page = cropHoverPage {
                // Mark the page the drag would crop.
                let r = pdfView.overlayRect(page.bounds(for: .cropBox), on: page)
                accent.withAlphaComponent(0.08).setFill()
                r.fill()
                let path = NSBezierPath(rect: r.insetBy(dx: -1.5, dy: -1.5))
                path.lineWidth = 2
                path.setLineDash([6, 4], count: 2, phase: 0)
                accent.setStroke()
                path.stroke()
            }
        }

        if cropMode {
            drawBanner("Drag across a page to choose the area to keep. Press Esc to cancel.")
        }
    }

    /// Tab order mode: each field outlined with its number, and the path Tab
    /// takes from one to the next.
    private func drawTabOrder(accent: NSColor) {
        for page in pdfView.visiblePages {
            let stops = controller.tabStops(on: page)
            guard !stops.isEmpty else { continue }
            // The route, drawn first so badges sit on top of it.
            let centres = stops.map { s -> CGPoint in
                let r = pdfView.overlayRect(s.bounds, on: page)
                return CGPoint(x: r.midX, y: r.midY)
            }
            let route = NSBezierPath()
            route.lineWidth = 1.5
            route.setLineDash([5, 4], count: 2, phase: 0)
            for (i, c) in centres.enumerated() { i == 0 ? route.move(to: c) : route.line(to: c) }
            accent.withAlphaComponent(0.55).setStroke()
            route.stroke()
            for (a, b) in zip(centres, centres.dropFirst()) { drawArrowHead(from: a, to: b, colour: accent.withAlphaComponent(0.7)) }

            for (i, stop) in stops.enumerated() {
                let hovered = controller.tabOrderHover == stop.id
                for w in stop.widgets {
                    let r = pdfView.overlayRect(w.bounds, on: page)
                    accent.withAlphaComponent(hovered ? 0.28 : 0.1).setFill()
                    r.fill()
                    let outline = NSBezierPath(rect: r.insetBy(dx: -1, dy: -1))
                    outline.lineWidth = hovered ? 2.5 : 1.5
                    accent.setStroke()
                    outline.stroke()
                }
                // Number badge at the top-left of the first widget as shown.
                let r = pdfView.overlayRect(stop.first.bounds, on: page)
                drawTabBadge("\(i + 1)", at: CGPoint(x: r.minX, y: r.maxY), accent: accent, emphasised: hovered)
            }
        }
        if let page = pdfView.currentPage, !controller.tabStops(on: page).isEmpty {
            drawBanner("Click fields in the order Tab should visit them. Next click: \(controller.nextTabNumber(on: page)).  Option-click to carry on after a field.")
        }
    }

    private func drawTabBadge(_ text: String, at corner: CGPoint, accent: NSColor, emphasised: Bool) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let d = max(18, size.width + 8)
        let badge = CGRect(x: corner.x - d / 2, y: corner.y - d / 2, width: d, height: 18)
        (emphasised ? NSColor.systemOrange : accent).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 9, yRadius: 9).fill()
        NSColor.white.setStroke()
        let ring = NSBezierPath(roundedRect: badge, xRadius: 9, yRadius: 9)
        ring.lineWidth = 1.5
        ring.stroke()
        (text as NSString).draw(at: CGPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2), withAttributes: attrs)
    }

    private func drawArrowHead(from a: CGPoint, to b: CGPoint, colour: NSColor) {
        let len = hypot(b.x - a.x, b.y - a.y)
        guard len > 24 else { return }
        // Put the head at the middle of the segment, pointing along it.
        let ux = (b.x - a.x) / len, uy = (b.y - a.y) / len
        let tip = CGPoint(x: (a.x + b.x) / 2 + ux * 5, y: (a.y + b.y) / 2 + uy * 5)
        let head = NSBezierPath()
        head.move(to: tip)
        head.line(to: CGPoint(x: tip.x - ux * 9 - uy * 5, y: tip.y - uy * 9 + ux * 5))
        head.line(to: CGPoint(x: tip.x - ux * 9 + uy * 5, y: tip.y - uy * 9 - ux * 5))
        head.close()
        colour.setFill()
        head.fill()
    }

    /// A pill at the top of the visible area explaining the current mode.
    private func drawBanner(_ text: String) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        // The overlay doesn't scroll, so its bounds are the visible area
        // (visibleRect can run past them while the window lays out).
        let vis = bounds
        let pill = CGRect(x: vis.midX - size.width / 2 - 14, y: vis.maxY - size.height - 12 - 14,
                          width: size.width + 28, height: size.height + 12)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        (text as NSString).draw(at: CGPoint(x: pill.minX + 14, y: pill.minY + 6), withAttributes: attrs)
    }

    /// A small label just under `rect`, for live measurements.
    private func drawTag(_ text: String, below rect: CGRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        var tag = CGRect(x: rect.midX - size.width / 2 - 6, y: rect.minY - size.height - 10,
                         width: size.width + 12, height: size.height + 4)
        if tag.minY < bounds.minY { tag.origin.y = rect.minY + 6 }
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: tag, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(at: CGPoint(x: tag.minX + 6, y: tag.minY + 2), withAttributes: attrs)
    }

    private func drawAnnotationSelection(_ a: PDFAnnotation, on page: PDFPage, accent: NSColor) {
        if a.isLine {
            let (s, e) = a.absoluteLinePoints
            for pt in [s, e] {
                let vp = pdfView.overlayPoint(pt, on: page)
                drawHandle(CGRect(x: vp.x - handleSize / 2, y: vp.y - handleSize / 2, width: handleSize, height: handleSize), accent: accent, round: true)
            }
            return
        }
        if a.turn != 0 {
            let pts = a.drawnCorners.map { pdfView.overlayPoint($0, on: page) }
            let path = NSBezierPath()
            path.move(to: pts[0])
            for q in pts.dropFirst() { path.line(to: q) }
            path.close()
            path.lineWidth = 1.5
            accent.setStroke()
            path.stroke()
            for (_, q) in turnedHandlePoints(for: a, on: page) {
                drawHandle(CGRect(x: q.x - handleSize / 2, y: q.y - handleSize / 2, width: handleSize, height: handleSize), accent: accent, round: false)
            }
        } else {
            let r = pdfView.overlayRect(a.bounds, on: page)
            let path = NSBezierPath(rect: r.insetBy(dx: -1, dy: -1))
            path.lineWidth = 1.5
            accent.setStroke()
            path.stroke()
            if canResize(a) {
                for (_, hr) in handleRects(for: a.bounds, on: page) { drawHandle(hr, accent: accent, round: false) }
            }
        }
        if a.canTurn || a.canTurnField, inline == nil { drawRotationKnob(a.drawnCorners, on: page, accent: accent) }
    }

    private func drawRotationKnob(_ corners: [CGPoint], on page: PDFPage, accent: NSColor) {
        let (stalk, knob) = rotationKnob(for: corners, on: page)
        let line = NSBezierPath()
        line.move(to: stalk)
        line.line(to: knob)
        line.lineWidth = 1.5
        accent.setStroke()
        line.stroke()
        let r = CGRect(x: knob.x - 6, y: knob.y - 6, width: 12, height: 12)
        accent.setFill()
        NSBezierPath(ovalIn: r).fill()
        NSColor.white.setStroke()
        let ring = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
        ring.lineWidth = 1.5
        ring.stroke()
    }

    /// Select Area: the selection (or the one being dragged out), and while
    /// it is moved, the gap it leaves and the content following the pointer.
    private func drawAreaSelection(accent: NSColor) {
        var shown: (PDFPage, CGRect)? = controller.areaSelection.map { ($0.page, $0.rect) }
        var showHandles = true
        switch drag {
        case .areaMarquee(let page, let start, let current):
            shown = (page, CGRect.spanning(start, current))
            showHandles = false
        case .areaResize(let sel, _, let r):
            shown = (sel.page, r)
        case .areaMove(let sel, let start, let current, let snapshot):
            NSColor.white.setFill()
            pdfView.overlayRect(sel.rect, on: sel.page).fill()
            let moved = sel.rect.offsetBy(dx: current.x - start.x, dy: current.y - start.y)
            if let snapshot, let cg = NSGraphicsContext.current?.cgContext {
                cg.saveGState()
                cg.concatenate(pageToOverlay(sel.page))
                cg.draw(snapshot, in: moved)
                cg.restoreGState()
            }
            shown = (sel.page, moved)
            showHandles = false
        default:
            break
        }
        guard let (page, rect) = shown else {
            if pdfView.currentPage != nil {
                drawBanner("Drag across the page to select an area. Then drag it to move it, or use Cut, Copy and Delete.")
            }
            return
        }
        let r = pdfView.overlayRect(rect, on: page)
        let outline = NSBezierPath(rect: r)
        outline.lineWidth = 1
        NSColor.white.setStroke()
        outline.stroke()
        outline.setLineDash([5, 4], count: 2, phase: 0)
        NSColor.black.setStroke()
        outline.stroke()
        accent.withAlphaComponent(0.06).setFill()
        r.fill()
        if showHandles {
            for (_, hr) in handleRects(for: rect, on: page) { drawHandle(hr, accent: accent, round: false) }
        }
        let size = PageGeometry.shown(rect, on: page)
        drawTag(String(format: "%.0f × %.0f pt", size.width, size.height), below: r)
    }

    private func drawHandle(_ r: CGRect, accent: NSColor, round: Bool) {
        let p = round ? NSBezierPath(ovalIn: r) : NSBezierPath(rect: r)
        NSColor.white.setFill()
        p.fill()
        accent.setStroke()
        p.lineWidth = 1.5
        p.stroke()
    }

    private func drawContentBoxes(accent: NSColor) {
        let lineColor = Theme.blue.withAlphaComponent(0.28)
        let imageColor = NSColor.systemOrange.withAlphaComponent(0.45)
        for page in pdfView.visiblePages {
            guard let ep = controller.editablePage(for: page) else { continue }
            for line in ep.lines {
                let r = pdfView.overlayRect(line.bounds, on: page).insetBy(dx: -1, dy: -1)
                let hovered = page === hoverPage && line.id == hoverLine
                if hovered {
                    Theme.blue.withAlphaComponent(0.08).setFill()
                    r.fill()
                }
                (hovered ? Theme.blue.withAlphaComponent(0.7) : lineColor).setStroke()
                let p = NSBezierPath(rect: r)
                p.lineWidth = hovered ? 1 : 0.5
                p.stroke()
            }
            if page === hoverPage, let block = hoverBlock, inline == nil {
                let r = pdfView.overlayRect(block, on: page).insetBy(dx: -3, dy: -3)
                Theme.blue.withAlphaComponent(0.05).setFill()
                r.fill()
                Theme.blue.withAlphaComponent(0.6).setStroke()
                let p = NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2)
                p.lineWidth = 1
                p.setLineDash([4, 2], count: 2, phase: 0)
                p.stroke()
            }
            for img in ep.images {
                let r = pdfView.overlayRect(img.bounds, on: page)
                let hovered = page === hoverPage && img.id == hoverImage
                (hovered ? NSColor.systemOrange : imageColor).setStroke()
                let p = NSBezierPath(rect: r)
                p.lineWidth = hovered ? 1.5 : 0.75
                p.setLineDash([3, 2], count: 2, phase: 0)
                p.stroke()
            }
        }
        // While a line is being edited, hide the original under the editor.
        if let ed = inline, case .line(let line) = ed.kind {
            NSColor.white.setFill()
            pdfView.overlayRect(line.bounds, on: ed.page).insetBy(dx: -1, dy: -1).fill()
        }
        if let ed = inline, case .paragraph(let p) = ed.kind {
            NSColor.white.setFill()
            for l in p.lines { pdfView.overlayRect(l.bounds, on: ed.page).insetBy(dx: -1, dy: -1).fill() }
        }
        if let sel = controller.contentSelection, inline == nil {
            let corners: [CGPoint]
            let angle: Double
            switch sel {
            case .line(_, let l): corners = l.quad; angle = l.angle
            case .image(_, let i): corners = i.quad; angle = i.angle
            }
            let a = angle.truncatingRemainder(dividingBy: 90)
            let p: NSBezierPath
            if abs(a) > 0.5 && abs(a) < 89.5 {
                let pts = corners.map { pdfView.overlayPoint($0, on: sel.page) }
                p = NSBezierPath()
                p.move(to: pts[0])
                for q in pts.dropFirst() { p.line(to: q) }
                p.close()
            } else {
                p = NSBezierPath(rect: pdfView.overlayRect(sel.bounds, on: sel.page).insetBy(dx: -2, dy: -2))
            }
            p.lineWidth = 2
            accent.setStroke()
            p.stroke()
            if case .image(let page, let img) = sel {
                for (h, hr) in handleRects(for: img.bounds, on: page) where !Self.isTurned(img) || (h.x != 0 && h.y != 0) {
                    drawHandle(hr, accent: accent, round: false)
                }
            }
            if rotateTarget != nil { drawRotationKnob(corners, on: sel.page, accent: accent) }
        }
    }
}

extension EditorController {
    func setLineGeometry(_ a: PDFAnnotation, from old: (CGRect, CGPoint, CGPoint), to new: (CGRect, CGPoint, CGPoint)) {
        a.discardStoredAppearance()
        a.bounds = new.0; a.startPoint = new.1; a.endPoint = new.2
        undoManager?.registerUndo(withTarget: self) { $0.setLineGeometry(a, from: new, to: old) }
        undoManager?.setActionName("Move Line End")
        if let page = a.page { pdfView?.annotationsChanged(on: page) }
        changed()
    }

    func insertPDF(at url: URL, after index: Int) {
        if let other = PDFDocument(url: url) {
            let pages = (0..<other.pageCount).compactMap { other.page(at: $0)?.copy() as? PDFPage }
            insert(pages, at: index + 1, actionName: "Insert Pages")
        } else if let img = NSImage(contentsOf: url), let page = PDFPage(image: img) {
            insert([page], at: index + 1, actionName: "Insert Page")
        } else {
            presentError("\(url.lastPathComponent) couldn't be read.")
        }
    }
}
