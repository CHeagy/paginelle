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

// MARK: - Apple's order

/// Field moves that make position order match a chosen tab order.
struct AppleAlignment {
    /// Each widget that moves, with its new bounds.
    let moves: [(PDFAnnotation, CGRect)]
    /// The largest distance any field moves, in points.
    var largestShift: CGFloat {
        moves.map { abs($0.1.minY - $0.0.bounds.minY) }.max() ?? 0
    }
}

extension EditorController {
    /// The order Preview and other apps built on PDFKit tab through the
    /// page's fields. They ignore the order saved in the file and go by
    /// position: highest bottom edge first, then left to right. A field a
    /// fraction of a point lower than its neighbours comes after them.
    func appleTabStops(on page: PDFPage) -> [TabStop] {
        appleOrder(of: tabStops(on: page)) { $0.bounds }
    }

    /// Sorts stops as PDFKit does, using `bounds` for each widget's place.
    private func appleOrder(of stops: [TabStop], bounds: (PDFAnnotation) -> CGRect) -> [TabStop] {
        var stopOf: [ObjectIdentifier: Int] = [:]
        for (i, s) in stops.enumerated() { for w in s.widgets { stopOf[ObjectIdentifier(w)] = i } }
        let widgets = stops.flatMap(\.widgets).sorted { a, b in
            let ra = bounds(a), rb = bounds(b)
            return ra.minY != rb.minY ? ra.minY > rb.minY : ra.minX < rb.minX
        }
        var seen = Set<Int>(), order: [TabStop] = []
        for w in widgets {
            guard let i = stopOf[ObjectIdentifier(w)], seen.insert(i).inserted else { continue }
            order.append(stops[i])
        }
        return order
    }

    /// The first place Apple's order leaves the page's tab order: the stop
    /// number where it differs, and the number of the stop it goes to
    /// instead. Nil when they agree.
    func appleMismatch(on page: PDFPage) -> (at: Int, goesTo: Int)? {
        let ours = tabStops(on: page), theirs = appleOrder(of: ours) { $0.bounds }
        guard let i = ours.indices.first(where: { ours[$0].id != theirs[$0].id }),
              let j = ours.firstIndex(where: { $0.id == theirs[i].id }) else { return nil }
        return (i + 1, j + 1)
    }

    /// Small vertical moves that make Apple's order match the page's tab
    /// order, or nil if moves can't do it (Apple's apps only go row by row,
    /// so an order that goes down columns can't be matched).
    ///
    /// Stops next to each other in the order that share a line (overlapping
    /// by at least half the smaller height) form a row. Each row's fields
    /// get the bottom edge most of them already have, so usually only the
    /// stragglers move. Where a row's order isn't left to right, each later
    /// field sits a tenth of a point lower than the one before.
    func appleAlignment(on page: PDFPage) -> AppleAlignment? {
        let stops = tabStops(on: page)
        guard stops.count > 1 else { return nil }
        var rows: [[TabStop]] = []
        for s in stops {
            if let anchor = rows.last?.first?.first.bounds {
                let r = s.first.bounds
                let overlap = min(anchor.maxY, r.maxY) - max(anchor.minY, r.minY)
                if overlap >= min(anchor.height, r.height) / 2 {
                    rows[rows.count - 1].append(s)
                    continue
                }
            }
            rows.append([s])
        }
        var newMinY: [ObjectIdentifier: CGFloat] = [:]   // per stop
        var floor = CGFloat.infinity
        for row in rows {
            // The bottom edge most of the row already has (first stop's on a tie).
            let edges = row.map { ($0.first.bounds.minY * 100).rounded() / 100 }
            let counts = Dictionary(edges.map { ($0, 1) }, uniquingKeysWith: +)
            var target = edges[0], best = 0
            for e in edges where counts[e]! > best { best = counts[e]!; target = e }
            let leftToRight = zip(row, row.dropFirst()).allSatisfy { $0.first.bounds.minX < $1.first.bounds.minX }
            for (j, s) in row.enumerated() {
                newMinY[s.id] = leftToRight ? target : target - CGFloat(j) * 0.1
            }
            let top = row.map { newMinY[$0.id]! }.max()!, bottom = row.map { newMinY[$0.id]! }.min()!
            guard top < floor else { return nil }   // rows must go down the page
            floor = bottom
        }
        var moved: [ObjectIdentifier: CGRect] = [:]
        var moves: [(PDFAnnotation, CGRect)] = []
        for s in stops {
            let dy = newMinY[s.id]! - s.first.bounds.minY
            guard abs(dy) > 0.001 else { continue }
            for w in s.widgets {
                let r = w.bounds.offsetBy(dx: 0, dy: dy)
                moved[ObjectIdentifier(w)] = r
                moves.append((w, r))
            }
        }
        guard !moves.isEmpty else { return nil }
        // Check the result really sorts into our order.
        let result = appleOrder(of: stops) { moved[ObjectIdentifier($0)] ?? $0.bounds }
        guard result.map(\.id) == stops.map(\.id) else { return nil }
        return AppleAlignment(moves: moves)
    }

    /// Applies `appleAlignment(on:)`. Undoable.
    func lineUpForApple(on page: PDFPage) {
        guard let plan = appleAlignment(on: page) else { return }
        moveWidgets(plan.moves, actionName: "Line Up for Preview")
    }

    private func moveWidgets(_ moves: [(PDFAnnotation, CGRect)], actionName: String) {
        let old = moves.map { ($0.0, $0.0.bounds) }
        for (w, r) in moves { w.bounds = r }
        undoManager?.registerUndo(withTarget: self) { c in c.moveWidgets(old, actionName: actionName) }
        undoManager?.setActionName(actionName)
        changed()
    }
}
