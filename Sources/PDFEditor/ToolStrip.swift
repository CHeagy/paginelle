import SwiftUI
import PDFKit

/// The row of tools above the page.
struct ToolStrip: View {
    @Bindable var c: EditorController

    var body: some View {
        HStack(spacing: 10) {
            group(Tool.allCases.filter { $0.group == .mode })
            Divider().frame(height: 22)
            group(Tool.allCases.filter { $0.group == .markup })
            Divider().frame(height: 22)
            group(Tool.allCases.filter { $0.group == .form })
            Spacer(minLength: 8)
            if showsStyle {
                ColorPicker("", selection: strokeBinding, supportsOpacity: true)
                    .labelsHidden()
                    .help("Colour for new items")
                if c.tool != .highlight {
                    Picker("", selection: $c.lineWidth) {
                        ForEach([0.5, 1, 2, 3, 5, 8] as [CGFloat], id: \.self) { w in
                            Text("\(w, specifier: w < 1 ? "%.1f" : "%.0f") pt").tag(w)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 70)
                    .help("Line width")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.panel)
        .tint(.brandBlue)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var showsStyle: Bool {
        [.ink, .rectangle, .oval, .line, .arrow, .highlight, .underline, .strikeout].contains(c.tool)
    }

    private var strokeBinding: Binding<Color> {
        Binding(
            get: { Color(nsColor: c.tool == .highlight ? c.highlightColor : c.strokeColor) },
            set: {
                let ns = NSColor($0)
                if c.tool == .highlight { c.highlightColor = ns } else { c.strokeColor = ns }
            })
    }

    private func group(_ tools: [Tool]) -> some View {
        HStack(spacing: 2) {
            ForEach(tools) { t in
                Button {
                    c.tool = t
                } label: {
                    Image(systemName: t.symbol)
                        .frame(width: 26, height: 22)
                        .foregroundStyle(c.tool == t ? Color.white : Color.primary)
                        .background(RoundedRectangle(cornerRadius: 5).fill(c.tool == t ? Color.brandBlue : Color.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(t.title) — \(t.help)")
                .accessibilityLabel(t.title)
            }
        }
    }
}
