import AppKit
import PDFCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Creating the controller early makes it the shared one.
        _ = DocumentController()
        // Office's fonts stand in for the ones Office documents name; finding
        // them takes a moment, so do it now rather than at the first edit.
        DispatchQueue.global(qos: .utility).async { FontMatcher.registerOfficeFonts() }
        Theme.apply()
        _ = FieldRotation.install
        NSApp.mainMenu = MainMenu.build()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }

    /// AppKit calls this only when launching or reopening with nothing to open
    /// or restore: show the Open panel, like Preview, instead of a blank page.
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        NSDocumentController.shared.openDocument(nil)
        return true
    }

}

final class DocumentController: NSDocumentController {
    override func makeUntitledDocument(ofType typeName: String) throws -> NSDocument {
        PDFEditorDocument(blank: ())
    }
    override var defaultType: String? { "com.adobe.pdf" }
}

/// The menu bar, built in code. Items target the first responder, so the
/// active window's controller (or the document) handles them.
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(viewMenu()))
        main.addItem(submenu(toolsMenu()))
        main.addItem(submenu(pageMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        NSApp.windowsMenu = window
        let help = NSMenu(title: "Help")
        main.addItem(submenu(help))
        NSApp.helpMenu = help
        return main
    }

    private static func submenu(_ m: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: m.title, action: nil, keyEquivalent: "")
        item.submenu = m
        return item
    }

    private static func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.tag = tag
        return i
    }

    private static func appMenu() -> NSMenu {
        let m = NSMenu(title: "Paginelle")
        m.addItem(item("About Paginelle", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        m.addItem(.separator())
        let services = NSMenu(title: "Services")
        let s = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        s.submenu = services
        NSApp.servicesMenu = services
        m.addItem(s)
        m.addItem(.separator())
        m.addItem(item("Hide Paginelle", #selector(NSApplication.hide(_:)), "h"))
        m.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        m.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        m.addItem(.separator())
        m.addItem(item("Quit Paginelle", #selector(NSApplication.terminate(_:)), "q"))
        return m
    }

    private static func fileMenu() -> NSMenu {
        let m = NSMenu(title: "File")
        m.addItem(item("New Blank PDF", #selector(NSDocumentController.newDocument(_:)), "n"))
        m.addItem(item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"))
        let recent = NSMenu(title: "Open Recent")
        recent.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        let r = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        r.submenu = recent
        m.addItem(r)
        m.addItem(.separator())
        m.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w"))
        m.addItem(item("Save", #selector(NSDocument.save(_:)), "s"))
        m.addItem(item("Duplicate", #selector(NSDocument.duplicate(_:)), "s", [.command, .shift]))
        m.addItem(item("Rename…", #selector(NSDocument.rename(_:))))
        m.addItem(item("Move To…", #selector(NSDocument.move(_:))))
        m.addItem(item("Revert To…", #selector(NSDocument.revertToSaved(_:))))
        m.addItem(.separator())
        m.addItem(item("Export Flattened Copy…", #selector(EditorWindowController.exportFlattened(_:))))
        m.addItem(item("Export with Password…", #selector(EditorWindowController.exportWithPassword(_:))))
        m.addItem(item("Security…", #selector(EditorWindowController.showSecurity(_:))))
        m.addItem(.separator())
        m.addItem(item("Page Setup…", #selector(NSDocument.runPageLayout(_:)), "p", [.command, .shift]))
        m.addItem(item("Print…", #selector(EditorWindowController.printDocument(_:)), "p"))
        return m
    }

    private static func editMenu() -> NSMenu {
        let m = NSMenu(title: "Edit")
        m.addItem(item("Undo", Selector(("undo:")), "z"))
        m.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        m.addItem(.separator())
        m.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        m.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        m.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        m.addItem(item("Delete", #selector(NSText.delete(_:)), "\u{8}", []))
        m.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        m.addItem(.separator())
        m.addItem(item("Find and Replace…", #selector(EditorWindowController.showFindReplace(_:)), "f"))
        m.addItem(.separator())
        m.addItem(item("Insert Image…", #selector(EditorWindowController.insertImage(_:)), "i", [.command, .shift]))
        m.addItem(item("Document Properties…", #selector(EditorWindowController.showDocumentProperties(_:)), "i", [.command, .option]))
        return m
    }

    private static func viewMenu() -> NSMenu {
        let m = NSMenu(title: "View")
        m.addItem(item("Show Pages", #selector(EditorWindowController.toggleSidebar(_:)), "1", [.command, .option]))
        m.addItem(item("Show Inspector", #selector(EditorWindowController.toggleInspector(_:)), "2", [.command, .option]))
        m.addItem(.separator())
        m.addItem(item("Actual Size", #selector(EditorWindowController.zoomActual(_:)), "0"))
        m.addItem(item("Zoom to Fit", #selector(EditorWindowController.zoomFit(_:)), "9"))
        m.addItem(item("Zoom In", #selector(EditorWindowController.zoomIn(_:)), "+"))
        m.addItem(item("Zoom Out", #selector(EditorWindowController.zoomOut(_:)), "-"))
        m.addItem(.separator())
        m.addItem(item("Single Page", #selector(EditorWindowController.setDisplayMode(_:)), tag: 0))
        m.addItem(item("Single Page Continuous", #selector(EditorWindowController.setDisplayMode(_:)), tag: 1))
        m.addItem(item("Two Pages", #selector(EditorWindowController.setDisplayMode(_:)), tag: 2))
        m.addItem(item("Two Pages Continuous", #selector(EditorWindowController.setDisplayMode(_:)), tag: 3))
        m.addItem(.separator())
        let units = NSMenu(title: "Units")
        for u in LengthUnit.allCases {
            let i = NSMenuItem(title: u.name, action: #selector(UnitsMenu.choose(_:)), keyEquivalent: "")
            i.target = UnitsMenu.shared
            i.representedObject = u.rawValue
            units.addItem(i)
        }
        let unitsItem = NSMenuItem(title: "Units", action: nil, keyEquivalent: "")
        unitsItem.submenu = units
        m.addItem(unitsItem)
        m.addItem(.separator())
        let fs = item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        m.addItem(fs)
        return m
    }

    private static func toolsMenu() -> NSMenu {
        let m = NSMenu(title: "Tools")
        for (i, tool) in Tool.allCases.enumerated() {
            let key = i < 4 ? String(i + 1) : (tool == .tabOrder ? "t" : "")
            let it = item(tool.title, #selector(EditorWindowController.chooseTool(_:)), key, [.command, .control], tag: i)
            it.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil)
            m.addItem(it)
            if tool == .selectArea || tool == .link || tool == .button { m.addItem(.separator()) }
        }
        return m
    }

    private static func pageMenu() -> NSMenu {
        let m = NSMenu(title: "Page")
        m.addItem(item("Previous Page", #selector(EditorWindowController.previousPage(_:)), "\u{F72C}", []))
        m.addItem(item("Next Page", #selector(EditorWindowController.nextPage(_:)), "\u{F72D}", []))
        m.addItem(.separator())
        m.addItem(item("Rotate Left", #selector(EditorWindowController.rotateLeft(_:)), "l"))
        m.addItem(item("Rotate Right", #selector(EditorWindowController.rotateRight(_:)), "r"))
        m.addItem(.separator())
        m.addItem(item("Insert Blank Page", #selector(EditorWindowController.insertBlankPage(_:)), "n", [.command, .shift]))
        m.addItem(item("Insert Pages from File…", #selector(EditorWindowController.insertPagesFromFile(_:)), "o", [.command, .shift]))
        m.addItem(item("Duplicate Page", #selector(EditorWindowController.duplicatePages(_:)), "d"))
        m.addItem(item("Move Page Up", #selector(EditorWindowController.movePagesUp(_:)), "\u{F700}", [.command, .option]))
        m.addItem(item("Move Page Down", #selector(EditorWindowController.movePagesDown(_:)), "\u{F701}", [.command, .option]))
        m.addItem(item("Delete Page", #selector(EditorWindowController.deletePages(_:)), "\u{8}", [.command]))
        m.addItem(item("Extract Pages…", #selector(EditorWindowController.extractPages(_:)), "e", [.command, .shift]))
        m.addItem(.separator())
        m.addItem(item("Crop to Selection", #selector(EditorWindowController.cropToSelection(_:)), "k"))
        m.addItem(item("Remove Crop", #selector(EditorWindowController.removeCrop(_:))))
        return m
    }

    private static func windowMenu() -> NSMenu {
        let m = NSMenu(title: "Window")
        m.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        m.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        m.addItem(.separator())
        m.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return m
    }
}
