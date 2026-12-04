import AppKit
import PDFKit

/// One stop in a page's tab order: a form field's widget, or all the buttons
/// of a radio group, which Tab visits as one stop.
struct TabStop: Identifiable {
    let widgets: [PDFAnnotation]
    var id: ObjectIdentifier { ObjectIdentifier(widgets[0]) }
    var first: PDFAnnotation { widgets[0] }
    var name: String { first.fieldName ?? first.kind }
    var bounds: CGRect { widgets.map(\.bounds).reduce(CGRect.null) { $0.union($1) } }
}

enum TabSort { case rows, columns }

extension EditorController {
    /// The order Tab visits the page's fields in, as viewers will see it.
    ///
    /// That is the page's annotation order, unless the file tells viewers to
    /// go by rows or columns and no custom order has been set here.
    func tabStops(on page: PDFPage) -> [TabStop] {
        var stops: [TabStop] = []
        var radioGroups: [String: Int] = [:]
        for a in page.annotations where a.isWidget {
            if a.widgetControlType == .radioButtonControl, let name = a.fieldName {
                if let i = radioGroups[name] {
                    stops[i] = TabStop(widgets: stops[i].widgets + [a])
                    continue
                }
                radioGroups[name] = stops.count
            }
            stops.append(TabStop(widgets: [a]))
        }
        switch fileTabSetting(for: page) {
        case "R": return sorted(stops, by: .rows, on: page)
        case "C": return sorted(stops, by: .columns, on: page)
        default: return stops
        }
    }

    /// The page's /Tabs value from the file, while it still applies.
    func fileTabSetting(for page: PDFPage) -> String? {
        let id = ObjectIdentifier(page)
        return document.customTabOrderPages.contains(id) ? nil : document.fileTabSettings[id]
    }

    /// Stores `stops` as the page's tab order and makes it the order viewers
    /// use. Undoable.
    func setTabOrder(_ stops: [TabStop], on page: PDFPage, actionName: String) {
        let id = ObjectIdentifier(page)
        let oldStops = tabStops(on: page)
        let wasCustom = document.customTabOrderPages.contains(id)
        applyWidgetOrder(stops.flatMap(\.widgets), on: page)
        document.customTabOrderPages.insert(id)
        undoManager?.registerUndo(withTarget: self) { c in
            c.setTabOrder(oldStops, on: page, actionName: actionName)
            if !wasCustom { c.document.customTabOrderPages.remove(id) }
        }
        undoManager?.setActionName(actionName)
        changed()
    }

    /// Re-adds the page's widgets in `order`. Other annotations stay put;
    /// widgets follow them in the page's annotation list.
    private func applyWidgetOrder(_ order: [PDFAnnotation], on page: PDFPage) {
        let widgets = page.annotations.filter(\.isWidget)
        guard widgets.map(ObjectIdentifier.init) != order.map(ObjectIdentifier.init) else { return }
        for a in widgets { page.removeAnnotation(a) }
        for a in order { page.addAnnotation(a) }
    }

    /// Moves list rows, as dragged in the inspector.
    func moveTabStops(from source: IndexSet, to destination: Int, on page: PDFPage) {
        var stops = tabStops(on: page)
        stops.move(fromOffsets: source, toOffset: destination)
        setTabOrder(stops, on: page, actionName: "Change Tab Order")
    }

    /// Click-to-sequence: gives the clicked field the next number.
    func placeNextInTabOrder(_ annotation: PDFAnnotation, on page: PDFPage) {
        var stops = tabStops(on: page)
        guard let i = stops.firstIndex(where: { $0.widgets.contains(annotation) }) else { return }
        let next = tabSequencePage == ObjectIdentifier(page) ? tabSequenceNext : 0
        let stop = stops.remove(at: i)
        let target = min(next, stops.count)
        stops.insert(stop, at: target)
        setTabOrder(stops, on: page, actionName: "Change Tab Order")
        tabSequencePage = ObjectIdentifier(page)
        tabSequenceNext = target + 1
    }

    /// Option-click: the next click goes straight after this field.
    func continueTabOrder(after annotation: PDFAnnotation, on page: PDFPage) {
        guard let i = tabStops(on: page).firstIndex(where: { $0.widgets.contains(annotation) }) else { return }
        tabSequencePage = ObjectIdentifier(page)
        tabSequenceNext = i + 1
        changed()
    }

    /// The number the next click will give, counting from 1.
    func nextTabNumber(on page: PDFPage) -> Int {
        let count = tabStops(on: page).count
        let next = tabSequencePage == ObjectIdentifier(page) ? tabSequenceNext : 0
        return min(next, max(count - 1, 0)) + 1
    }

    func restartTabSequence() {
        tabSequenceNext = 0
        changed()
    }

    func sortTabOrder(by sort: TabSort, on page: PDFPage) {
        setTabOrder(sorted(tabStops(on: page), by: sort, on: page), on: page,
                    actionName: sort == .rows ? "Tab Order by Rows" : "Tab Order by Columns")
        restartTabSequence()
    }

    /// Orders stops as the page is shown: rows top to bottom, each left to
    /// right; or columns left to right, each top to bottom. Fields that
    /// overlap a row's (or column's) first field by at least half their own
    /// height (or width) count as part of it.
    func sorted(_ stops: [TabStop], by sort: TabSort, on page: PDFPage) -> [TabStop] {
        let shown = stops.map { ($0, PageGeometry.shown($0.bounds, on: page)) }
        // Work in "across" (position along a row) and "down" (distance from the
        // top) so one routine does both orders.
        func across(_ r: CGRect) -> (CGFloat, CGFloat) { sort == .rows ? (r.minX, r.maxX) : (-r.maxY, -r.minY) }
        func down(_ r: CGRect) -> (CGFloat, CGFloat) { sort == .rows ? (-r.maxY, -r.minY) : (r.minX, r.maxX) }
        let byDown = shown.sorted { down($0.1).0 < down($1.1).0 }
        var lines: [[(TabStop, CGRect)]] = []
        var lineSpan: (CGFloat, CGFloat)?
        for item in byDown {
            let span = down(item.1)
            if let s = lineSpan {
                let overlap = min(s.1, span.1) - max(s.0, span.0)
                if overlap >= (span.1 - span.0) / 2 {
                    lines[lines.count - 1].append(item)
                    continue
                }
            }
            lines.append([item])
            lineSpan = span
        }
        return lines.flatMap { $0.sorted { across($0.1).0 < across($1.1).0 }.map(\.0) }
    }
}
