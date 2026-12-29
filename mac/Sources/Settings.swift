// The settings window. Its rows come from `lookOptions` in Core.swift.

import AppKit
import SwiftUI

private extension Color {
    init(hex: String) {
        let c = rgb(hex)
        self.init(.sRGB, red: Double(c.red), green: Double(c.green), blue: Double(c.blue), opacity: 1)
    }

    static let rail = Color(hex: "#111217")
    static let surface = Color(hex: "#191A20")
    static let field = Color(hex: "#25272F")
    static let line = Color(hex: "#3B3E49")
    static let ink = Color(hex: "#ECEDF1")
    static let muted = Color(hex: "#A3A7B3")
    static let highlight = Color(hex: "#FFB454")
}

@MainActor
struct SettingsView: View {
    @ObservedObject var app: Controller

    var body: some View {
        HStack(spacing: 0) {
            rail
            VStack(spacing: 0) {
                preview
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) { page }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 20)
                }
            }
            .padding(.top, 34)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(.system(size: 13))
        .foregroundColor(.ink)
        .background(Color.surface)
        .ignoresSafeArea()
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Lyrics settings")
                .font(.system(size: 14, weight: .semibold))
                .padding(.leading, 10)
                .padding(.bottom, 14)
            ForEach(Page.allCases, id: \.self) { page in
                Button { app.page = page } label: {
                    HStack(spacing: 10) {
                        Image(systemName: page.symbol).frame(width: 20)
                        Text(page.rawValue)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 7).fill(app.page == page ? Color.field : Color.clear))
                    .foregroundColor(app.page == page ? .highlight : .ink)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Button { app.resetLook() } label: {
                Text("Reset look")
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.field))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Restore the original text, effects and background")
        }
        // Room for the close button above the title.
        .padding(EdgeInsets(top: 46, leading: 12, bottom: 14, trailing: 12))
        .frame(width: 184)
        .background(Color.rail)
    }

    /// Live copy of the lyrics over dark-to-light, to judge how they read on any screen.
    private var preview: some View {
        LivePreview(app: app)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 150)
            .background(LinearGradient(
                stops: [
                    Gradient.Stop(color: Color(hex: "#1D2B45"), location: 0),
                    Gradient.Stop(color: Color(hex: "#5C7A99"), location: 0.45),
                    Gradient.Stop(color: Color(hex: "#C9BFA6"), location: 0.78),
                    Gradient.Stop(color: Color(hex: "#F5EDDC"), location: 1),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
    }

    @ViewBuilder
    private var page: some View {
        if app.page == .themes {
            Heading("Themes")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 14) {
                ForEach(themes) { theme in ThemeCard(app: app, theme: theme) }
            }
        } else {
            if app.page == .layout { modeSwitch }
            ForEach(groups, id: \.self) { group in
                Heading(group)
                ForEach(options.filter { $0.group == group }) { option in OptionRow(app: app, option: option) }
            }
            if app.mode == .window && options.contains(where: { $0.floatingOnly }) {
                Note("Greyed-out options only apply to the floating widget.")
            }
        }
    }

    private var options: [LookOption] { lookOptions.filter { $0.page == app.page } }

    /// The page's groups in the order they first appear.
    private var groups: [String] {
        options.reduce(into: []) { if !$0.contains($1.group) { $0.append($1.group) } }
    }

    @ViewBuilder
    private var modeSwitch: some View {
        Heading("Window")
        HStack(spacing: 0) {
            Text("Show lyrics as").frame(width: 128, alignment: .leading)
            Picker("Show lyrics as", selection: Binding(
                get: { app.mode },
                // After the click is over: switching rearranges the app's windows.
                set: { new in DispatchQueue.main.async { app.setMode(new) } }
            )) {
                Text("Floating").tag(Mode.floating)
                Text("Normal window").tag(Mode.window)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .frame(height: 34)
        Note(app.mode == .floating
             ? "Floating stays on top of other windows. Drag it to move it, or drag an edge to resize it."
             : "A normal window fills up with as many lines as fit, so make it taller to see more.")
    }
}

// MARK: - Rows

@MainActor
private struct Heading: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold))
            .padding(.top, 16)
            .padding(.bottom, 6)
    }
}

@MainActor
private struct Note: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .foregroundColor(.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
    }
}

@MainActor
private struct OptionRow: View {
    @ObservedObject var app: Controller
    var option: LookOption

    private var isOff: Bool { option.floatingOnly && app.mode != .floating }
    private var name: String { "\(option.group) \(option.label)" }

    var body: some View {
        HStack(spacing: 0) {
            Text(option.label).frame(width: 128, alignment: .leading)
            editor
        }
        .frame(height: 34)
        .padding(.vertical, 3)
        .disabled(isOff)
        .opacity(isOff ? 0.35 : 1)
    }

    @ViewBuilder
    private var editor: some View {
        switch option.field {
        case let .number(path, range, step, _, _):
            Slider(value: Binding(
                get: { app.look[keyPath: path] },
                set: { value in app.change { $0[keyPath: path] = (value / step).rounded() * step } }
            ), in: range)
                .tint(.highlight)
                .accessibilityLabel(name)
            Text(option.describe(app.look))
                .monospacedDigit()
                .frame(width: 84, alignment: .trailing)
        case let .color(path):
            colorEditor(path)
        case let .font(path):
            Picker(name, selection: Binding(
                get: { app.look[keyPath: path] },
                set: { value in app.change { $0[keyPath: path] = value } }
            )) {
                ForEach(fontNames(including: app.look[keyPath: path]), id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
        }
    }

    @ViewBuilder
    private func colorEditor(_ path: WritableKeyPath<Look, String>) -> some View {
        let current = app.look[keyPath: path]
        Button { app.openPalette = option.key } label: {
            Swatch(hex: current).frame(maxWidth: .infinity).frame(height: 28)
        }
        .buttonStyle(.plain)
        .help("Choose a color")
        .accessibilityLabel("Choose \(name)")
        .popover(isPresented: Binding(
            get: { app.openPalette == option.key },
            set: { isOpen in if !isOpen && app.openPalette == option.key { app.openPalette = nil } }
        ), arrowEdge: .bottom) {
            Palette(app: app, path: path)
        }
        Text(current)
            .font(.system(size: 12, design: .monospaced))
            .textSelection(.enabled)
            .frame(width: 84, alignment: .trailing)
    }
}

@MainActor
private struct Palette: View {
    @ObservedObject var app: Controller
    var path: WritableKeyPath<Look, String>

    var body: some View {
        VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 6), count: 8), spacing: 6) {
                ForEach(paletteColors, id: \.self) { hex in choice(hex) }
            }
            Button("More colors...") { app.pickColor(path) }
        }
        .padding(12)
    }

    private func choice(_ hex: String) -> some View {
        Button {
            app.openPalette = nil
            app.change { $0[keyPath: path] = hex }
        } label: {
            Swatch(hex: hex).frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .help(hex)
        .accessibilityLabel(hex)
    }
}

@MainActor
private struct Swatch: View {
    var hex: String

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color(hex: hex))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.line, lineWidth: 1))
            .contentShape(Rectangle())
    }
}

@MainActor
private let installedFonts = [systemFontName] + NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }.sorted()

/// A saved font that is no longer installed stays in the list, or the menu would show nothing.
@MainActor
private func fontNames(including current: String) -> [String] {
    installedFonts.contains(current) ? installedFonts : installedFonts + [current]
}

// MARK: - Themes

@MainActor
private struct ThemeCard: View {
    @ObservedObject var app: Controller
    var theme: Theme

    var body: some View {
        Button { app.change { $0 = $0.restyled(theme.changes) } } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(nsImage: picture(of: theme))
                    .frame(width: 150, height: 84)
                    .background(Color(hex: "#5C7A99"))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(theme.name).padding(.leading, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(theme.name) theme")
    }
}

/// The theme on a small sample widget.
@MainActor
private func picture(of theme: Theme) -> NSImage {
    var look = Look().restyled(theme.changes)
    look.linesBefore = 0
    look.linesAfter = 1
    look.fontSize = 17
    look.outlineSize *= 0.5
    look.shadowSize *= 0.6
    look.cornerRadius = min(24, look.cornerRadius * 0.6)
    let sample = Display(texts: ["Current line", "and the next"])
    let painter = LyricsPainter(look: look, mode: .floating, display: sample, size: CGSize(width: 134, height: 68))
    return NSImage(size: painter.size, flipped: false) { _ in
        if let context = NSGraphicsContext.current?.cgContext { painter.paint(in: context) }
        return true
    }
}

// MARK: - Preview

@MainActor
private struct LivePreview: NSViewRepresentable {
    var app: Controller

    func makeNSView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.app = app
        app.preview = view
        return view
    }

    func updateNSView(_ view: PreviewView, context: Context) {
        view.needsDisplay = true
    }
}

/// Paints what the lyrics window shows, scaled to fit. The controller asks for a redraw when that changes.
@MainActor
final class PreviewView: NSView {
    weak var app: Controller?

    override func draw(_ dirtyRect: NSRect) {
        guard let source = app?.lyricsView, let context = NSGraphicsContext.current?.cgContext else { return }
        let painter = source.painter
        var part = painter.size
        if part.width <= 0 || part.height <= 0 { return }

        context.saveGState()
        defer { context.restoreGState() }
        if source.mode == .window {
            // A whole window would be tiny in the strip: show the part around the current line.
            context.addPath(roundedPath(bounds, radius: 8))
            context.clip()
            context.setFillColor(color(painter.look.backColor))
            context.fill(bounds)
            part.width = min(620, part.width)
            part.height = min(part.height, part.width * 130 / 480)
        }
        let scale = min(bounds.width / part.width, bounds.height / part.height)
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -painter.size.width / 2, y: -painter.size.height / 2)
        painter.paint(in: context, slide: source.slide, scale: scale)
    }
}
