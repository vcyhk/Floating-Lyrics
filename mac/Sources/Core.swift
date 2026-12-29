// Everything that needs no screen: lyrics parsing, the look and its limits, window geometry.
// Only Foundation is used here, so Tests/CoreChecks.swift can run it on its own.

import Foundation

let note = "\u{266A}"

// MARK: - Lyrics

struct Track: Equatable {
    var title: String
    var artist: String
    var album: String
}

struct LyricLine: Equatable {
    var time: Double
    var text: String
}

/// One song as https://lrclib.net describes it.
struct LibrarySong: Decodable {
    var duration: Double?
    var instrumental: Bool?
    var syncedLyrics: String?
}

/// Turns "[01:23.45]text" lines into sorted lines. One text can carry several times.
func parseLyrics(_ source: String) -> [LyricLine] {
    let stamp = try! NSRegularExpression(pattern: #"\[(\d+):(\d+(?:\.\d+)?)\]"#)
    var lines: [LyricLine] = []
    for raw in source.components(separatedBy: .newlines) {
        let whole = NSRange(raw.startIndex..., in: raw)
        let matches = stamp.matches(in: raw, range: whole)
        if matches.isEmpty { continue }
        let text = stamp.stringByReplacingMatches(in: raw, range: whole, withTemplate: "")
            .trimmingCharacters(in: .whitespaces)
        for match in matches {
            guard let minutes = Range(match.range(at: 1), in: raw).flatMap({ Double(raw[$0]) }),
                  let seconds = Range(match.range(at: 2), in: raw).flatMap({ Double(raw[$0]) }) else { continue }
            lines.append(LyricLine(time: 60 * minutes + seconds, text: text))
        }
    }
    // Lines with equal times keep the order they came in.
    return lines.enumerated()
        .sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
        .map { $0.element }
}

/// Index of the line being sung, or -1 before the first line.
func lineIndex(in lines: [LyricLine], at seconds: Double) -> Int {
    lines.lastIndex { $0.time <= seconds } ?? -1
}

/// Removes suffixes such as " - Remastered 2011" or "(feat. X)" that hurt matching.
func cleanTitle(_ title: String) -> String {
    let suffixes = [
        #"\s+-\s+.*\b(remaster\w*|version|edit|mix|live|mono|stereo)\b.*$"#,
        #"\s*[\(\[](feat\b|ft\b|with\b|.*remaster).*?[\)\]]"#,
    ]
    var clean = title
    for suffix in suffixes {
        clean = clean.replacingOccurrences(of: suffix, with: "", options: [.regularExpression, .caseInsensitive])
    }
    clean = clean.trimmingCharacters(in: .whitespaces)
    return clean.isEmpty ? title : clean
}

/// Best search hit: has synced lyrics and is within 5 s of the song's length.
func bestMatch(_ songs: [LibrarySong], duration: Double) -> LibrarySong? {
    func difference(_ song: LibrarySong) -> Double { abs((song.duration ?? .infinity) - duration) }
    return songs
        .filter { !($0.syncedLyrics ?? "").isEmpty && difference($0) <= 5 }
        .min { difference($0) < difference($1) }
}

/// The exact request comes first; the looser search is for songs it does not find.
func lookupURL(_ track: Track, duration: Double, exact: Bool) -> URL {
    var url = URLComponents(string: "https://lrclib.net/api/" + (exact ? "get" : "search"))!
    url.queryItems = [
        URLQueryItem(name: "track_name", value: exact ? track.title : cleanTitle(track.title)),
        URLQueryItem(name: "artist_name", value: track.artist),
    ]
    if exact {
        url.queryItems!.append(URLQueryItem(name: "album_name", value: track.album))
        url.queryItems!.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
    }
    // URLComponents leaves "+" alone, but servers read it as a space.
    url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return url.url!
}

/// What the lyrics view shows: a song's lines with the current one marked, or a two-line message.
struct Display: Equatable {
    var texts: [String]
    var index = 0
    var isMessage = false

    static func message(_ title: String, _ detail: String) -> Display {
        Display(texts: ["\(note) \(title)", detail], isMessage: true)
    }
}

// MARK: - Look

enum Mode: String {
    case floating, window
}

/// Numbers are CGFloat because they are all sizes for drawing, apart from `offset` (seconds).
struct Look: Equatable {
    var linesBefore: CGFloat = 1
    var linesAfter: CGFloat = 3
    var offset: CGFloat = 0

    var fontFamily = systemFontName
    var fontSize: CGFloat = 28
    var textColor = "#FFFFFF"
    var nextColor = "#B4B5B8"

    var outlineSize: CGFloat = 0
    var outlineColor = "#000000"
    var shadowSize: CGFloat = 0
    var shadowColor = "#000000"

    var backColor = "#101014"
    var backOpacity: CGFloat = 70
    var cornerRadius: CGFloat = 16
    var borderSize: CGFloat = 0
    var borderColor = "#FFFFFF"
}

/// Stands for the Mac's own typeface, which has no family name to look up.
let systemFontName = "System"

enum Page: String, CaseIterable {
    case layout = "Layout", themes = "Themes", text = "Text", effects = "Effects", background = "Background"

    var symbol: String {
        switch self {
        case .layout: return "macwindow"
        case .themes: return "paintpalette"
        case .text: return "textformat.size"
        case .effects: return "sparkles"
        case .background: return "rectangle.fill"
        }
    }
}

enum LookField {
    /// `zero` is the wording for 0.
    case number(WritableKeyPath<Look, CGFloat>, range: ClosedRange<CGFloat>, step: CGFloat, unit: String, zero: String)
    case color(WritableKeyPath<Look, String>)
    case font(WritableKeyPath<Look, String>)
}

struct LookOption: Identifiable {
    var key: String
    var page: Page
    var group: String
    var label: String
    var field: LookField
    /// Only matters to the floating widget.
    var floatingOnly = false

    var id: String { key }

    /// How the settings window words a number.
    func describe(_ look: Look) -> String {
        guard case let .number(path, _, _, unit, zero) = field else { return "" }
        let value = Double(look[keyPath: path])
        if value == 0 && !zero.isEmpty { return zero }
        if key == "Offset" { return String(format: "%.2f s ", abs(value)) + (value > 0 ? "early" : "late") }
        return "\(Int(value.rounded()))\(unit)"
    }
}

/// Everything the settings window offers. Add a row here and it shows up there, is saved and is checked on load.
let lookOptions: [LookOption] = [
    LookOption(key: "LinesBefore", page: .layout, group: "Lines", label: "Earlier lines",
               field: .number(\.linesBefore, range: 0...5, step: 1, unit: "", zero: "None"), floatingOnly: true),
    LookOption(key: "LinesAfter", page: .layout, group: "Lines", label: "Upcoming lines",
               field: .number(\.linesAfter, range: 0...10, step: 1, unit: "", zero: "None"), floatingOnly: true),
    LookOption(key: "Offset", page: .layout, group: "Timing", label: "Lyrics appear",
               field: .number(\.offset, range: -5...5, step: 0.25, unit: "", zero: "On time")),

    LookOption(key: "FontFamily", page: .text, group: "Font", label: "Typeface", field: .font(\.fontFamily)),
    LookOption(key: "FontSize", page: .text, group: "Font", label: "Size",
               field: .number(\.fontSize, range: 14...80, step: 1, unit: "", zero: "")),
    LookOption(key: "TextColor", page: .text, group: "Colors", label: "Current line", field: .color(\.textColor)),
    LookOption(key: "NextColor", page: .text, group: "Colors", label: "Other lines", field: .color(\.nextColor)),

    LookOption(key: "OutlineSize", page: .effects, group: "Outline", label: "Thickness",
               field: .number(\.outlineSize, range: 0...8, step: 1, unit: "", zero: "Off")),
    LookOption(key: "OutlineColor", page: .effects, group: "Outline", label: "Color", field: .color(\.outlineColor)),
    LookOption(key: "ShadowSize", page: .effects, group: "Shadow", label: "Size",
               field: .number(\.shadowSize, range: 0...20, step: 1, unit: "", zero: "Off")),
    LookOption(key: "ShadowColor", page: .effects, group: "Shadow", label: "Color", field: .color(\.shadowColor)),

    LookOption(key: "BackColor", page: .background, group: "Fill", label: "Color", field: .color(\.backColor)),
    LookOption(key: "BackOpacity", page: .background, group: "Fill", label: "Opacity",
               field: .number(\.backOpacity, range: 0...100, step: 1, unit: "%", zero: "Off"), floatingOnly: true),
    LookOption(key: "CornerRadius", page: .background, group: "Fill", label: "Roundness",
               field: .number(\.cornerRadius, range: 0...60, step: 1, unit: "", zero: "Square"), floatingOnly: true),
    LookOption(key: "BorderSize", page: .background, group: "Border", label: "Thickness",
               field: .number(\.borderSize, range: 0...12, step: 1, unit: "", zero: "Off"), floatingOnly: true),
    LookOption(key: "BorderColor", page: .background, group: "Border", label: "Color",
               field: .color(\.borderColor), floatingOnly: true),
]

extension Look {
    /// Reads saved values; anything missing or invalid keeps its default.
    init(saved: [String: Any]) {
        self.init()
        for option in lookOptions {
            switch option.field {
            case let .number(path, range, _, _, _):
                if let value = saved[option.key] as? Double, range.contains(CGFloat(value)) {
                    self[keyPath: path] = CGFloat(value)
                }
            case let .color(path):
                if let value = saved[option.key] as? String, let color = normalizedHex(value) {
                    self[keyPath: path] = color
                }
            case let .font(path):
                if let value = saved[option.key] as? String, !value.isEmpty { self[keyPath: path] = value }
            }
        }
    }

    var saved: [String: Any] {
        var values: [String: Any] = [:]
        for option in lookOptions {
            switch option.field {
            case let .number(path, _, _, _, _): values[option.key] = Double(self[keyPath: path])
            case let .color(path), let .font(path): values[option.key] = self[keyPath: path]
            }
        }
        return values
    }

    /// The default colors, effects and background, with this look's layout and font.
    func restyled(_ changes: (inout Look) -> Void) -> Look {
        var new = Look()
        new.linesBefore = linesBefore
        new.linesAfter = linesAfter
        new.offset = offset
        new.fontFamily = fontFamily
        new.fontSize = fontSize
        changes(&new)
        return new
    }
}

/// One-click styles. Anything a theme leaves out goes back to its default, except the font and layout.
struct Theme: Identifiable {
    var name: String
    var changes: (inout Look) -> Void

    var id: String { name }
}

let themes: [Theme] = [
    Theme(name: "Classic") { _ in },
    Theme(name: "Text only") {
        $0.backOpacity = 0
        $0.shadowSize = 8
        $0.nextColor = "#E4E6EA"
    },
    Theme(name: "Karaoke") {
        $0.backOpacity = 0
        $0.outlineSize = 3
        $0.outlineColor = "#14213D"
        $0.textColor = "#FFD166"
        $0.nextColor = "#FFFFFF"
    },
    Theme(name: "Paper") {
        $0.backColor = "#FBF7EE"
        $0.backOpacity = 95
        $0.textColor = "#22201C"
        $0.nextColor = "#8A8378"
        $0.cornerRadius = 6
    },
    Theme(name: "Neon") {
        $0.backColor = "#14102B"
        $0.backOpacity = 80
        $0.textColor = "#FF8AD8"
        $0.nextColor = "#9C93DB"
        $0.shadowSize = 14
        $0.shadowColor = "#FF2FB3"
        $0.borderSize = 2
        $0.borderColor = "#FF8AD8"
        $0.cornerRadius = 24
    },
    Theme(name: "Forest") {
        $0.backColor = "#0F2E2A"
        $0.backOpacity = 88
        $0.textColor = "#C9F5DF"
        $0.nextColor = "#74AE9C"
        $0.cornerRadius = 40
    },
]

let paletteColors = [
    "#FFFFFF", "#D9DCE3", "#9A9EAA", "#5B5F6B", "#2A2C34", "#101014", "#000000", "#FBF7EE",
    "#FF6B6B", "#FF9F5A", "#FFD166", "#C8E26A", "#5DD39E", "#4CC9F0", "#5B8DEF", "#A78BFA",
    "#FF8AD8", "#7A1F2B", "#7A4A12", "#1F5B3A", "#0F2E2A", "#14213D", "#1E3A5F", "#14102B",
]

// MARK: - Colors

/// "#RRGGBB" in capitals, or nil if the text is not a color.
func normalizedHex(_ text: String) -> String? {
    let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
    let allowed = "0123456789ABCDEFabcdef"
    guard digits.count == 6, digits.allSatisfy({ allowed.contains($0) }) else { return nil }
    return "#" + digits.uppercased()
}

/// Red, green and blue from 0 to 1. Black if the text is not a color.
func rgb(_ hex: String) -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
    let digits = (normalizedHex(hex) ?? "#000000").dropFirst()
    let value = Int(digits, radix: 16) ?? 0
    return (CGFloat(value >> 16 & 255) / 255, CGFloat(value >> 8 & 255) / 255, CGFloat(value & 255) / 255)
}

func isDark(_ hex: String) -> Bool {
    let c = rgb(hex)
    return 0.299 * c.red + 0.587 * c.green + 0.114 * c.blue < 0.5
}

// MARK: - Geometry (macOS counts upwards: a window's origin is its bottom-left corner)

let minFloatingSize = CGSize(width: 240, height: 50)
let minWindowSize = CGSize(width: 280, height: 200)

struct Edges: OptionSet {
    var rawValue: Int
    static let left = Edges(rawValue: 1)
    static let right = Edges(rawValue: 2)
    static let top = Edges(rawValue: 4)
    static let bottom = Edges(rawValue: 8)
}

/// Which edges a drag from this spot pulls: 8 points along the sides, 16 in the corners. Empty means move.
func edges(at point: CGPoint, in size: CGSize) -> Edges {
    func near(_ reach: CGFloat) -> Edges {
        var found: Edges = []
        if point.x < reach { found.insert(.left) } else if point.x > size.width - reach { found.insert(.right) }
        if point.y < reach { found.insert(.bottom) } else if point.y > size.height - reach { found.insert(.top) }
        return found
    }
    let corner = near(16)
    let isCorner = !corner.isDisjoint(with: [.left, .right]) && !corner.isDisjoint(with: [.top, .bottom])
    return isCorner ? corner : near(8)
}

func resized(_ frame: CGRect, pulling edges: Edges, dx: CGFloat, dy: CGFloat) -> CGRect {
    var new = frame
    if edges.contains(.left) {
        new.size.width = max(minFloatingSize.width, frame.width - dx)
        new.origin.x = frame.maxX - new.width
    } else if edges.contains(.right) {
        new.size.width = max(minFloatingSize.width, frame.width + dx)
    }
    if edges.contains(.bottom) {
        new.size.height = max(minFloatingSize.height, frame.height - dy)
        new.origin.y = frame.maxY - new.height
    } else if edges.contains(.top) {
        new.size.height = max(minFloatingSize.height, frame.height + dy)
    }
    return new
}

/// Changes the height, keeping the bottom edge in place while there is room above.
func withHeight(_ height: CGFloat, _ frame: CGRect, in area: CGRect) -> CGRect {
    var new = frame
    new.size.height = max(minFloatingSize.height, height)
    if new.maxY > area.maxY && frame.maxY <= area.maxY { new.origin.y = area.maxY - new.height }
    return new
}

/// True if enough of a saved window is on a screen to see it and take hold of it.
func isReachable(_ frame: CGRect, on screens: [CGRect]) -> Bool {
    screens.contains { screen in
        let shown = screen.intersection(frame)
        return !shown.isNull && shown.width >= 100 && shown.height >= 40 && frame.maxY <= screen.maxY + 10
    }
}

/// Next to the lyrics when there is room, so changes stay visible; otherwise centered on that screen.
func settingsOrigin(size: CGSize, beside frame: CGRect, in area: CGRect) -> CGPoint {
    let midX = max(area.minX, min(area.maxX - size.width, frame.midX - size.width / 2))
    let midY = area.midY - size.height / 2
    let spots = [
        CGPoint(x: midX, y: frame.maxY + 16), CGPoint(x: midX, y: frame.minY - size.height - 16),
        CGPoint(x: frame.maxX + 16, y: midY), CGPoint(x: frame.minX - size.width - 16, y: midY),
    ]
    return spots.first { area.contains(CGRect(origin: $0, size: size)) }
        ?? CGPoint(x: area.midX - size.width / 2, y: midY)
}

func savedFrame(_ value: Any?, atLeast smallest: CGSize) -> CGRect? {
    guard let v = value as? [Double], v.count == 4,
          v[2] >= Double(smallest.width), v[3] >= Double(smallest.height) else { return nil }
    return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
}

func savable(_ frame: CGRect) -> [Double] {
    [Double(frame.minX), Double(frame.minY), Double(frame.width), Double(frame.height)]
}
