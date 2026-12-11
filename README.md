<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/wordmark-dark.png">
    <img src="docs/wordmark.png" alt="Paginelle" width="420">
  </picture>
</h1>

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
open dist/Paginelle.app
```

Requires macOS 14+ and the Swift toolchain (Xcode Command Line Tools are
enough). The engine has its own test suite:

```bash
swift test
```

## What you can edit

Commands sit in a ribbon across the top of the window, in six tabs: **Home**
(tools, clipboard, undo, find and replace), **Annotate** (markup, shapes and
the colour and line width for new items), **Forms** (fields and tab order),
**Pages**, **View** and **Protect** (passwords, limits and export). Click the
current tab, or the chevron at the right, to fold the ribbon away. Every
command is also in the menu bar.

| Area | What you can do |
| --- | --- |
| **Page text** | Click text with *Edit Text & Images* (⌃⌘3) to edit it in place. A paragraph wrapped over several lines (or a line in a table cell) is edited as a whole, outlined when you point at it: Return starts a new line, ⌘Return or a click elsewhere finishes, and the text is wrapped again to the paragraph's width, or the cell's, in its own font, size and line spacing. Lines that ended early and list items keep their line breaks. When the file's copy of the font lacks a character you type, the paragraph is set in the installed font of that name (Office's fonts, such as Calibri, are used when Microsoft Office is installed). Change its font, style, size and colour in the inspector, drag it or nudge it with the arrow keys, turn it with its round handle or the Rotation field, or delete it. Click empty space to add new text. Find and Replace works across the whole document. |
| **Page images** | Select, move, resize, rotate or delete images drawn on the page. Insert new images from a file, or drop one on the page. |
| **Parts of a page** | *Select Area* (⌃⌘4): drag across any part of a page, such as part of a scan, then drag the selection to move what's in it, or Cut, Copy or Delete it. Pictures are split at the edge of the selection, so the part you take is really gone from where it was. Paste puts a copied area, or a picture or PDF copied from another app, on any page. |
| **Form fields** | Text fields, text areas (multi-line text fields, where Return starts a new line), checkboxes, radio buttons, drop-downs, list boxes and push buttons. Set name, tooltip, read-only, required, default value, max length, multi-line, comb, alignment, choices, export values and appearance. Turn text fields in quarter turns with the round handle or the inspector, and fill them in turned. |
| **Tab order** | *Tab Order* (⌃⌘T) numbers every field on the page and draws the path Tab takes. Click fields in the order you want; Option-click a field to carry on after it. Drag rows in the inspector or right-click one to move it, or sort the page by rows or columns. A radio group counts as one stop. |
| **Annotations** | Text boxes, notes, highlight, underline, strikethrough, freehand drawing, rectangles, ovals, lines, arrows and links. Move, resize, restyle, copy and paste, duplicate. Text boxes can be turned to any angle. Type in a text box on the page: Return starts a new line, the box grows to fit, and ⌘Return or a click elsewhere finishes. Text boxes have a Line spacing setting (single, 1.15, 1.5, double or any multiple). |
| **Pages** | Insert blank pages or pages from other PDFs, delete, rotate, reorder by dragging thumbnails or with Move Page Up/Down (⌥⌘↑ / ⌥⌘↓), and crop (a banner and an outline on the page show crop mode; Esc cancels). |
| **Viewing** | Zoom with ⌘ and the scroll wheel (or a two-finger scroll), about the pointer, in any tool; or with ⌘+ / ⌘− and the ribbon's View tab. Annotations stay sharp at every zoom. Sizes and positions are in points (1/72 inch, a pixel at 100%) unless you choose millimetres, centimetres or inches, from View → Units or by clicking a unit in the inspector. |
| **Document** | Title, author, subject and keywords. Export a flattened copy (annotations burned in) or a password-protected copy. Print. |
| **Security** | The ribbon's Protect tab, the inspector's Security section, or File → Security…, shows how a PDF is protected and what it allows. Set, change or remove a password to open and an owner password, and limit printing, changes and copying, with the same choices as Acrobat. Saving keeps a file's own passwords and limits until you change them. A PDF that limits changes opens in *Read & Fill Forms*, and asks for its owner password before you edit it. |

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

## How Select Area works

The area is cut out of the page's own content stream, the same way text edits
are. Text belongs to the area if the middle of its run is inside it. A shape
that lies across the edge is drawn twice, each copy clipped to its side of the
edge. A picture that lies across the edge is split pixel by pixel into two
new images: the part that stays keeps the original pixels, with a mask where
the piece was taken, and the piece is saved as JPEG if the original was JPEG
and losslessly otherwise. So a moved part of a scan is a separate image in
the file. Comments and form fields aren't part of the page content and stay
where they are.

Copy puts the area on the clipboard as a one-page PDF (and as a picture for
apps that only take images). Pasting it draws that PDF on the page as a form
XObject, so text stays text.

## How turned and spaced text boxes are saved

PDF text boxes have no standard way to say they are turned by any angle, or
to set their line spacing; a viewer draws whatever appearance the file gives it. A turned box keeps its
angle and unturned size in private keys, and on saving it gets an appearance
drawn turned, so Preview, Acrobat and browsers show it turned. Its rectangle
in the file is the area the turned box covers. An app that rewrites the box
(for example by editing its text) will draw it upright again. Line spacing
works the same way: it is kept in a private key and drawn into the box's
appearance, so other viewers show it, until another app rewrites the box.

Text fields turn in quarter turns, stored as the standard `/MK /R` setting,
which Acrobat and browser viewers use to draw the field turned, including
when someone types in it. Each turned field also gets a turned appearance.
Preview and other apps built on PDFKit ignore both and draw the field
upright, with its text squeezed in; Paginelle draws and fills them turned.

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

- **Vector graphics** (drawn shapes, lines and charts made of paths) can't be
  selected one by one. Use Select Area to move, cut or copy them.
- **Select Area** leaves the gap white, so on a scan of off-white paper the
  gap shows. Shapes that set a clipping path are left where they are. Very
  large images (over 40 megapixels) are clipped rather than split, so the
  hidden part stays in the file.
- **Vertical text** and text drawn at zero size can't be edited; the inspector
  says why.
- **Reflow.** Edits work line by line. A longer line doesn't push the next line
  down or rewrap a paragraph.
- **Scanned pages** are images: there is no text to edit until the page has
  been through OCR.
- **Encrypted files** open through PDFKit. The engine edits the page after
  PDFKit has decrypted it, but can't write encrypted files, so the fixes it
  makes when saving (text-box fonts, turned fields, custom tab order) are
  skipped for files saved with a password.
- **Removing protection** rebuilds the file from its pages, form fields,
  annotations, properties and bookmarks. Anything else at the document level,
  such as page labels or document JavaScript, isn't carried over.

## Layout

```
Sources/PDFCore/      PDF engine: lexer, objects, filters, xref, writer,
                      content streams, fonts, CMaps, TrueType, editing
Sources/PDFEditor/    The app (its module keeps its first name): document,
                      window, ribbon, overlay, tools, inspector, page sidebar, menus
Tests/PDFCoreTests/   Engine tests, including a round trip through a real-world PDF
                      and reading encryption settings
Resources/Info.plist  Bundle info and the PDF document type
Resources/AppIcon.png The app icon, 1024 x 1024
docs/                 The wordmark, for light and dark backgrounds
build.sh              Builds, makes the icon sizes and signs dist/Paginelle.app
```
