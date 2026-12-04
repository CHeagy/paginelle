import Foundation

/// A page's /Tabs entry says how viewers order its form fields when the user
/// presses Tab: R (rows), C (columns) or S (document structure). With no
/// entry, viewers follow the order of the page's /Annots array, which is how
/// a custom order is stored.
extension PDFFile {
    /// The /Tabs value of each page that has one, by page index.
    public func tabOrderSettings() -> [Int: String] {
        var out: [Int: String] = [:]
        for (i, page) in pages().enumerated() {
            if let name = resolve(page.dict["Tabs"]).nameValue { out[i] = name }
        }
        return out
    }

    /// The file with /Tabs removed from the given pages, so viewers follow
    /// those pages' annotation order. Nil when none of them had /Tabs.
    public func removingTabOrderSettings(onPages indexes: Set<Int>) -> Data? {
        let all = pages()
        let update = IncrementalUpdate(file: self)
        for i in indexes.sorted() where i < all.count && all[i].dict["Tabs"] != nil {
            var d = all[i].dict
            d["Tabs"] = nil
            update.set(all[i].ref, .dict(d))
        }
        return update.hasChanges ? update.serialize() : nil
    }
}
