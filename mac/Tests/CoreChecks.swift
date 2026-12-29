// Checks of Sources/Core.swift. Run with: bash build.sh check
// The lyrics here are made-up placeholders.

import Foundation

@main
struct CoreChecks {
    static var failures = 0

    static func check(_ name: String, _ passed: Bool) {
        print((passed ? "ok    " : "FAIL  ") + name)
        if !passed { failures += 1 }
    }

    static func main() {
        lyrics()
        lookup()
        look()
        geometry()
        print(failures == 0 ? "All checks passed." : "\(failures) checks failed.")
        exit(failures == 0 ? 0 : 1)
    }

    static func lyrics() {
        let lines = parseLyrics("[ar:Someone]\r\n[00:10.50] second\r\n[00:05]first\r\n[01:02.25][00:20.00]again\r\n[00:30.00]\r\nno time")
        check("lyrics: sorted by time", lines.map { $0.time } == [5, 10.5, 20, 30, 62.25])
        check("lyrics: text trimmed, repeats and empty lines kept", lines.map { $0.text } == ["first", "second", "again", "", "again"])
        check("lyrics: nothing usable", parseLyrics("").isEmpty && parseLyrics("plain words").isEmpty)
        check("lyrics: equal times keep their order", parseLyrics("[00:01]a\n[00:01]b\n[00:01]c").map { $0.text } == ["a", "b", "c"])
        check("line: before the first", lineIndex(in: lines, at: 4.9) == -1)
        check("line: exactly on time", lineIndex(in: lines, at: 10.5) == 1)
        check("line: after the last", lineIndex(in: lines, at: 999) == 4)
        check("line: no lyrics", lineIndex(in: [], at: 10) == -1)
    }

    static func lookup() {
        check("title: remaster removed", cleanTitle("Some Song - Remastered 2011") == "Some Song")
        check("title: year first", cleanTitle("Some Song - 2011 Remaster") == "Some Song")
        check("title: guest removed", cleanTitle("Some Song (feat. Another)") == "Some Song")
        check("title: ordinary brackets kept", cleanTitle("Some Song (Part Two)") == "Some Song (Part Two)")
        check("title: never empty", cleanTitle("(feat. Another)") == "(feat. Another)")

        let songs = [
            LibrarySong(duration: 200, instrumental: false, syncedLyrics: nil),
            LibrarySong(duration: 204, instrumental: false, syncedLyrics: "[00:01]far"),
            LibrarySong(duration: 201, instrumental: false, syncedLyrics: "[00:01]near"),
            LibrarySong(duration: 230, instrumental: false, syncedLyrics: "[00:01]other version"),
        ]
        check("search: closest with lyrics", bestMatch(songs, duration: 200)?.syncedLyrics == "[00:01]near")
        check("search: nothing close", bestMatch(songs, duration: 100) == nil)

        let track = Track(title: "A+B & C? - Live", artist: "\u{5468}\u{6770}", album: "D=E")
        let exact = lookupURL(track, duration: 200.6, exact: true).absoluteString
        check("address: exact", exact == "https://lrclib.net/api/get?track_name=A%2BB%20%26%20C?%20-%20Live&artist_name=%E5%91%A8%E6%9D%B0&album_name=D%3DE&duration=201")
        let loose = lookupURL(track, duration: 200.6, exact: false).absoluteString
        check("address: search", loose == "https://lrclib.net/api/search?track_name=A%2BB%20%26%20C?&artist_name=%E5%91%A8%E6%9D%B0")

        let json = #"{"id":1,"duration":201.0,"instrumental":false,"plainLyrics":null,"syncedLyrics":"[00:01]x"}"#
        let song = try? JSONDecoder().decode(LibrarySong.self, from: Data(json.utf8))
        check("answer: read", song?.duration == 201 && song?.syncedLyrics == "[00:01]x")
    }

    static func look() {
        var changed = Look()
        changed.linesAfter = 7
        changed.offset = -0.25
        changed.textColor = "#123ABC"
        changed.fontFamily = "Georgia"
        check("look: survives saving", Look(saved: changed.saved) == changed)
        check("look: every option saved", changed.saved.count == lookOptions.count && lookOptions.count == 16)
        check("look: bad values ignored", Look(saved: ["LinesAfter": 99.0, "FontSize": "big", "TextColor": "red", "FontFamily": "", "Offset": 1.5]).offset == 1.5)
        check("look: bad values fall back", Look(saved: ["LinesAfter": 99.0, "FontSize": "big", "TextColor": "red", "FontFamily": ""]) == Look())

        let neon = changed.restyled(themes[4].changes)
        check("theme: sets its colors", neon.textColor == "#FF8AD8" && neon.borderSize == 2)
        check("theme: keeps font, lines and timing", neon.fontFamily == "Georgia" && neon.linesAfter == 7 && neon.offset == -0.25)
        check("theme: classic is the default", Look().restyled(themes[0].changes) == Look())
        let colors = themes.map { Look().restyled($0.changes) }.flatMap { [$0.textColor, $0.nextColor, $0.outlineColor, $0.shadowColor, $0.backColor, $0.borderColor] }
        check("theme: all colors valid", (colors + paletteColors).allSatisfy { normalizedHex($0) == $0 })
        check("palette: 24 different colors", Set(paletteColors).count == 24)

        func words(_ key: String, _ edit: (inout Look) -> Void) -> String {
            var look = Look()
            edit(&look)
            return lookOptions.first { $0.key == key }!.describe(look)
        }
        check("words: early", words("Offset") { $0.offset = 0.25 } == "0.25 s early")
        check("words: late", words("Offset") { $0.offset = -1.5 } == "1.50 s late")
        check("words: on time", words("Offset") { _ in } == "On time")
        check("words: percent", words("BackOpacity") { _ in } == "70%")
        check("words: off", words("OutlineSize") { _ in } == "Off")
        check("words: size", words("FontSize") { _ in } == "28")

        check("color: accepted forms", normalizedHex("ff8800") == "#FF8800" && normalizedHex("#Ff8800") == "#FF8800")
        check("color: refused forms", normalizedHex("#FFF") == nil && normalizedHex("#GG0000") == nil && normalizedHex("") == nil)
        check("color: parts", rgb("#FF0033") == (1, 0, 0.2))
        check("color: dark or light", isDark("#101014") && !isDark("#FBF7EE"))
    }

    static func geometry() {
        let size = CGSize(width: 900, height: 200)
        check("drag: middle moves", edges(at: CGPoint(x: 450, y: 100), in: size).isEmpty)
        check("drag: sides", edges(at: CGPoint(x: 3, y: 100), in: size) == .left && edges(at: CGPoint(x: 450, y: 197), in: size) == .top)
        check("drag: corners reach further", edges(at: CGPoint(x: 888, y: 12), in: size) == [.right, .bottom])
        check("drag: 12 points in is no side", edges(at: CGPoint(x: 12, y: 100), in: size).isEmpty)

        let frame = CGRect(x: 100, y: 100, width: 600, height: 200)
        check("resize: top right", resized(frame, pulling: [.top, .right], dx: 30, dy: 20) == CGRect(x: 100, y: 100, width: 630, height: 220))
        check("resize: bottom left keeps the far corner", resized(frame, pulling: [.bottom, .left], dx: 30, dy: 20) == CGRect(x: 130, y: 120, width: 570, height: 180))
        let smallest = resized(frame, pulling: [.bottom, .left], dx: 5000, dy: 5000)
        check("resize: stops at the smallest size", smallest.size == minFloatingSize && smallest.maxX == 700 && smallest.maxY == 300)

        let area = CGRect(x: 0, y: 0, width: 1440, height: 875)
        check("grow: upwards", withHeight(300, frame, in: area) == CGRect(x: 100, y: 100, width: 600, height: 300))
        check("grow: stops at the top of the screen", withHeight(800, frame, in: area).maxY == 875)

        let screens = [area, CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
        check("place: second screen", isReachable(CGRect(x: 2000, y: 100, width: 600, height: 200), on: screens))
        check("place: screen is gone", !isReachable(CGRect(x: -1900, y: 100, width: 600, height: 200), on: screens))
        check("place: barely visible", !isReachable(CGRect(x: -550, y: 100, width: 600, height: 200), on: screens))

        let settings = CGSize(width: 740, height: 580)
        let bottom = CGRect(x: 270, y: 24, width: 900, height: 200)
        check("settings: above the widget", settingsOrigin(size: settings, beside: bottom, in: area) == CGPoint(x: 350, y: 240))
        let top = CGRect(x: 270, y: 660, width: 900, height: 200)
        check("settings: below the widget", settingsOrigin(size: settings, beside: top, in: area) == CGPoint(x: 350, y: 64))
        let column = CGRect(x: 20, y: 20, width: 500, height: 800)
        check("settings: beside a tall window", settingsOrigin(size: settings, beside: column, in: area) == CGPoint(x: 536, y: 147.5))
        check("settings: centered without room", settingsOrigin(size: settings, beside: area, in: area) == CGPoint(x: 350, y: 147.5))

        check("frame: survives saving", savedFrame(savable(frame), atLeast: minFloatingSize) == frame)
        check("frame: nonsense refused", savedFrame([1.0, 2.0], atLeast: minFloatingSize) == nil && savedFrame("x", atLeast: minFloatingSize) == nil
            && savedFrame([0.0, 0.0, 10.0, 10.0], atLeast: minFloatingSize) == nil)
    }
}
