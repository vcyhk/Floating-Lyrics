// Where the song and its lyrics come from.
//   Song + position : the Spotify app itself, through AppleScript (no login or API key)
//   Lyrics          : https://lrclib.net (receives title, artist, album, duration)

import AppKit
import CoreServices

private let spotifyID = "com.spotify.client"
private let notPermitted = -1743    // errAEEventNotPermitted

// MARK: - Spotify

@MainActor
final class Spotify {
    enum Reading {
        case notPlaying
        /// macOS is showing its permission question.
        case asking
        case denied
        case song(Track, position: Double, duration: Double, isPlaying: Bool)
        /// Spotify was busy; the next reading will do.
        case failed
    }

    private enum Access { case unknown, asking, allowed, denied }

    private var access = Access.unknown
    private var checkedAt = 0.0
    private var script: NSAppleScript?
    private var isReading = false

    // Asks for everything at once, so title and position always belong together.
    // The short timeout keeps the lyrics moving if Spotify hangs.
    private static let source = """
        with timeout of 2 seconds
            tell application id "\(spotifyID)"
                if player state is stopped then return {}
                set isPlaying to 0
                if player state is playing then set isPlaying to 1
                set t to current track
                return {isPlaying, player position, name of t, artist of t, album of t, duration of t}
            end tell
        end timeout
        """

    func read() -> Reading {
        // Without this check AppleScript would start Spotify.
        if NSRunningApplication.runningApplications(withBundleIdentifier: spotifyID).isEmpty { return .notPlaying }

        switch access {
        case .allowed:
            break
        case .asking:
            return .asking
        case .unknown:
            checkAccess()
            return .asking
        case .denied:
            // Notices when the permission is switched on later. macOS does not ask again by itself.
            if ProcessInfo.processInfo.systemUptime - checkedAt > 3 { checkAccess(keeping: .denied) }
            return .denied
        }

        // AppleScript can let timers fire while it waits for the answer.
        if isReading { return .failed }
        isReading = true
        defer { isReading = false }

        var error: NSDictionary?
        if script == nil {
            guard let new = NSAppleScript(source: Self.source), new.compileAndReturnError(&error) else { return .failed }
            script = new
        }
        guard let result = script?.executeAndReturnError(&error), error == nil else {
            if error?[NSAppleScript.errorNumber] as? Int == notPermitted { access = .denied }
            return .failed
        }

        guard result.numberOfItems == 6, let title = result.atIndex(3)?.stringValue, !title.isEmpty else { return .notPlaying }
        let track = Track(title: title,
                          artist: result.atIndex(4)?.stringValue ?? "",
                          album: result.atIndex(5)?.stringValue ?? "")
        return .song(track,
                     position: result.atIndex(2)?.doubleValue ?? 0,
                     duration: (result.atIndex(6)?.doubleValue ?? 0) / 1000,
                     isPlaying: result.atIndex(1)?.int32Value == 1)
    }

    /// Makes macOS ask "allow Floating Lyrics to control Spotify?" the first time.
    /// Waits for the answer in the background, because the call does not return until then.
    private func checkAccess(keeping shown: Access = .asking) {
        access = shown
        checkedAt = ProcessInfo.processInfo.systemUptime
        DispatchQueue.global().async {
            let target = NSAppleEventDescriptor(bundleIdentifier: spotifyID)
            let status = withExtendedLifetime(target) {
                AEDeterminePermissionToAutomateTarget(target.aeDesc, DescType(typeWildCard), DescType(typeWildCard), true)
            }
            DispatchQueue.main.async {
                if status == noErr {
                    self.access = .allowed
                } else if Int(status) == notPermitted {
                    self.access = .denied
                } else {
                    // Spotify is still starting up: ask again at the next reading.
                    self.access = .unknown
                }
            }
        }
    }
}

// MARK: - Lyrics

enum LyricsResult {
    case lines([LyricLine])
    case instrumental
    case none
    case unreachable
}

/// Looks the song up by exact details, then with a looser search. Answers on the main thread.
func findLyrics(for track: Track, duration: Double, exact: Bool = true, completion: @escaping (LyricsResult) -> Void) {
    @Sendable func answer(_ result: LyricsResult) {
        DispatchQueue.main.async { completion(result) }
    }

    var request = URLRequest(url: lookupURL(track, duration: duration, exact: exact), timeoutInterval: 20)
    request.setValue("FloatingLyrics/1.0", forHTTPHeaderField: "User-Agent")
    URLSession.shared.dataTask(with: request) { data, response, _ in
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var song: LibrarySong?
        if status == 200, let data = data {
            if exact {
                song = try? JSONDecoder().decode(LibrarySong.self, from: data)
            } else {
                song = bestMatch((try? JSONDecoder().decode([LibrarySong].self, from: data)) ?? [], duration: duration)
            }
        } else if status != 404 {
            // Offline or service trouble, not "song unknown".
            answer(.unreachable)
            return
        }

        let lines = parseLyrics(song?.syncedLyrics ?? "")
        if !lines.isEmpty {
            answer(.lines(lines))
        } else if song?.instrumental == true {
            answer(.instrumental)
        } else if exact {
            findLyrics(for: track, duration: duration, exact: false, completion: completion)
        } else {
            answer(.none)
        }
    }.resume()
}
