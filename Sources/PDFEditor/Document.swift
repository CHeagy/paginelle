import AppKit
import PDFKit
import PDFCore

@objc(PDFEditorDocument)
final class PDFEditorDocument: NSDocument {
    private(set) var pdf = PDFDocument()
    // Protection. Saving keeps the file's own encryption (PDFKit does that
    // when given no passwords) until `newSecurity` replaces it.

    /// The file's encryption settings as opened; nil if it wasn't encrypted.
    private(set) var encryption: EncryptionInfo?
    /// Whether the file needed a password to open.
    private(set) var neededOpenPassword = false
    /// Passwords the user typed, when known: to show in the Security sheet.
    var openPassword: String?
    var ownerPassword: String?
    /// Protection chosen in the Security sheet, written from the next save on.
    var newSecurity: SecuritySettings?
    weak var editor: EditorController?
    /// Pages whose file asks viewers to tab through fields by rows (R),
    /// columns (C) or document structure (S) rather than in annotation order.
    var fileTabSettings: [ObjectIdentifier: String] = [:]
    /// Pages given a custom tab order here. Their /Tabs entry is removed when
    /// saving, so viewers follow the annotation order that holds the custom
    /// order.
    var customTabOrderPages = Set<ObjectIdentifier>()

    override init() {
        super.init()
    }

    /// A new document with one blank US Letter page.
    convenience init(blank: Void) {
        self.init()
        pdf = PDFDocument()
        pdf.insert(PageFactory.blankPage(size: CGSize(width: 612, height: 792)), at: 0)
        fileType = "com.adobe.pdf"
    }

    override class var autosavesInPlace: Bool { true }
    override class var readableTypes: [String] { ["com.adobe.pdf"] }
    override class var writableTypes: [String] { ["com.adobe.pdf"] }
    override class func isNativeType(_ type: String) -> Bool { type == "com.adobe.pdf" }

    override func read(from data: Data, ofType typeName: String) throws {
        guard var doc = PDFDocument(data: data) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError,
                          userInfo: [NSLocalizedDescriptionKey: "This file isn't a PDF that can be opened."])
        }
        // Text boxes a PDFKit app saved may have lost their font setting (see
        // `repairingAppearanceStrings`); read them with it put back.
        if !doc.isEncrypted, let fixed = (try? PDFFile(bytes: [UInt8](data)))?.repairingAppearanceStrings(),
           let repaired = PDFDocument(data: fixed) {
            doc = repaired
        }
        TurnedTextBox.adoptTurnedBoxes(in: doc)
        pdf = doc
        encryption = doc.isEncrypted ? EncryptionInfo.of([UInt8](data)) : nil
        neededOpenPassword = doc.isLocked
        openPassword = nil
        ownerPassword = nil
        newSecurity = nil
        fileTabSettings = [:]
        customTabOrderPages = []
        if let file = try? PDFFile(bytes: [UInt8](data)) {
            for (i, setting) in file.tabOrderSettings() {
                if let page = doc.page(at: i) { fileTabSettings[ObjectIdentifier(page)] = setting }
            }
        }
        editor?.documentReloaded()
    }

    // Typing in a text box or field happens in an editor on the page, and
    // the text reaches the document when the typing is finished. A save
    // that must hold everything finishes it first, here on the main thread
    // (`data(ofType:)` may run on another thread, where the editor mustn't
    // be touched). A timed autosave would cut the typing short, so it waits
    // for the typing to finish, which marks the document edited again.

    override func autosave(withImplicitCancellability cancellable: Bool, completionHandler: @escaping (Error?) -> Void) {
        if cancellable, editor?.isEditingInline == true {
            completionHandler(nil)
            return
        }
        super.autosave(withImplicitCancellability: cancellable, completionHandler: completionHandler)
    }

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, completionHandler: @escaping (Error?) -> Void) {
        editor?.commitPendingEdits()
        let security = newSecurity
        super.save(to: url, ofType: typeName, for: saveOperation) { [weak self] error in
            if error == nil, saveOperation != .autosaveElsewhereOperation { self?.editor?.securitySaved(security) }
            completionHandler(error)
        }
    }

    override func data(ofType typeName: String) throws -> Data {
        FieldRotation.prepareForSave(pdf)
        guard let (data, encrypted) = pdf.dataRepresentation(security: newSecurity) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                          userInfo: [NSLocalizedDescriptionKey: "The PDF couldn't be written."])
        }
        let fonts = withTextBoxFontsRepaired(data, encrypted: encrypted)
        let saved = clearingTabSettings(in: withTurnedAppearances(fonts, encrypted: encrypted), encrypted: encrypted)
        return withStreamLengthsRepaired(saved, encrypted: encrypted)
    }

    /// Fills in stream lengths PDFKit left out (see `repairingStreamLengths`).
    private func withStreamLengthsRepaired(_ data: Data, encrypted: Bool) -> Data {
        guard !encrypted, let file = try? PDFFile(bytes: [UInt8](data)),
              let out = file.repairingStreamLengths() else { return data }
        return out
    }

    /// PDFKit writes the font setting of text boxes added to an opened file
    /// in a form no viewer can read (itself included), so they would come
    /// back as 12-point Helvetica; this writes it back as it should be.
    private func withTextBoxFontsRepaired(_ data: Data, encrypted: Bool) -> Data {
        guard !encrypted, let file = try? PDFFile(bytes: [UInt8](data)),
              let out = file.repairingAppearanceStrings() else { return data }
        return out
    }

    /// Gives turned text boxes and text fields appearances that draw them
    /// turned (PDFKit writes them upright). Skipped for files saved with a password, which
    /// the engine can't rewrite.
    private func withTurnedAppearances(_ data: Data, encrypted: Bool) -> Data {
        guard !encrypted else { return data }
        let appearances = TurnedTextBox.appearances(in: pdf).merging(FieldRotation.appearances(in: pdf)) { a, _ in a }
        guard !appearances.isEmpty, let file = try? PDFFile(bytes: [UInt8](data)),
              let out = file.settingAppearances(appearances) else { return data }
        return out
    }

    /// PDFKit keeps a page's /Tabs entry, which would make viewers ignore a
    /// custom order, so remove it from pages given one. (Skipped for files
    /// saved with a password: the engine doesn't write encrypted files.)
    private func clearingTabSettings(in data: Data, encrypted: Bool) -> Data {
        guard !encrypted, !customTabOrderPages.isEmpty else { return data }
        var indexes = Set<Int>()
        for i in 0..<pdf.pageCount {
            if let p = pdf.page(at: i), customTabOrderPages.contains(ObjectIdentifier(p)),
               fileTabSettings[ObjectIdentifier(p)] != nil { indexes.insert(i) }
        }
        guard !indexes.isEmpty, let file = try? PDFFile(bytes: [UInt8](data)),
              let cleared = file.removingTabOrderSettings(onPages: indexes) else { return data }
        return cleared
    }

    override func makeWindowControllers() {
        let wc = EditorWindowController(document: self)
        addWindowController(wc)
    }
}

enum PageFactory {
    /// A page with nothing on it.
    static func blankPage(size: CGSize) -> PDFPage {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.endPDFPage()
        ctx.closePDF()
        return PDFDocument(data: data as Data)!.page(at: 0)!
    }
}
