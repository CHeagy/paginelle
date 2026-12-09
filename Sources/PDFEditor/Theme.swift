import AppKit
import SwiftUI

/// Paginelle's colours, taken from the app icon: navy pages and a bright
/// blue ribbon. The app always uses the dark appearance so the two match.
enum Theme {
    /// The ribbon blue: selections, the chosen tool, handles, focus.
    static let blue = NSColor(srgbRed: 0x00 / 255, green: 0x92 / 255, blue: 0xFB / 255, alpha: 1)
    /// Panels: title bar, tool strip, page sidebar, inspector.
    static let panel = NSColor(srgbRed: 0x18 / 255, green: 0x25 / 255, blue: 0x35 / 255, alpha: 1)
    /// Behind the pages: the darkest navy, so white pages stand out.
    static let canvas = NSColor(srgbRed: 0x0E / 255, green: 0x16 / 255, blue: 0x21 / 255, alpha: 1)

    static func apply() {
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    /// Gives a window the navy title bar and background.
    static func style(_ window: NSWindow) {
        window.titlebarAppearsTransparent = true
        window.backgroundColor = panel
    }
}

extension Color {
    static let brandBlue = Color(nsColor: Theme.blue)
    static let panel = Color(nsColor: Theme.panel)
}
