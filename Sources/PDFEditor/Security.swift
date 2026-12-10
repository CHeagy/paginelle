import PDFKit
import PDFCore

/// What people who open a protected PDF may do, in the choices Acrobat
/// offers. The owner password lifts every limit.
struct Permissions: Equatable {
    enum Printing: String, CaseIterable, Identifiable {
        case full = "Allowed"
        case lowResolution = "Low resolution only"
        case none = "Not allowed"
        var id: Self { self }
    }

    enum Changes: String, CaseIterable, Identifiable {
        case any = "Any except extracting pages"
        case commentsAndForms = "Comments and form filling"
        case forms = "Form filling only"
        case pages = "Inserting, deleting and rotating pages"
        case none = "None"
        var id: Self { self }
    }

    var printing = Printing.full
    var changes = Changes.any
    var copying = true
    /// Screen readers may read the text even when copying is off.
    var accessibility = true

    static let all = Permissions()

    /// The limits a file's encryption dictionary sets.
    init(_ info: EncryptionInfo) {
        printing = info.allowsHighQualityPrinting ? .full : info.allowsPrinting ? .lowResolution : .none
        changes = info.allowsChanges ? .any
            : info.allowsCommenting ? .commentsAndForms
            : info.allowsFormFilling ? .forms
            : info.allowsPageAssembly ? .pages
            : .none
        copying = info.allowsCopying
        accessibility = info.allowsAccessibility
    }

    init() {}

    /// As PDFKit's `PDFAccessPermissions` bits.
    var pdfKitValue: UInt {
        var v: UInt = 0
        switch printing {
        case .full: v |= 1 << 0 | 1 << 1
        case .lowResolution: v |= 1 << 0
        case .none: break
        }
        switch changes {
        case .any: v |= 1 << 2 | 1 << 3 | 1 << 6 | 1 << 7
        case .commentsAndForms: v |= 1 << 6 | 1 << 7
        case .forms: v |= 1 << 7
        case .pages: v |= 1 << 3
        case .none: break
        }
        if copying || accessibility { v |= 1 << 5 }
        if copying { v |= 1 << 4 }
        return v
    }

    /// One line per limit, for the inspector.
    var summary: [(String, String)] {
        [("Printing", printing.rawValue),
         ("Changes", changes.rawValue),
         ("Copying", copying ? "Allowed" : "Not allowed"),
         ("Screen readers", copying || accessibility ? "Allowed" : "Not allowed")]
    }
}

/// The protection to save a document with.
struct SecuritySettings: Equatable {
    /// Needed to open the file; empty for none.
    var openPassword = ""
    /// Lifts the limits; empty for none. Limits need one, different from
    /// the password to open.
    var ownerPassword = ""
    var permissions = Permissions.all

    /// No password and no limits: saved unencrypted.
    static let unprotected = SecuritySettings()

    var isProtected: Bool { !openPassword.isEmpty || !ownerPassword.isEmpty }
    var limits: Bool { !ownerPassword.isEmpty && permissions != .all }

    /// PDFKit's write options. PDFKit only encrypts with an owner password,
    /// so a file with just a password to open uses it for both.
    var writeOptions: [PDFDocumentWriteOption: Any] {
        guard isProtected else { return [:] }
        var o: [PDFDocumentWriteOption: Any] = [
            .ownerPasswordOption: ownerPassword.isEmpty ? openPassword : ownerPassword,
            .accessPermissionsOption: limits ? permissions.pdfKitValue : Permissions.all.pdfKitValue,
        ]
        if !openPassword.isEmpty { o[.userPasswordOption] = openPassword }
        return o
    }
}

extension PDFDocument {
    /// The document as file data, protected by `security`, and whether that
    /// data is encrypted. With no settings PDFKit keeps the file's own
    /// encryption, passwords and limits; settings without a password need
    /// a copy, because PDFKit writes an encrypted document encrypted.
    func dataRepresentation(security: SecuritySettings?) -> (Data, encrypted: Bool)? {
        guard let s = security else {
            return dataRepresentation().map { ($0, isEncrypted) }
        }
        if s.isProtected {
            return dataRepresentation(options: s.writeOptions).map { ($0, true) }
        }
        let source = isEncrypted ? unencryptedCopy() : self
        return source.dataRepresentation().map { ($0, false) }
    }

    /// The same document, unencrypted: its pages (with their annotations
    /// and form fields), title and other properties, and bookmarks copied
    /// into a new document. PDFKit otherwise keeps a file's encryption
    /// whenever it saves it.
    func unencryptedCopy() -> PDFDocument {
        let out = PDFDocument()
        for i in 0..<pageCount {
            if let p = page(at: i)?.copy() as? PDFPage { out.insert(p, at: i) }
        }
        out.documentAttributes = documentAttributes
        if let root = outlineRoot {
            let newRoot = PDFOutline()
            out.outlineRoot = newRoot
            copyOutline(root, into: newRoot, in: out)
        }
        return out
    }

    private func copyOutline(_ from: PDFOutline, into to: PDFOutline, in out: PDFDocument) {
        for i in 0..<from.numberOfChildren {
            guard let item = from.child(at: i) else { continue }
            let copy = PDFOutline()
            copy.label = item.label
            copy.isOpen = item.isOpen
            to.insertChild(copy, at: to.numberOfChildren)
            if let dest = item.destination, let p = dest.page, let np = out.page(at: index(for: p)) {
                copy.destination = PDFDestination(page: np, at: dest.point)
            } else if let action = item.action {
                copy.action = action
            }
            copyOutline(item, into: copy, in: out)
        }
    }
}
