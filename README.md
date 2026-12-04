# PDF Editor

A native macOS PDF editor in Swift and AppKit, with no third-party dependencies.
It edits a PDF's own content (the text and images on the page) as well as
everything layered on top: annotations, form fields, pages and document
properties.

Text editing is **true in-file editing**. Changing a line rewrites the
operators in the page's content stream, so the old words are gone from the
file, not hidden under a white box with new text drawn on top. To make that
work, the app has its own PDF engine (`PDFCore`): a parser, a content-stream
interpreter, font decoding and a writer. PDFKit handles display, annotations
and saving.

## Build and run

```bash
./build.sh
open "dist/PDF Editor.app"
```

Requires macOS 14+ and the Swift toolchain (Xcode Command Line Tools are
enough). The engine has its own test suite:

```bash
swift test
```

## What you can edit

| Area | What you can do |
| --- | --- |
| **Page text** | Click a line with *Edit Text & Images* (⌃⌘3) to edit it in place. Change its font, style, size and colour in the inspector, drag it or nudge it with the arrow keys, or delete it. Click empty space to add new text. Find and Replace works across the whole document. |
| **Page images** | Select, move, resize or delete images drawn on the page. Insert new images from a file, or drop one on the page. |
| **Form fields** | Text fields, checkboxes, radio buttons, drop-downs, list boxes and push buttons. Set name, tooltip, read-only, required, default value, max length, multi-line, comb, alignment, choices, export values and appearance. |
| **Tab order** | *Tab Order* (⌃⌘T) numbers every field on the page and draws the path Tab takes. Click fields in the order you want; Option-click a field to carry on after it. Drag rows in the inspector or right-click one to move it, or sort the page by rows or columns. A radio group counts as one stop. |
| **Annotations** | Text boxes, notes, highlight, underline, strikethrough, freehand drawing, rectangles, ovals, lines, arrows and links. Move, resize, restyle, copy and paste, duplicate. |
| **Pages** | Insert blank pages or pages from other PDFs, delete, rotate, reorder by dragging thumbnails or with Move Page Up/Down (⌥⌘↑ / ⌥⌘↓), and crop (a banner and an outline on the page show crop mode; Esc cancels). |
| **Document** | Title, author, subject and keywords. Opens password-protected files and keeps the password when saving. Export a flattened copy (annotations burned in) or a password-protected copy. Print. |

Every change can be undone. Documents autosave in place, like Preview.

## How text editing works

1. **Isolate the page.** The page is copied into a one-page PDF, without its
   annotations, so the engine works on a small, clean file.
2. **Read the content.** `PDFCore` parses the file, including cross-reference
   streams, object streams and damaged files it has to rebuild. It decodes the
   content stream and runs the graphics and text state machine through form
   XObjects. Each text run is recorded with its exact byte range, font,
   matrices and colour. Runs that share a baseline and style are grouped into
   the lines you click on.
3. **Rewrite the operators.** The edited run's bytes are replaced. After it,
   the engine restores the text matrix and spacing, so the rest of the line
   stays exactly where it was.
4. **Encode the glyphs.** If the font embedded in the file already has every
   character you typed (checked against the codes the page uses and the
   embedded TrueType glyph table), the original font is reused. If not, the
   matching installed font is chosen by PostScript name, with a Helvetica,
   Times or Courier fallback picked from the font's flags. Core Text typesets
   the text, and the resulting subset font is embedded in the page.
5. **Write and swap.** The engine writes an incremental update. The new page
   replaces the old one in the open document, and the annotations move across
   with it. Undo swaps the pages back.

Supported encodings include simple fonts (the standard encodings,
`/Differences` and the Adobe glyph list), composite Type0 fonts with CMaps,
ToUnicode maps and Type3 fonts. Supported filters: Flate (with PNG and TIFF
predictors), ASCIIHex, ASCII85, RunLength and LZW.

## How tab order is saved

PDF viewers tab through a page's fields in the order of its `/Annots`
array, unless the page has a `/Tabs` entry telling them to go by rows (`R`),
columns (`C`) or the document's structure (`S`). The app reorders the page's
widgets in `/Annots` (other annotations stay where they are), and when you
change a page whose file says `R`, `C` or `S`, it removes `/Tabs` from that
page on save with an incremental update, so viewers follow your order. Until
you change such a page, the inspector shows the order the file asks for.
Password-protected files keep their `/Tabs` entries, because the engine
can't rewrite their encrypted objects.

Preview and other apps built on Apple's PDFKit ignore all of that and tab by
position: each field's bottom edge, top to bottom, then left to right. A field
a quarter of a point lower than its neighbours is visited after them, so rows
that look straight can tab out of order. The Tab Order inspector says when
Apple's order differs from yours, and **Line Up for Preview** moves fields up
or down by the few hundredths of a point needed to make it match. An order
that runs down columns can't be matched this way; Acrobat and most other apps
still follow it.

## Limits

- **Vector graphics** (drawn shapes, lines and charts made of paths) are shown
  but can't be selected or edited. Only text and raster images are editable
  page content.
- **Vertical text** and text drawn at zero size can't be edited; the inspector
  says why.
- **Reflow.** Edits work line by line. A longer line doesn't push the next line
  down or rewrap a paragraph.
- **Scanned pages** are images: there is no text to edit until the page has
  been through OCR.
- **Encrypted files** open through PDFKit. The engine edits the page after
  PDFKit has decrypted it.

## Layout

```
Sources/PDFCore/      PDF engine: lexer, objects, filters, xref, writer,
                      content streams, fonts, CMaps, TrueType, editing
Sources/PDFEditor/    The app: document, window, overlay, tools, inspector,
                      page sidebar, menus, icon
Tests/PDFCoreTests/   Engine tests, including a round trip through a real-world PDF
Resources/Info.plist  Bundle info and the PDF document type
build.sh              Builds, renders the icon and signs dist/PDF Editor.app
```
