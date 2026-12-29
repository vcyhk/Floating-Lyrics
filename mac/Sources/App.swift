// Floating Lyrics for the Mac: live Spotify lyrics, floating over the desktop or in a normal window.
// The controller connects Spotify, the lyrics window, the menus and the settings window.

import AppKit
import SwiftUI

@main
@MainActor
enum Main {
    static func main() {
        let app = NSApplication.shared
        let controller = Controller()
        app.delegate = controller
        // The application does not keep its delegate alive by itself.
        withExtendedLifetime(controller) { app.run() }
    }
}

/// Stays on top without ever taking the keyboard away from the app being used.
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class Controller: NSObject, ObservableObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    @Published private(set) var look: Look
    @Published private(set) var mode: Mode
    @Published var page = Page.layout
    /// Key of the color option whose palette is open.
    @Published var openPalette: String?

    private(set) var lyricsView: LyricsView?
    weak var preview: PreviewView?
    private var lyricsWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var places: [Mode: CGRect] = [:]
    private var pickedColor: WritableKeyPath<Look, String>?
    private var activity: NSObjectProtocol?

    private let spotify = Spotify()
    private var track: Track?
    private var lines: [LyricLine] = []
    private var texts: [String] = []
    private var status = ""
    private var isPlaying = false
    private var isDenied = false
    private var duration = 0.0
    private var position = 0.0
    private var positionAt = 0.0
    private var nextReading = 0.0
    private var lookupAt: Double?

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    override init() {
        let saved = UserDefaults.standard
        var values: [String: Any] = [:]
        for option in lookOptions { values[option.key] = saved.object(forKey: option.key) }
        look = Look(saved: values)
        mode = Mode(rawValue: saved.string(forKey: "Mode") ?? "") ?? .floating
        places[.floating] = savedFrame(saved.object(forKey: "FloatingFrame"), atLeast: minFloatingSize)
        places[.window] = savedFrame(saved.object(forKey: "WindowFrame"), atLeast: minWindowSize)
        super.init()
    }

    private func save() {
        if let window = lyricsWindow, !window.styleMask.contains(.fullScreen), !window.isMiniaturized {
            places[mode] = window.frame
        }
        let store = UserDefaults.standard
        for (key, value) in look.saved { store.set(value, forKey: key) }
        store.set(mode.rawValue, forKey: "Mode")
        if let frame = places[.floating] { store.set(savable(frame), forKey: "FloatingFrame") }
        if let frame = places[.window] { store.set(savable(frame), forKey: "WindowFrame") }
    }

    // MARK: - Starting and quitting

    func applicationDidFinishLaunching(_ notification: Notification) {
        // macOS slows down the timers of apps it thinks nobody is looking at.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Showing live lyrics")

        NSApp.mainMenu = makeMainMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "Floating Lyrics")
        item.menu = makeLyricsMenu()
        statusItem = item

        openLyricsWindow()

        // Spotify announces changes itself, which is quicker than waiting for the next reading.
        // Without deliverImmediately they are held back while another app is in front.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(spotifyChanged), name: Notification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil, suspensionBehavior: .deliverImmediately)
        let timer = Timer(timeInterval: 0.1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
    }

    func applicationWillTerminate(_ notification: Notification) {
        save()
    }

    /// Opening the app again while it runs. The floating widget has no Dock icon, so show something to click.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if mode == .window { return true }
        showSettings(nil)
        return false
    }

    // MARK: - Following Spotify

    @objc private func spotifyChanged() {
        nextReading = 0
    }

    @objc private func tick() {
        if now >= nextReading {
            nextReading = now + 1
            readSpotify()
        }
        if let time = lookupAt, now >= time {
            lookupAt = nil
            lookUp()
        }
        updateDisplay()
        lyricsView?.updateHover()
    }

    private func readSpotify() {
        let reading = spotify.read()
        if case .failed = reading { return }
        if case .song = reading {} else {
            track = nil
            lines = []
            lookupAt = nil
            isPlaying = false
        }
        isDenied = false

        switch reading {
        case .failed:
            break
        case .notPlaying:
            status = ""
        case .asking:
            status = "asking"
        case .denied:
            isDenied = true
        case let .song(track, position, duration, isPlaying):
            self.position = position
            positionAt = now
            self.duration = duration
            self.isPlaying = isPlaying
            if track != self.track {
                self.track = track
                lines = []
                status = "Looking for lyrics..."
                // Skipping through songs should not send a request for each of them.
                lookupAt = now + 0.5
            }
        }
    }

    private func lookUp() {
        guard let track = track else { return }
        findLyrics(for: track, duration: duration) { [weak self] result in
            guard let self = self, self.track == track else { return }
            switch result {
            case .lines(let lines):
                self.lines = lines
                // What the display scrolls through: the title, then every line (a note where nothing is sung).
                self.texts = ["\(note) \(track.title)"] + lines.map { $0.text.isEmpty ? note : $0.text }
                self.status = ""
            case .instrumental:
                self.status = "Instrumental"
            case .none:
                self.status = "No synced lyrics for this song"
            case .unreachable:
                self.status = "Can't reach the lyrics service, retrying..."
                self.lookupAt = self.now + 15
            }
        }
    }

    private var display: Display {
        guard let track = track else {
            if isDenied { return .message("Can't read Spotify yet", "Right-click here to allow it") }
            if status == "asking" { return .message("One question from macOS", "Allow Floating Lyrics to control Spotify") }
            return .message("Waiting for Spotify", "Play a song to begin")
        }
        if lines.isEmpty { return .message(track.title, "\(track.artist)  -  \(status)") }
        // Spotify is read once a second; fill in the time since.
        let seconds = position + Double(look.offset) + (isPlaying ? now - positionAt : 0)
        return Display(texts: texts, index: lineIndex(in: lines, at: seconds) + 1)
    }

    private func updateDisplay() {
        lyricsView?.show(display)

        // Dim while paused, except when choosing colors.
        let opacity: CGFloat = isPlaying || track == nil || settingsWindow != nil ? 1 : 0.55
        if mode == .floating {
            if lyricsWindow?.alphaValue != opacity { lyricsWindow?.alphaValue = opacity }
        } else {
            if lyricsView?.alphaValue != opacity { lyricsView?.alphaValue = opacity }
            let title = track.map { "\($0.title) - \($0.artist)" } ?? "Floating Lyrics"
            if lyricsWindow?.title != title { lyricsWindow?.title = title }
        }
    }

    // MARK: - Lyrics window

    private func openLyricsWindow() {
        let view = LyricsView(mode: mode, look: look, display: display)
        view.menu = makeLyricsMenu()
        view.onRedraw = { [weak self] in self?.preview?.needsDisplay = true }
        view.onDragged = { [weak self] in self?.save() }
        view.onZoom = { [weak self] step in self?.change { $0.fontSize += 2 * step } }

        let window = mode == .floating ? makeFloatingPanel() : makeNormalWindow()
        window.title = "Floating Lyrics"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = view
        window.setFrame(startFrame(), display: false)
        lyricsWindow = window
        lyricsView = view
        applyLook()

        if mode == .floating {
            NSApp.setActivationPolicy(.accessory)
            window.orderFrontRegardless()
        } else {
            NSApp.setActivationPolicy(.regular)
            window.makeKeyAndOrderFront(nil)
            // Once the Dock icon exists; earlier, the menu at the top would not show up.
            DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
        }
    }

    private func makeFloatingPanel() -> NSWindow {
        let panel = FloatingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        // On every desktop, and over apps in full screen.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Said out loud, this makes macOS deliver clicks on see-through parts too.
        panel.ignoresMouseEvents = false
        return panel
    }

    private func makeNormalWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.minSize = minWindowSize

        let button = NSButton(title: "", target: self, action: #selector(showSettings(_:)))
        button.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.toolTip = "Settings"
        button.frame = NSRect(x: 0, y: 0, width: 36, height: 28)
        let corner = NSTitlebarAccessoryViewController()
        corner.view = button
        corner.layoutAttribute = .right
        window.addTitlebarAccessoryViewController(corner)
        return window
    }

    /// Where the window was last time, or its usual spot if that is off screen now.
    private func startFrame() -> CGRect {
        if let frame = places[mode], isReachable(frame, on: NSScreen.screens.map { $0.frame }) { return frame }
        let area = screenArea(for: nil)
        if mode == .floating {
            let size = places[mode]?.size ?? CGSize(width: 900, height: look.naturalHeight)
            let width = min(size.width, area.width - 40)
            return CGRect(x: area.midX - width / 2, y: area.minY + 24, width: width, height: size.height)
        }
        let size = CGSize(width: 520, height: min(640, area.height))
        return CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The usable part of the screen that shows most of this frame.
    private func screenArea(for frame: CGRect?) -> CGRect {
        func overlap(_ screen: NSScreen) -> CGFloat {
            guard let frame = frame else { return 0 }
            let shown = screen.frame.intersection(frame)
            return shown.isNull ? 0 : shown.width * shown.height
        }
        let best = NSScreen.screens.max { overlap($0) < overlap($1) }
        let screen = frame == nil ? NSScreen.main : best
        return (screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
    }

    func setMode(_ new: Mode) {
        if new == mode { return }
        save()
        // Without a delegate the old window can close without quitting the app.
        lyricsWindow?.delegate = nil
        lyricsWindow?.close()
        lyricsWindow = nil
        mode = new
        openLyricsWindow()
        save()

        if let settings = settingsWindow {
            settings.level = new == .floating ? .floating : .normal
            // Changing between Dock app and menu bar app sends the other windows to the back.
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                settings.makeKeyAndOrderFront(nil)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === settingsWindow {
            settingsWindow = nil
            openPalette = nil
            if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.close() }
            save()
        } else if window === lyricsWindow {
            save()
            NSApp.terminate(nil)
        }
    }

    // MARK: - Look

    func change(_ edit: (inout Look) -> Void) {
        var new = look
        edit(&new)
        for option in lookOptions {
            if case let .number(path, range, _, _, _) = option.field {
                new[keyPath: path] = min(max(new[keyPath: path], range.lowerBound), range.upperBound)
            }
        }
        if new == look { return }
        let old = look
        look = new
        // More lines or bigger text needs a bigger box.
        if new.linesBefore != old.linesBefore || new.linesAfter != old.linesAfter || new.fontSize != old.fontSize {
            resizeFloatingBox(by: new.naturalHeight / old.naturalHeight)
        }
        applyLook()
        save()
    }

    func resetLook() {
        let normal = Look()
        change {
            $0.fontFamily = normal.fontFamily
            $0.fontSize = normal.fontSize
            $0 = $0.restyled { _ in }
        }
    }

    private func resizeFloatingBox(by ratio: CGFloat) {
        guard let old = mode == .floating ? lyricsWindow?.frame : places[.floating] else { return }
        let new = withHeight(old.height * ratio, old, in: screenArea(for: old))
        places[.floating] = new
        if mode == .floating { lyricsWindow?.setFrame(new, display: true) }
    }

    private func applyLook() {
        lyricsView?.apply(look)
        if mode == .window, let window = lyricsWindow {
            window.backgroundColor = NSColor(cgColor: color(look.backColor))
            // Keeps the title readable on any color.
            window.appearance = NSAppearance(named: isDark(look.backColor) ? .darkAqua : .aqua)
        }
        preview?.needsDisplay = true
    }

    /// Opens the Mac's own color window for one of the colors.
    func pickColor(_ path: WritableKeyPath<Look, String>) {
        openPalette = nil
        pickedColor = nil
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.setTarget(self)
        panel.setAction(#selector(colorPicked(_:)))
        panel.color = NSColor(cgColor: color(look[keyPath: path])) ?? .white
        panel.level = .floating
        pickedColor = path
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func colorPicked(_ sender: NSColorPanel) {
        guard let path = pickedColor, let c = sender.color.usingColorSpace(.sRGB) else { return }
        func part(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        let hex = String(format: "#%02X%02X%02X", part(c.redComponent), part(c.greenComponent), part(c.blueComponent))
        change { $0[keyPath: path] = hex }
    }

    // MARK: - Settings window

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let size = CGSize(width: 740, height: 580)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Lyrics settings"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.level = mode == .floating ? .floating : .normal
            window.collectionBehavior = .moveToActiveSpace
            // Inside a plain view, because as the content view itself it would also set the window's size.
            let page = NSHostingView(rootView: SettingsView(app: self))
            page.frame = CGRect(origin: .zero, size: size)
            page.autoresizingMask = [.width, .height]
            window.contentView?.addSubview(page)
            if let frame = lyricsWindow?.frame {
                window.setFrameOrigin(settingsOrigin(size: window.frame.size, beside: frame, in: screenArea(for: frame)))
            }
            window.delegate = self
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Menus

    /// For the menu bar icon and for right-clicks on the lyrics. Filled each time it opens.
    private func makeLyricsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        if isDenied {
            add("Allow Access to Spotify...", #selector(openPermission))
            menu.addItem(.separator())
        }
        add("Settings...", #selector(showSettings(_:)))
        add(mode == .floating ? "Switch to a Normal Window" : "Switch to Floating", #selector(switchMode))
        menu.addItem(.separator())
        add("Show Lyrics 0.25 s Earlier", #selector(showEarlier))
        add("Show Lyrics 0.25 s Later", #selector(showLater))
        menu.addItem(.separator())
        add("Quit Floating Lyrics", #selector(quit))
    }

    @objc private func switchMode() { setMode(mode == .floating ? .window : .floating) }
    @objc private func showEarlier() { change { $0.offset += 0.25 } }
    @objc private func showLater() { change { $0.offset -= 0.25 } }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func openPermission() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    /// The menu at the top of the screen in window mode. Its shortcuts also work in the settings window.
    private func makeMainMenu() -> NSMenu {
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let menu = NSMenu(title: title)
            for item in items { menu.addItem(item) }
            let holder = NSMenuItem()
            holder.submenu = menu
            return holder
        }
        let settings = NSMenuItem(title: "Settings...", action: #selector(showSettings(_:)), keyEquivalent: ",")
        settings.target = self

        let main = NSMenu()
        main.addItem(submenu("Floating Lyrics", [
            NSMenuItem(title: "About Floating Lyrics", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""),
            .separator(),
            settings,
            .separator(),
            NSMenuItem(title: "Hide Floating Lyrics", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
            NSMenuItem(title: "Quit Floating Lyrics", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ]))
        main.addItem(submenu("Edit", [
            NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
        ]))
        main.addItem(submenu("Window", [
            NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
            NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""),
            NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
        ]))
        return main
    }
}
