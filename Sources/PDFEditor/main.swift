import AppKit

// Build-time helper: `PDFEditor --render-icon <dir>` writes AppIcon.iconset.
if let i = CommandLine.arguments.firstIndex(of: "--render-icon"), CommandLine.arguments.count > i + 1 {
    IconRenderer.run(outDir: CommandLine.arguments[i + 1])
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
