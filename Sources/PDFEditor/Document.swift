import AppKit
import PDFKit

@objc(PDFEditorDocument)
final class PDFEditorDocument: NSDocument {
    private(set) var pdf = PDFDocument()
    /// Password the user typed to open an encrypted file; reused when saving
    /// so the file stays protected.
    var openPassword: String?
    var wasEncrypted = false
    weak var editor: EditorController?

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
        guard let doc = PDFDocument(data: data) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError,
                          userInfo: [NSLocalizedDescriptionKey: "This file isn't a PDF that can be opened."])
        }
        pdf = doc
        wasEncrypted = doc.isEncrypted
        editor?.documentReloaded()
    }

    override func data(ofType typeName: String) throws -> Data {
        editor?.commitPendingEdits()
        var options: [AnyHashable: Any] = [:]
        if wasEncrypted, let pw = openPassword {
            options[PDFDocumentWriteOption.userPasswordOption] = pw
            options[PDFDocumentWriteOption.ownerPasswordOption] = pw
        }
        guard let data = pdf.dataRepresentation(options: options) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                          userInfo: [NSLocalizedDescriptionKey: "The PDF couldn't be written."])
        }
        return data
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
