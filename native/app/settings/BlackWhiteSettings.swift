// BlackWhiteSettings.swift: the window that changes the settings of "Black & White.app".
//
// The game reads ~/Library/Application Support/Black & White/settings.conf once, when it starts
// (launcher.sh turns it into the game's registry size and BW_* switches). This app is the one place
// a player changes it, so nobody has to find a hidden file: it shows the choices, says plainly what
// each one does, writes the file, and when the game is running it can quit the game (the way
// Cmd-Q does, so the game saves as it ends) and open it again with the new settings.
//
//   swiftc -O -parse-as-library -target arm64-apple-macos13.0 BlackWhiteSettings.swift
//
// build-app.py does that and wraps the result in "Black & White Settings.app".
//
// Without a window, for tests and scripts:
//   --selftest                  checks the reading and writing of the file, prints one line per check
//   --print                     prints the settings as this app understands the file
//   --set NAME=value ...        changes settings and writes the file, as Save does
//       screen=window|desktop|exclusive  resolution=WIDTHxHEIGHT|native (the game's own picture
//       size; the window's Resolution list names each by what is drawn, size times sharpness)
//       sharpness=auto|1|1.5|2|3...  fps=30|60|120|0  sound=on|off  volume=0..100 (the master
//       volume the game's own Options screen also sets)  words=auto|mac|windows (how the game
//       words keys and mouse buttons on its Controls page: this Mac's, the original's, or by device)
//       pictures=auto|original|mouse|magic-mouse|trackpad (the small pictures beside a control that show
//       which mouse button, wheel or gesture it is: by the pointing device, the game's own, or one set)
//       newgame=ask|beginning|lessons|creature|trained|keep (what a new game does, which the game's main
//       menu also sets: it asks how much of the beginning to play, or takes that answer without asking)
//   --window-size               prints the window size the settings give on this Mac
//   --list-resolutions          prints the Resolution list as the window shows it, with the
//                               resolution= value --set takes for each
//   --game-menu                 prints the Screen and Resolution choices as the game's own Options
//                               screen shows them, and the Control pictures choices its Controls
//                               screen shows (plain ASCII, one tab-separated line each, then the
//                               current choices); launcher.sh hands this to the game. With
//                               BW_CONTROL_PICTURES_AUTO set to the set Automatic gives on this Mac
//                               (launcher.sh does), Automatic is named by it: "Automatic (Trackpad)"
//   --restart-game              after --set: quits the running game the way Cmd-Q does (it saves as it
//                               ends) and opens it again, which is what the game's Options screen
//                               asks for when a new Resolution is chosen (a Screen choice there is
//                               shown at once and only saved, with a plain --set screen=...)
//
// The Updates section of the window (see "Updates" below) can be run without the window as well:
//   --update-info               prints the release number this app was built as, where it looks for
//                               updates and the fingerprint of the key it trusts
//   --update-check              looks for a newer release and says what it found (changes nothing)
//   --update                    looks, and when a newer release is found downloads, checks and installs it
//   --update-verify FILE SIG    checks a release's update.json against its signature with this app's key
//   --update-inspect ZIP VER    unpacks a release's zip the way an update does and checks the apps in it
//                               (for the person making a release; installs nothing)
//   --snapshot PNG [STATE]      draws the window (or its Updates section in a given state) into a picture
//
// BW_APP_SUPPORT_DIR and BW_APP_LOGS_DIR move the two folders, as they do for launcher.sh;
// BW_SETTINGS_GAME_APP names the game app these settings are for (launcher.sh sets it to the app it
// belongs to; a test sets it to its stand-in).

import AppKit
import Combine
import CryptoKit
import Darwin
import SwiftUI

// MARK: - Where things are

enum Locations {
    static let environment = ProcessInfo.processInfo.environment

    static var support: URL {
        if let d = environment["BW_APP_SUPPORT_DIR"], !d.isEmpty {
            return URL(fileURLWithPath: d, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Black & White", isDirectory: true)
    }

    static var logs: URL {
        if let d = environment["BW_APP_LOGS_DIR"], !d.isEmpty {
            return URL(fileURLWithPath: d, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Black & White", isDirectory: true)
    }

    static var settingsFile: URL { support.appendingPathComponent("settings.conf") }

    /// The game app these settings are for: a test's stand-in, else the one beside this app, else
    /// the one in ~/Applications or /Applications. (Not Launch Services' idea of it: that also knows every scratch
    /// copy ever built.)
    static var gameApp: URL? {
        let fm = FileManager.default
        if let p = environment["BW_SETTINGS_GAME_APP"], !p.isEmpty { return URL(fileURLWithPath: p) }
        let folders = [Bundle.main.bundleURL.deletingLastPathComponent(),
                       fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
                       URL(fileURLWithPath: "/Applications")]
        return folders.map { $0.appendingPathComponent("Black & White.app") }
            .first { fm.fileExists(atPath: $0.path) }
    }
}

// MARK: - The file

/// A settings.conf as launcher.sh reads it: KEY=value lines, '#' starts a comment, a pair of double
/// quotes round a value is dropped, and when a key is given twice the last one counts.
struct ConfFile {
    struct Entry {
        var key: String
        var value: String
        var raw: String
    }

    private(set) var entries: [Entry] = []

    init(text: String) {
        for substring in text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }) {
            let raw = String(substring)
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            entries.append(Entry(key: key, value: value, raw: raw.trimmingCharacters(in: .whitespaces)))
        }
    }

    func value(_ key: String) -> String? { entries.last(where: { $0.key == key })?.value }

    /// The lines of keys this app does not manage, as written (the game's folders, the pointer
    /// mode, the quit grace period), so saving does not lose them.
    func otherLines(managed: Set<String>) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        // The last of each key is the one that counts; keep that one, in file order.
        for entry in entries.reversed() where !managed.contains(entry.key) {
            if seen.insert(entry.key).inserted { result.append(entry.raw) }
        }
        return result.reversed()
    }
}

// MARK: - The settings

enum ScreenMode: String, CaseIterable, Identifiable {
    case window, desktop, exclusive
    var id: String { rawValue }
    var title: String {
        switch self {
        case .window: return "Window"
        case .desktop: return "Full screen"
        case .exclusive: return "Full screen, switching the display's mode"
        }
    }
    /// The same choice as the game's own Options screen words it (its font has no dashes or quotes).
    var gameTitle: String {
        switch self {
        case .window: return "Window"
        case .desktop: return "Full screen"
        case .exclusive: return "Full screen, own display mode"
        }
    }
}

/// The game's own picture size: one of a few sizes, or whatever this Mac's display is.
enum Picture: Hashable {
    case size(Int, Int)
    case matchDisplay

    static let classic = Picture.size(1280, 800)
}

/// How the game words its keys and mouse buttons, on the Controls page of its Options screen and on the
/// key caps it draws: the Mac's words, or the original game's. Automatic is the Mac's on a Mac and the
/// original's anywhere else; launcher.sh works that out at each start. The original's words stay a choice.
enum ControlWords: String, CaseIterable, Identifiable {
    case automatic = "auto", mac, windows
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .mac: return "Mac"
        case .windows: return "Windows (the original's)"
        }
    }
}

/// The small pictures the game draws beside a control to say which mouse button, wheel or gesture it is
/// (Options > Controls, the help panels, the hand in the tutorial). Automatic is drawn for the pointing
/// device the Mac has (a Magic Mouse, a Magic Trackpad, a mouse or the built-in trackpad); launcher.sh
/// works that out at each start. The game's own pictures stay a choice.
enum ControlPictures: String, CaseIterable, Identifiable {
    case automatic = "auto", original, mouse, magicMouse = "magic-mouse", trackpad
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .original: return "Original game"
        case .mouse: return "Mouse"
        case .magicMouse: return "Magic Mouse"
        case .trackpad: return "Trackpad"
        }
    }
}

/// What a new game does: asks how much of the beginning to play, or starts with one of the answers. The last
/// three are the Fan Patch's; the 1.00 game asks when the file names one of them.
enum NewGame: String, CaseIterable {
    case ask, beginning, lessons, creature, trained, keep
}

struct Settings: Equatable {
    var screen: ScreenMode = .window
    var picture: Picture = .classic
    /// How many times finer the world is drawn than the game's own picture (1 is the game's size),
    /// or nil for Automatic: the display's own pixel density, worked out each time the game starts.
    var sharpness: Double? = nil
    /// The most pictures a second (0: no limit).
    var frameCap: Int = 60
    var sound: Bool = true
    /// The master volume, 0 to 100, over everything the game plays.
    var volume: Int = 100
    /// The words for keys and mouse buttons; Automatic is decided by the device at each start.
    var controlWords: ControlWords = .automatic
    /// The pictures beside the game's controls; Automatic is decided by the pointing device at each start.
    var controlPictures: ControlPictures = .automatic
    /// What a new game does; the game's main menu sets it.
    var newGame: NewGame = .ask

    static let managedKeys: Set<String> = ["SCREEN_MODE", "RESOLUTION", "PICTURE", "RENDER_SCALE", "FPS_CAP", "AUDIO", "VOLUME", "CONTROL_WORDS", "CONTROL_PICTURES", "NEW_GAME"]

    /// What the file says. An empty or missing RENDER_SCALE, or "auto", is Automatic. The older
    /// PICTURE presets are understood: 1440p and 4k are a size and a fixed scale of 2 (unless
    /// RENDER_SCALE says otherwise), native is this display at the automatic scale.
    init(file: ConfFile) {
        if let v = file.value("SCREEN_MODE"), let m = ScreenMode(rawValue: v) { screen = m }
        let raw = (file.value("RENDER_SCALE") ?? "").lowercased()
        var scale: Double? = Double(raw).flatMap { $0 > 0 ? $0 : nil }
        let automatic = raw == "auto"
        switch (file.value("PICTURE") ?? "classic").lowercased() {
        case "1440p":
            picture = .size(1280, 720)
            if !automatic { scale = scale ?? 2 }
        case "4k":
            picture = .size(1920, 1080)
            if !automatic { scale = scale ?? 2 }
        case "native":
            picture = .matchDisplay
        default:
            if let r = file.value("RESOLUTION"), let (w, h) = Settings.parseSize(r) { picture = .size(w, h) }
        }
        sharpness = scale
        if let v = file.value("FPS_CAP"), let n = Int(v), n >= 0 { frameCap = n }
        if let v = file.value("AUDIO") { sound = v != "off" }
        if let v = file.value("VOLUME"), let n = Int(v), n >= 0, n <= 100 { volume = n }
        // Missing, empty or not one of the three reads as Automatic, as launcher.sh does.
        if let v = file.value("CONTROL_WORDS")?.lowercased(), let w = ControlWords(rawValue: v) { controlWords = w }
        if let v = file.value("CONTROL_PICTURES")?.lowercased(), let p = ControlPictures(rawValue: v) { controlPictures = p }
        if let v = file.value("NEW_GAME"), let n = NewGame(rawValue: v) { newGame = n }
    }

    init() {}

    /// What suits the Mac this runs on: a window, the game's own picture size, drawn as finely as the
    /// display can show (Automatic), so the window has as many points as the picture has pixels
    /// (1280 × 800 points for the standard picture on a Retina display, where a sharpness of 1 would
    /// give 640 × 400).
    static func recommended() -> Settings { Settings() }

    /// "Automatic" sharpness: the display's own pixel density, so a picture of W × H is drawn at
    /// (W × density) × (H × density) pixels and the window is W × H points. The Resolution list is
    /// worked out with it, and launcher.sh works it out the same way at each start.
    static func automaticSharpness(for display: Display) -> Double {
        display.density >= 2 ? 2 : 1
    }

    /// The sharpness the game will draw at on this display.
    func scale(on display: Display) -> Double {
        sharpness ?? Settings.automaticSharpness(for: display)
    }

    static func parseSize(_ text: String) -> (Int, Int)? {
        let parts = text.lowercased().split(separator: "x")
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w >= 320, h >= 200,
              w <= 16384, h <= 16384 else { return nil }
        return (w, h)
    }

    /// The text of a settings.conf for these settings, with the lines of other keys kept.
    func fileText(keeping others: [String]) -> String {
        let resolution: String
        let pictureWord: String
        switch picture {
        case .size(let w, let h):
            resolution = "\(w)x\(h)"
            pictureWord = "classic"
        case .matchDisplay:
            // launcher.sh works the size out at each start; RESOLUTION is its fallback.
            resolution = "1280x800"
            pictureWord = "native"
        }
        // Automatic is left empty, which every build of the launcher accepts; a number is written as it is.
        let scale = sharpness.map { Settings.number($0) } ?? ""
        var text = """
        # Black & White settings.
        #
        # The "Black & White Settings" app writes this file; it can be edited by hand as well. The game
        # reads it once, when it starts, so a change is used the next time the game is opened.
        #
        # SCREEN_MODE: window (a window you can move; the default), desktop (borderless, over the whole
        #   screen) or exclusive (a real display mode switch).
        SCREEN_MODE=\(screen.rawValue)
        #
        # RESOLUTION: the game's own picture size, WIDTHxHEIGHT. A larger one shows more of the world
        #   at once and makes the buttons smaller. It is shown in the window or on the screen with its
        #   shape kept.
        RESOLUTION=\(resolution)
        #
        # PICTURE: classic (the size above; the default) or native (this Mac's main display in points,
        #   as even numbers, which then replaces RESOLUTION). 1440p and 4k, the older presets, set both
        #   RESOLUTION and RENDER_SCALE and are still understood.
        PICTURE=\(pictureWord)
        #
        # RENDER_SCALE: how many times finer the world is drawn than the picture size, 0.5 to 4. Empty
        #   (or auto) is automatic: 2 on a Retina display, 1 on other displays, worked out at each start.
        #   In a window the window grows by the same factor, so 2 gives a 1280x800 picture a 1280x800-point
        #   window on a Retina display. The buttons and the hand are not redrawn finer.
        RENDER_SCALE=\(scale)
        #
        # FPS_CAP: the most pictures a second the game shows (0: no limit). The game's turns run at
        #   about 10 a second whatever this says.
        FPS_CAP=\(frameCap)
        #
        # AUDIO: device (play the sound) or off.
        AUDIO=\(sound ? "device" : "off")
        #
        # VOLUME: the master volume, 0 to 100, over everything the game plays. The game's own
        # Options screen sets it too, and it takes effect there at once.
        VOLUME=\(volume)
        #
        # CONTROL_WORDS: how the game words keys and mouse buttons on its Controls page and on its key caps.
        #   auto (the default): this Mac's own words on a Mac (Command, Option, Delete, Return, Click,
        #   Right-Click, Command-Click, Scroll Up, Scroll Down), the original game's words anywhere else.
        #   mac: always the Mac's words. windows: always the original game's (Ctrl, Alt, Backspace, Enter,
        #   LMB, RMB, MMB, Wheel Up, Wheel Down).
        CONTROL_WORDS=\(controlWords.rawValue)
        #
        # CONTROL_PICTURES: the small pictures the game draws beside a control to show which mouse button, wheel
        #   or gesture it is (Options > Controls, the help panels, the hand in the tutorial).
        #   auto (the default): drawn for the pointing device this Mac has: a Magic Mouse, a Magic Trackpad, a
        #   mouse or the built-in trackpad (a device plugged in is preferred to the trackpad beside it).
        #   original: the game's own pictures. mouse, magic-mouse, trackpad: that device's pictures, always.
        CONTROL_PICTURES=\(controlPictures.rawValue)
        #
        # NEW_GAME: what a new game does. ask (the default): it asks how much of the beginning to play. Or one
        #   of the answers, given without asking: beginning, lessons (skip the lessons), and with the Fan Patch
        #   creature (go straight to choosing your Creature), trained (skip the Creature's lessons too) or keep
        #   (keep your Creature). The game's main menu sets it.
        NEW_GAME=\(newGame.rawValue)
        #
        # Set by hand, if wanted (the Settings app leaves them as they are):
        #   QUIT_GRACE_MS=15000   closing the window asks the game to quit; at some moments (the opening
        #                         films, loading) it ignores that, so the app ends it this many
        #                         milliseconds after the first request (0: never)
        #   POINTER=absolute      absolute (the hand follows the pointer exactly) or virtual (the hand is
        #                         steered by the pointer's motion); empty lets the game decide
        #   GAME_DIR=/path/to/the/installed/Black & White
        #   DISC_DIR=/path/to/the/disc/copy       (the folder next to its .volume file)
        #   EXE=/path/to/the/program/file

        """
        if !others.isEmpty {
            text += "#\n# Set by hand earlier, kept as they were:\n"
            for line in others { text += line + "\n" }
        }
        return text
    }

    static func number(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%g", v)
    }

    // MARK: choices shown in the window

    /// The sizes of the game's own picture that the Resolution list offers, smallest first. The list
    /// names each one by what is drawn (the size times the sharpness), not by this number.
    static let pictureSizes: [(Int, Int)] = [
        (1024, 768), (1280, 720), (1280, 800), (1440, 900), (1680, 1050), (1920, 1080), (1920, 1200),
    ]

    /// The name people know a drawn size by, if it has one.
    static func outputName(_ w: Int, _ h: Int) -> String? {
        switch (w, h) {
        case (1280, 720): return "720p"
        case (1920, 1080): return "1080p"
        case (2560, 1440): return "1440p"
        case (3840, 2160): return "4K"
        default: return nil
        }
    }

    /// "3840 × 2160" and, for the sizes people know by a name, "4K (3840 × 2160)".
    static func drawnText(_ w: Int, _ h: Int) -> String {
        let size = "\(w) × \(h)"
        return outputName(w, h).map { "\($0) (\(size))" } ?? size
    }

    /// The other sharpnesses the Advanced section offers besides Automatic.
    static let sharpnessChoices: [Double] = [1, 1.5, 2, 3]
    static let frameCaps: [(Int, String)] = [(30, "30"), (60, "60"), (120, "120"), (0, "No limit")]
}

// MARK: - What this Mac's display gives

struct Display {
    var pointsWide: Int
    var pointsHigh: Int
    var usableWide: Int
    var usableHigh: Int
    var density: Double

    @MainActor static func main() -> Display {
        guard let s = NSScreen.main ?? NSScreen.screens.first else {
            return Display(pointsWide: 1440, pointsHigh: 900, usableWide: 1440, usableHigh: 875, density: 2)
        }
        return Display(pointsWide: Int(s.frame.width.rounded()), pointsHigh: Int(s.frame.height.rounded()),
                       usableWide: Int(s.visibleFrame.width.rounded()),
                       usableHigh: Int(s.visibleFrame.height.rounded()), density: Double(s.backingScaleFactor))
    }

    /// The game's picture size for "match this display": the display's size in points, as even
    /// numbers (launcher.sh does the same at each start).
    var matchedSize: (Int, Int) { (pointsWide / 2 * 2, pointsHigh / 2 * 2) }
}

extension Settings {
    /// The game's own picture size in pixels, with "match this display" worked out.
    func logicalSize(on display: Display) -> (Int, Int) {
        switch picture {
        case .size(let w, let h): return (w, h)
        case .matchDisplay: return display.matchedSize
        }
    }

    /// The size, in pixels, that the game's picture is drawn at: its own size times the sharpness.
    /// This is what the Resolution list shows, whatever the sharpness is.
    func drawnSize(on display: Display) -> (Int, Int) {
        let (w, h) = logicalSize(on: display)
        let k = scale(on: display)
        return (Int((Double(w) * k).rounded()), Int((Double(h) * k).rounded()))
    }

    /// What one choice of the Resolution list is called: the size it is drawn at with these
    /// settings' sharpness (and the name people know it by), "recommended" on the one that suits
    /// this Mac, "set in the file" on one the list does not offer.
    func resolutionTitle(_ p: Picture, on display: Display) -> String {
        var s = self
        s.picture = p
        let (w, h) = s.drawnSize(on: display)
        switch p {
        case .matchDisplay:
            return "Match this display (\(w) × \(h))"
        case .size(let lw, let lh):
            var title = Settings.drawnText(w, h)
            if !Settings.pictureSizes.contains(where: { $0.0 == lw && $0.1 == lh }) {
                title += " – set in the file"
            } else if p == Settings.recommended().picture, sharpness == nil {
                title += " – recommended"
            }
            return title
        }
    }

    /// The size, in points, of the window the game gets: the picture times the scale, over the
    /// display's pixel density, shrunk with its shape kept to fit the usable area (less room for the
    /// title bar). The same sum as the game's own (user32_window.cpp, WindowPoints).
    func windowPoints(on display: Display) -> (Int, Int) {
        let (w, h) = logicalSize(on: display)
        let k = scale(on: display)
        var pw = (Double(w) * k / display.density).rounded()
        var ph = (Double(h) * k / display.density).rounded()
        if k != 1 {
            let maxW = Double(display.usableWide)
            let maxH = Double(max(display.usableHigh - 40, 1))
            if pw > maxW || ph > maxH {
                let f = min(maxW / pw, maxH / ph)
                pw = (pw * f).rounded()
                ph = (ph * f).rounded()
            }
        }
        return (max(Int(pw), 1), max(Int(ph), 1))
    }
}

// MARK: - The game

@MainActor
enum Game {
    static func runningCopies() -> [NSRunningApplication] {
        guard let app = Locations.gameApp?.resolvingSymlinksInPath().path else { return [] }
        return NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == app
        }
    }

    static var isRunning: Bool { !runningCopies().isEmpty }

    /// Asks the game to quit the way Cmd-Q does (the game saves as it ends), and waits for it.
    static func quit(timeout: TimeInterval) async -> Bool {
        let copies = runningCopies()
        copies.forEach { _ = $0.terminate() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if copies.allSatisfy({ $0.isTerminated }) { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return copies.allSatisfy { $0.isTerminated }
    }

    /// What launcher.sh works out from the settings file and hands to the game. A game opened from
    /// here, possibly by the game that asked for the restart (its Options screen), must work these
    /// out again from the file it has just been given, not inherit the old ones.
    static let launcherExports: Set<String> = [
        "BW_CD_DIR", "BW_FULLSCREEN", "BW_AUDIO", "BW_POINTER", "BW_FPS_CAP", "BW_QUIT_GRACE_MS",
        "BW_RENDER_SCALE", "BW_SETTINGS_TOOL", "BW_SETTINGS_GAME_APP", "BW_DISPLAY_MENU",
        "BW_KEY_NAMES", "BW_MOUSE_WORDS",
    ]

    static func open() async -> Bool {
        guard let app = Locations.gameApp else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        // LaunchServices gives the game it opens this program's own environment as well as the one
        // set below, so the launcher's values are taken out of it here (a game that asked for this
        // restart handed them on, and they describe the settings it started with).
        for name in launcherExports { unsetenv(name) }
        // A test that runs this app with BW_* switches (a scratch settings folder, background mode)
        // wants the game it opens to get them too; a player's own run has none.
        let passed = Locations.environment.filter { $0.key.hasPrefix("BW_") && !launcherExports.contains($0.key) }
        if !passed.isEmpty { configuration.environment = passed }
        return await withCheckedContinuation { cont in
            NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
                cont.resume(returning: error == nil)
            }
        }
    }
}

// MARK: - The window's model

@MainActor
final class SettingsModel: ObservableObject {
    /// What the window shows. Changing it clears the last message, which was about what was saved before.
    @Published var settings: Settings {
        didSet { if settings != oldValue, !busy { message = "" } }
    }
    @Published private(set) var saved: Settings
    @Published private(set) var others: [String]
    @Published var gameRunning = Game.isRunning
    @Published var busy = false
    @Published var message = ""
    let display = Display.main()

    init() {
        let file = SettingsModel.readFile()
        let loaded = Settings(file: file)
        settings = loaded
        saved = loaded
        others = file.otherLines(managed: Settings.managedKeys)
    }

    static func readFile() -> ConfFile {
        let data = try? Data(contentsOf: Locations.settingsFile)
        return ConfFile(text: data.map { String(decoding: $0, as: UTF8.self) } ?? "")
    }

    var changed: Bool { settings != saved }

    func refreshGame() { gameRunning = Game.isRunning }

    func recommend() {
        settings = Settings.recommended()
        message = "The recommended settings for this Mac are in the window. Save to use them."
    }

    /// Writes the file. The one it replaces is kept beside it as settings.conf.previous.
    @discardableResult
    func save() -> Bool {
        do {
            let url = Locations.settingsFile
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let old = try? Data(contentsOf: url) {
                try old.write(to: url.appendingPathExtension("previous"), options: .atomic)
            }
            // Other keys are read again from the file as it is now, in case it was edited meanwhile.
            let file = SettingsModel.readFile()
            let keep = file.otherLines(managed: Settings.managedKeys)
            try settings.fileText(keeping: keep).write(to: url, atomically: true, encoding: .utf8)
            others = keep
            saved = settings
            return true
        } catch {
            message = "The settings could not be saved: \(error.localizedDescription)"
            return false
        }
    }

    func saveOnly() {
        if save() {
            message = gameRunning
                ? "Saved. The running game keeps its old settings until it is opened again."
                : "Saved. The game uses these the next time it is opened."
        }
    }

    /// Saves, quits the game if it is running (it saves as it ends), and opens it again.
    func saveAndOpen() {
        guard save() else { return }
        busy = true
        Task {
            if Game.isRunning {
                message = "Waiting for the game to save and quit…"
                let ended = await Game.quit(timeout: 25)
                if !ended {
                    message = "Saved, but the game is still running. It ignores a quit at some moments (the opening film, loading); try again in a moment."
                    busy = false
                    refreshGame()
                    return
                }
            }
            message = "Opening the game…"
            let opened = await Game.open()
            message = opened ? "Saved. The game is opening." : "Saved, but the game could not be opened. Open it from the Applications folder."
            busy = false
            refreshGame()
        }
    }

    // MARK: notes

    var automaticSharpness: Double { Settings.automaticSharpness(for: display) }

    var sharpnessIsAutomatic: Bool { settings.sharpness == nil }

    /// The name of a choice in the Resolution list.
    func resolutionTitle(_ p: Picture) -> String { settings.resolutionTitle(p, on: display) }

    /// The name of a choice in the Sharpness list (Advanced): nil is Automatic.
    func sharpnessTitle(_ v: Double?) -> String {
        guard let v else { return "Automatic (\(Settings.number(automaticSharpness))× on this display)" }
        return Settings.sharpnessChoices.contains(v) ? "\(Settings.number(v))×" : "\(Settings.number(v))× – set in the file"
    }

    /// The sharpnesses Advanced lists: Automatic first, the others after it, and a value the file
    /// holds that is none of them.
    var sharpnessOptions: [Double?] {
        var options: [Double?] = [nil]
        options += Settings.sharpnessChoices.map { Optional($0) }
        if !options.contains(settings.sharpness) { options.append(settings.sharpness) }
        return options
    }

    /// What the choices give, in the words of the list: one sentence for the Resolution list.
    var resolutionNote: String {
        switch settings.picture {
        case .matchDisplay:
            return "Uses every pixel of this display. Everything is small at this size."
        case .size:
            return "A higher resolution shows more of the world at once and makes the buttons smaller."
        }
    }

    /// What the Screen and Resolution choices give together, in plain terms.
    var sizeNote: String {
        let (dw, dh) = settings.drawnSize(on: display)
        let drawn = "\(dw) × \(dh) pixels" + (Settings.outputName(dw, dh).map { " (\($0))" } ?? "")
        // The largest pictures tried here ran at about 55 to 60 pictures a second on a Mac with this
        // display, so they may not hold the frame limit on a busier or older one.
        let heavy = dw * dh > 8_000_000
            ? " That is a great many pixels: if the game stutters, choose a smaller resolution." : ""
        let sharpness = settings.sharpness.map { " Sharpness is set to \(Settings.number($0))× (Advanced)." } ?? ""
        switch settings.screen {
        case .window:
            let (pw, ph) = settings.windowPoints(on: display)
            let wantW = Int((Double(settings.logicalSize(on: display).0) * settings.scale(on: display) / display.density).rounded())
            let fit = pw < wantW ? " The window is made smaller to fit this display." : ""
            return "A \(pw) × \(ph) window on this display. The game draws \(drawn) into it.\(fit)\(sharpness)\(heavy)"
        case .desktop:
            return "Fills the screen, with its shape kept (bars where the shapes differ). The game draws \(drawn).\(sharpness)\(heavy)"
        case .exclusive:
            return "The display is asked for the smallest mode that holds it; if the Mac does not like that, use Full screen. The game draws \(drawn).\(sharpness)\(heavy)"
        }
    }

    /// The tool tip of the Recommended button.
    var recommendedHelp: String {
        let (w, h) = Settings.recommended().drawnSize(on: display)
        return "Window, \(Settings.drawnText(w, h)), 60 pictures a second, sound on"
    }

    var sharpnessNote: String {
        "How much finer than the game's own picture it is drawn. Automatic suits this display (\(Settings.number(automaticSharpness))×). A lower number is faster but softer, and gives a smaller window."
    }

    /// What the Control pictures choice does.
    var controlPicturesNote: String {
        switch settings.controlPictures {
        case .automatic:
            return "The small pictures beside the game's controls show the pointing device this Mac has: a Magic Mouse, a Magic Trackpad, a mouse or the built-in trackpad. A device plugged in wins over the trackpad beside it."
        case .original:
            return "The game's own pictures, drawn for a Windows mouse."
        case .mouse:
            return "Pictures of a mouse with a wheel, drawn for this port in the game's colours."
        case .magicMouse:
            return "Pictures of a Magic Mouse: a click on its left or right side, or Control-click when its secondary click is off in System Settings, and a slide for the wheel."
        case .trackpad:
            return "Pictures of a trackpad: a click with one finger or two, Command-click, and a two-finger slide for the wheel."
        }
    }

    /// What the Key and mouse names choice does, in the words it uses. Only the words change; the pictures
    /// beside the controls have a choice of their own (Control pictures).
    var controlWordsNote: String {
        switch settings.controlWords {
        case .automatic:
            return "The game uses this Mac's words for keys and the mouse: Command, Option, Delete and Return; Click, Right-Click, Command-Click, Scroll Up and Scroll Down. On any other device it keeps the original's."
        case .mac:
            return "Always this Mac's words: Command, Option, Delete and Return; Click, Right-Click, Command-Click, Scroll Up and Scroll Down."
        case .windows:
            return "The original game's words: Ctrl, Alt, Backspace and Enter; LMB, RMB, MMB, Wheel Up and Wheel Down."
        }
    }
}

// MARK: - The window

struct SettingsView: View {
    @StateObject private var model = SettingsModel()
    @StateObject private var updates: UpdateModel
    /// Sharpness is under Advanced, closed unless the file holds a sharpness that is not Automatic.
    @State private var showAdvanced = false
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()
    private let height: CGFloat

    /// `updates` and `height` are for pictures of the window (--snapshot); the window itself uses neither.
    init(updates: UpdateModel? = nil, height: CGFloat = 720) {
        _updates = StateObject(wrappedValue: updates ?? UpdateModel())
        self.height = height
    }

    /// Window and Full screen. The display-switching mode is shown only when the file already asks
    /// for it: it has never been used with anything but the standard size, and a game that stops
    /// in it can leave the display in the wrong mode.
    private var screenOptions: [ScreenMode] {
        var options: [ScreenMode] = [.window, .desktop]
        if model.settings.screen == .exclusive { options.append(.exclusive) }
        return options
    }

    /// One list, in the order of the sizes drawn, with "Match this display" last; a size the file
    /// holds that the list does not offer is added so the window shows what is really set.
    private var pictureOptions: [Picture] {
        var options = Settings.pictureSizes.map { Picture.size($0.0, $0.1) }
        if case .size = model.settings.picture, !options.contains(model.settings.picture) {
            options.append(model.settings.picture)
        }
        options.append(.matchDisplay)
        return options
    }

    private var frameOptions: [Int] {
        var options = Settings.frameCaps.map { $0.0 }
        if !options.contains(model.settings.frameCap) { options.append(model.settings.frameCap) }
        return options
    }

    private func title(frames v: Int) -> String {
        Settings.frameCaps.first(where: { $0.0 == v })?.1 ?? "\(v) (set in the file)"
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if model.gameRunning {
                    Section {
                        Label("Black & White is open. Changes are used the next time it is opened; “Save and Restart Game” does that now, and the game saves as it quits. While you play, the game's own Options screen (Esc) has Screen and Resolution too: Screen changes at once there, Resolution restarts the game.",
                              systemImage: "info.circle")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Screen") {
                    Picker("Screen", selection: $model.settings.screen) {
                        ForEach(screenOptions) { Text($0.title).tag($0) }
                    }
                    Picker("Resolution", selection: $model.settings.picture) {
                        ForEach(pictureOptions, id: \.self) { Text(model.resolutionTitle($0)).tag($0) }
                    }
                    Text(model.sizeNote).font(.caption).foregroundStyle(.secondary)
                    Text(model.resolutionNote).font(.caption).foregroundStyle(.secondary)
                    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                        Picker("Sharpness", selection: $model.settings.sharpness) {
                            ForEach(model.sharpnessOptions, id: \.self) { Text(model.sharpnessTitle($0)).tag($0) }
                        }
                        Text(model.sharpnessNote).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("Speed") {
                    Picker("Frame rate limit", selection: $model.settings.frameCap) {
                        ForEach(frameOptions, id: \.self) { Text(title(frames: $0)).tag($0) }
                    }
                    Text("Pictures a second at most. The game itself always runs at the same speed.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Sound") {
                    Toggle("Play sound", isOn: $model.settings.sound)
                }

                Section("Controls") {
                    Picker("Key and mouse names", selection: $model.settings.controlWords) {
                        ForEach(ControlWords.allCases) { Text($0.title).tag($0) }
                    }
                    Text(model.controlWordsNote).font(.caption).foregroundStyle(.secondary)
                    Picker("Control pictures", selection: $model.settings.controlPictures) {
                        ForEach(ControlPictures.allCases) { Text($0.title).tag($0) }
                    }
                    Text(model.controlPicturesNote).font(.caption).foregroundStyle(.secondary)
                }

                UpdatesSection(model: updates, gameRunning: model.gameRunning)

                Section {
                    HStack {
                        Button("Show Settings File") {
                            NSWorkspace.shared.activateFileViewerSelecting([Locations.settingsFile])
                        }
                        Button("Show Logs") { NSWorkspace.shared.open(Locations.logs) }
                        Spacer()
                    }
                    Text("The game's own options (detail level, volumes, controls) stay in the game's Options screen, which has Screen (changes at once) and Resolution (restarts the game) too while you play. Saved games are never touched from here.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack(spacing: 12) {
                Button("Recommended") { model.recommend() }.disabled(model.busy)
                    .help(model.recommendedHelp)
                Text(model.message)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                Button("Save") { model.saveOnly() }
                    .disabled(model.busy || !model.changed)
                Button(model.gameRunning ? "Save and Restart Game" : "Save and Play") { model.saveAndOpen() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
            }
            .padding(14)
        }
        .frame(width: 600, height: height)
        .onAppear { showAdvanced = !model.sharpnessIsAutomatic }
        .onReceive(timer) { _ in model.refreshGame() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct SettingsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("Black & White Settings") {
            SettingsView()
        }
        .windowResizability(.contentSize)
    }
}

// MARK: - Without a window

@MainActor
enum Command {
    static func say(_ s: String) { FileHandle.standardOutput.write(Data((s + "\n").utf8)) }

    static func report(_ s: Settings, display: Display) {
        let (lw, lh) = s.logicalSize(on: display)
        switch s.picture {
        case .size(let w, let h): say("resolution=\(w)x\(h)")
        case .matchDisplay: say("resolution=native (\(lw)x\(lh) here)")
        }
        say("screen=\(s.screen.rawValue)")
        say("sharpness=\(s.sharpness.map { Settings.number($0) } ?? "auto")")
        let (dw, dh) = s.drawnSize(on: display)
        say("drawn=\(dw)x\(dh)")
        say("fps=\(s.frameCap)")
        say("sound=\(s.sound ? "on" : "off")")
        say("volume=\(s.volume)")
        say("words=\(s.controlWords.rawValue)")
        say("pictures=\(s.controlPictures.rawValue)")
        say("newgame=\(s.newGame.rawValue)")
    }

    /// The choices of the Resolution list for these settings: the standard sizes, one the file holds
    /// that they do not include, and Match this display last.
    static func pictureChoices(_ s: Settings) -> [Picture] {
        var choices = Settings.pictureSizes.map { Picture.size($0.0, $0.1) }
        if case .size = s.picture, !choices.contains(s.picture) { choices.append(s.picture) }
        choices.append(.matchDisplay)
        return choices
    }

    /// The `resolution=` value --set takes for a choice.
    static func token(_ p: Picture) -> String {
        switch p {
        case .size(let w, let h): return "\(w)x\(h)"
        case .matchDisplay: return "native"
        }
    }

    /// The Resolution list as the window shows it for the saved settings, one choice a line:
    /// its name, then the `resolution=` value that --set takes for it.
    static func listResolutions(_ s: Settings, display: Display) {
        for p in pictureChoices(s) { say("\(s.resolutionTitle(p, on: display))\tresolution=\(token(p))") }
    }

    /// What the game's Options screen shows of the Screen and Resolution choices, in its own plain
    /// ASCII: `screen`, `resolution` and `current` lines, each with tabs between its parts. The names
    /// are the window's, so the two say the same thing; the display's mode switch is offered only
    /// where the file already asks for it, as in the window.
    static func menuLines(_ s: Settings, display: Display, automatic: String? = nil) -> [String] {
        func ascii(_ t: String) -> String {
            t.replacingOccurrences(of: "×", with: "x").replacingOccurrences(of: "–", with: "-")
        }
        var screens: [ScreenMode] = [.window, .desktop]
        if s.screen == .exclusive { screens.append(.exclusive) }
        var lines = screens.map { "screen\t\($0.rawValue)\t\(ascii($0.gameTitle))" }
        lines += pictureChoices(s).map { "resolution\t\(token($0))\t\(ascii(s.resolutionTitle($0, on: display)))" }
        lines += pictureMenuLines(automatic: automatic)
        // The Controls page's choice comes before the two the Options page reads, which stay the last two.
        lines.append("current\tpictures\t\(s.controlPictures.rawValue)")
        lines.append("current\tscreen\t\(s.screen.rawValue)")
        lines.append("current\tresolution\t\(token(s.picture))")
        return lines
    }

    /// The Control pictures choices as the game's Controls screen offers them, one `pictures` line each
    /// (the word `--set pictures=` takes, then the window's name): Automatic, the game's own, then the three
    /// devices. `automatic` is the set Automatic gives on this Mac, which launcher.sh works out and hands
    /// over (BW_CONTROL_PICTURES_AUTO), so that the screen can say which: "Automatic (Trackpad)". With none,
    /// or a word that is not one of the devices' sets, it is plain Automatic.
    static func pictureMenuLines(automatic: String?) -> [String] {
        var device: ControlPictures? = nil
        if let a = automatic.flatMap({ ControlPictures(rawValue: $0.lowercased()) }),
           a == .mouse || a == .magicMouse || a == .trackpad {
            device = a
        }
        return ControlPictures.allCases.map { p in
            if p == .automatic, let d = device { return "pictures\t\(p.rawValue)\tAutomatic (\(d.title))" }
            return "pictures\t\(p.rawValue)\t\(p.title)"
        }
    }

    /// Quits the running game the way Cmd-Q does, waits for it to end (it saves as it ends), and opens
    /// it again so it starts with the settings just written. Returns the exit code.
    static func restartGame() -> Int32 {
        final class Outcome { var finished = false; var code: Int32 = 0 }
        let outcome = Outcome()
        Task { @MainActor in
            if Game.isRunning, !(await Game.quit(timeout: 25)) {
                FileHandle.standardError.write(Data("the game is still running; it ignores a quit at some moments\n".utf8))
                outcome.code = 1
            } else if !(await Game.open()) {
                FileHandle.standardError.write(Data("the game could not be opened\n".utf8))
                outcome.code = 1
            }
            outcome.finished = true
        }
        while !outcome.finished { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1)) }
        return outcome.code
    }

    static func run(_ args: [String]) -> Int32? {
        guard let first = args.first else { return nil }
        let display = Display.main()
        switch first {
        case "--selftest":
            return SelfTest.run()
        case "--print":
            report(SettingsModel.readSettings(), display: display)
            return 0
        case "--window-size":
            let (w, h) = SettingsModel.readSettings().windowPoints(on: display)
            say("\(w)x\(h)")
            return 0
        case "--list-resolutions":
            listResolutions(SettingsModel.readSettings(), display: display)
            return 0
        case "--game-menu":
            menuLines(SettingsModel.readSettings(), display: display,
                      automatic: Locations.environment["BW_CONTROL_PICTURES_AUTO"]).forEach(say)
            return 0
        case "--restart-game":
            return restartGame()
        case "--update-info":
            return updateInfo()
        case "--update-check":
            return updateRun(install: false)
        case "--update":
            return updateRun(install: true)
        case "--update-verify":
            return updateVerify(Array(args.dropFirst()))
        case "--update-inspect":
            return updateInspect(Array(args.dropFirst()))
        case "--snapshot":
            return snapshot(Array(args.dropFirst()))
        case "--set":
            let model = SettingsModel()
            var restart = false
            for pair in args.dropFirst() {
                if pair == "--restart-game" { restart = true; continue }
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { FileHandle.standardError.write(Data("bad setting \(pair)\n".utf8)); return 2 }
                let v = parts[1]
                switch parts[0] {
                case "screen":
                    guard let m = ScreenMode(rawValue: v) else { return fail("screen must be window, desktop or exclusive") }
                    model.settings.screen = m
                case "resolution":
                    if v == "native" {
                        model.settings.picture = .matchDisplay
                    } else if let (w, h) = Settings.parseSize(v) {
                        model.settings.picture = .size(w, h)
                    } else {
                        return fail("resolution must be WIDTHxHEIGHT or native")
                    }
                case "sharpness":
                    if v == "auto" {
                        model.settings.sharpness = nil
                    } else {
                        guard let d = Double(v), d >= 0.5, d <= 4 else { return fail("sharpness must be auto or 0.5 to 4") }
                        model.settings.sharpness = d
                    }
                case "fps":
                    guard let n = Int(v), n >= 0, n <= 999 else { return fail("fps must be 0 to 999") }
                    model.settings.frameCap = n
                case "sound":
                    guard v == "on" || v == "off" else { return fail("sound must be on or off") }
                    model.settings.sound = v == "on"
                case "volume":
                    guard let n = Int(v), n >= 0, n <= 100 else { return fail("volume must be 0 to 100") }
                    model.settings.volume = n
                case "words":
                    guard let w = ControlWords(rawValue: v.lowercased()) else { return fail("words must be auto, mac or windows") }
                    model.settings.controlWords = w
                case "pictures":
                    guard let p = ControlPictures(rawValue: v.lowercased()) else {
                        return fail("pictures must be auto, original, mouse, magic-mouse or trackpad")
                    }
                    model.settings.controlPictures = p
                case "newgame":
                    guard let n = NewGame(rawValue: v) else {
                        return fail("newgame must be ask, beginning, lessons, creature, trained or keep")
                    }
                    model.settings.newGame = n
                default:
                    return fail("unknown setting \(parts[0])")
                }
            }
            guard model.save() else { return fail(model.message) }
            return restart ? restartGame() : 0
        default:
            return nil
        }
    }

    static func fail(_ s: String) -> Int32 {
        FileHandle.standardError.write(Data((s + "\n").utf8))
        return 2
    }
}

extension SettingsModel {
    static func readSettings() -> Settings { Settings(file: readFile()) }
}

// MARK: - Self-test

@MainActor
enum SelfTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String) {
        Command.say((ok ? "ok    " : "FAIL  ") + what)
        if !ok { failures += 1 }
    }

    static func read(_ text: String) -> Settings { Settings(file: ConfFile(text: text)) }

    static func run() -> Int32 {
        let display = Display(pointsWide: 2056, pointsHigh: 1329, usableWide: 2056, usableHigh: 1275, density: 2)

        // Reading
        check(read("") == Settings(), "an empty file is the standard settings")
        let old = """
        # an older file
        SCREEN_MODE=window
        RESOLUTION=1280x800
        AUDIO=device
        GAME_DIR=/somewhere/Black & White
        """
        let oldSettings = read(old)
        check(oldSettings.picture == .classic && oldSettings.sharpness == nil && oldSettings.frameCap == 60,
              "a file from an earlier build reads, with the missing keys at their standard values (no RENDER_SCALE is Automatic)")
        check(read("PICTURE=4k").picture == .size(1920, 1080) && read("PICTURE=4k").sharpness == 2,
              "PICTURE=4k is 1920x1080 at a scale of 2")
        check(read("PICTURE=1440p").picture == .size(1280, 720) && read("PICTURE=1440p").sharpness == 2,
              "PICTURE=1440p is 1280x720 at a scale of 2")
        check(read("PICTURE=native").picture == .matchDisplay && read("PICTURE=native").sharpness == nil,
              "PICTURE=native matches the display at the automatic scale")
        check(read("RENDER_SCALE=auto").sharpness == nil && read("RENDER_SCALE=AUTO\nPICTURE=4k").sharpness == nil
                && read("RENDER_SCALE=").sharpness == nil, "RENDER_SCALE=auto and an empty one are Automatic, presets or not")
        check(read("PICTURE=4k\nRENDER_SCALE=1.5").sharpness == 1.5, "RENDER_SCALE wins over a preset's scale")
        check(read("RENDER_SCALE=1").sharpness == 1, "RENDER_SCALE=1 is a sharpness of 1, not Automatic")
        check(read("RESOLUTION=1280x800\nRENDER_SCALE=2").sharpness == 2, "RENDER_SCALE counts with the classic picture")
        check(read("RESOLUTION=1024x768\nRESOLUTION=1440x900").picture == .size(1440, 900), "the last of a repeated key counts")
        check(read("SCREEN_MODE=\"desktop\"").screen == .desktop, "quotes round a value are dropped")
        check(read("SCREEN_MODE=nonsense").screen == .window, "a value that makes no sense falls back")
        check(read("FPS_CAP=0").frameCap == 0 && read("AUDIO=off").sound == false, "FPS_CAP=0 and AUDIO=off")
        check(read("VOLUME=40").volume == 40 && read("VOLUME=250").volume == 100
                && read("VOLUME=-5").volume == 100, "VOLUME counts, and one out of range falls back")
        check(read("").controlWords == .automatic && read("CONTROL_WORDS=auto").controlWords == .automatic
                && read("CONTROL_WORDS=mac").controlWords == .mac && read("CONTROL_WORDS=Windows").controlWords == .windows
                && read("CONTROL_WORDS=MAC").controlWords == .mac && read("CONTROL_WORDS=").controlWords == .automatic
                && read("CONTROL_WORDS=nonsense").controlWords == .automatic,
              "CONTROL_WORDS reads as auto, mac or windows in any case; missing, empty or nonsense is Automatic")
        check(read("").controlPictures == .automatic && read("CONTROL_PICTURES=auto").controlPictures == .automatic
                && read("CONTROL_PICTURES=original").controlPictures == .original
                && read("CONTROL_PICTURES=Mouse").controlPictures == .mouse
                && read("CONTROL_PICTURES=magic-mouse").controlPictures == .magicMouse
                && read("CONTROL_PICTURES=TRACKPAD").controlPictures == .trackpad
                && read("CONTROL_PICTURES=").controlPictures == .automatic
                && read("CONTROL_PICTURES=nonsense").controlPictures == .automatic
                && read("CONTROL_PICTURES=magic_mouse").controlPictures == .automatic,
              "CONTROL_PICTURES reads as auto, original, mouse, magic-mouse or trackpad in any case; missing, empty or nonsense is Automatic")

        check(read("").newGame == .ask && read("NEW_GAME=lessons").newGame == .lessons
                && read("NEW_GAME=nonsense").newGame == .ask,
              "NEW_GAME reads as one of its words; missing or nonsense is ask")

        // Writing and reading again
        var s = Settings()
        s.screen = .desktop
        s.picture = .size(1920, 1200)
        s.sharpness = 2
        s.frameCap = 120
        s.sound = false
        s.volume = 40
        let text = s.fileText(keeping: [])
        check(read(text) == s, "what is written reads back the same")
        var native = Settings()
        native.picture = .matchDisplay
        native.sharpness = 2
        check(read(native.fileText(keeping: [])) == native, "match-this-display reads back the same")
        var half = Settings()
        half.sharpness = 1.5
        check(read(half.fileText(keeping: [])) == half, "a scale of 1.5 reads back the same")
        check(read(Settings().fileText(keeping: [])) == Settings(), "the standard settings read back the same")
        check(Settings().fileText(keeping: []).contains("\nRENDER_SCALE=\n"), "Automatic is written as an empty RENDER_SCALE")
        var nativeAuto = Settings()
        nativeAuto.picture = .matchDisplay
        check(read(nativeAuto.fileText(keeping: [])) == nativeAuto, "match-this-display at Automatic reads back the same")
        var one = Settings()
        one.sharpness = 1
        check(one.fileText(keeping: []).contains("\nRENDER_SCALE=1\n") && read(one.fileText(keeping: [])) == one,
              "a sharpness of 1 is written as 1 and reads back as 1, not as Automatic")
        for words in ControlWords.allCases {
            var w = Settings()
            w.controlWords = words
            check(read(w.fileText(keeping: [])) == w && w.fileText(keeping: []).contains("\nCONTROL_WORDS=\(words.rawValue)\n"),
                  "CONTROL_WORDS=\(words.rawValue) is written and reads back the same")
        }
        check(Settings().fileText(keeping: []).contains("\nCONTROL_WORDS=auto\n") && Settings.recommended().controlWords == .automatic,
              "the standard and recommended settings write CONTROL_WORDS=auto")
        for pictures in ControlPictures.allCases {
            var p = Settings()
            p.controlPictures = pictures
            check(read(p.fileText(keeping: [])) == p && p.fileText(keeping: []).contains("\nCONTROL_PICTURES=\(pictures.rawValue)\n"),
                  "CONTROL_PICTURES=\(pictures.rawValue) is written and reads back the same")
        }
        check(Settings().fileText(keeping: []).contains("\nCONTROL_PICTURES=auto\n") && Settings.recommended().controlPictures == .automatic,
              "the standard and recommended settings write CONTROL_PICTURES=auto")
        for answer in NewGame.allCases {
            var n = Settings()
            n.newGame = answer
            check(read(n.fileText(keeping: [])) == n && n.fileText(keeping: []).contains("\nNEW_GAME=\(answer.rawValue)\n"),
                  "NEW_GAME=\(answer.rawValue) is written and reads back the same")
        }
        check(ConfFile(text: "CONTROL_PICTURES=trackpad\nPOINTER=virtual").otherLines(managed: Settings.managedKeys) == ["POINTER=virtual"],
              "CONTROL_PICTURES is a key the app manages, so it is not kept a second time as another key")
        check(ConfFile(text: "CONTROL_WORDS=windows\nPOINTER=virtual").otherLines(managed: Settings.managedKeys) == ["POINTER=virtual"],
              "CONTROL_WORDS is a key the app manages, so it is not kept a second time as another key")

        // Other keys survive
        let kept = ConfFile(text: old + "\nPOINTER=virtual\n# EXE=/not/this\nGAME_DIR=/later")
            .otherLines(managed: Settings.managedKeys)
        check(kept == ["POINTER=virtual", "GAME_DIR=/later"], "other keys are kept, the last of each, comments dropped")
        let rewritten = s.fileText(keeping: kept)
        check(ConfFile(text: rewritten).value("GAME_DIR") == "/later" && ConfFile(text: rewritten).value("POINTER") == "virtual",
              "other keys are in the file that is written")

        // The window's size
        check(Settings().windowPoints(on: display) == (1280, 800), "1280x800 at the automatic sharpness on a 2x display is 1280x800 points")
        check(one.windowPoints(on: display) == (640, 400), "1280x800 at a sharpness of 1 on a 2x display is 640x400 points")
        var sharp = Settings()
        sharp.sharpness = 2
        check(sharp.windowPoints(on: display) == (1280, 800), "1280x800 at 2x on a 2x display is 1280x800 points")
        var big = Settings()
        big.picture = .size(1920, 1080)
        big.sharpness = 3
        let (bw, bh) = big.windowPoints(on: display)
        check(bw <= 2056 && bh <= 1235 && abs(Double(bw) / Double(bh) - 1920.0 / 1080.0) < 0.01,
              "a window too large for the display is shrunk with its shape kept (\(bw)x\(bh))")
        var nat = Settings()
        nat.picture = .matchDisplay
        check(nat.logicalSize(on: display) == (2056, 1328), "match-this-display is the display's points, as even numbers")

        // The recommended settings
        check(Settings.recommended().windowPoints(on: display) == (1280, 800),
              "recommended on a 2x display is a 1280x800-point window")
        let plain = Display(pointsWide: 1920, pointsHigh: 1080, usableWide: 1920, usableHigh: 1055, density: 1)
        check(Settings.recommended().windowPoints(on: plain) == (1280, 800),
              "recommended on a 1x display is a 1280x800-point window")
        check(Settings.recommended().picture == .classic && Settings.recommended().screen == .window
                && Settings.recommended().sharpness == nil, "recommended is the standard picture size in a window, at Automatic")
        check(Settings.outputName(3840, 2160) == "4K" && Settings.outputName(2560, 1440) == "1440p"
                && Settings.outputName(1920, 1080) == "1080p" && Settings.outputName(1280, 720) == "720p"
                && Settings.outputName(2560, 1600) == nil, "the drawn sizes people know by name are named")

        // The Resolution list: one list, each choice named by what is drawn
        let auto = Settings.recommended()
        check(Settings.automaticSharpness(for: display) == 2 && Settings.automaticSharpness(for: plain) == 1,
              "automatic sharpness is the display's density (2 here, 1 on a plain display)")
        let titles = (Settings.pictureSizes.map { Picture.size($0.0, $0.1) } + [.matchDisplay])
            .map { auto.resolutionTitle($0, on: display) }
        check(titles == ["2048 × 1536", "1440p (2560 × 1440)", "2560 × 1600 – recommended", "2880 × 1800", "3360 × 2100",
                         "4K (3840 × 2160)", "3840 × 2400", "Match this display (4112 × 2656)"],
              "on this display the list reads 1440p, 4K and the other sizes by the pixels drawn: \(titles)")
        check(auto.resolutionTitle(.size(1920, 1080), on: plain) == "1080p (1920 × 1080)"
                && auto.resolutionTitle(.size(1280, 720), on: plain) == "720p (1280 × 720)"
                && auto.resolutionTitle(.size(1280, 800), on: plain) == "1280 × 800 – recommended",
              "on a plain display the same picture sizes are named by their own pixels")
        var small = Settings()
        small.sharpness = 1
        check(small.resolutionTitle(.size(1280, 800), on: display) == "1280 × 800"
                && small.resolutionTitle(.size(1920, 1080), on: display) == "1080p (1920 × 1080)",
              "at a sharpness of 1 on a 2x display the list names the smaller drawn sizes, with no recommended mark")
        var odd = Settings()
        odd.picture = .size(1366, 768)
        odd.sharpness = 2
        check(odd.resolutionTitle(.size(1366, 768), on: display) == "2732 × 1536 – set in the file",
              "a size the file holds that the list does not offer says so")
        var sharper = Settings()
        sharper.sharpness = 3
        check(sharper.drawnSize(on: display) == (3840, 2400), "drawn size is the picture size times the sharpness")
        check(auto.drawnSize(on: display) == (2560, 1600) && small.drawnSize(on: display) == (1280, 800)
                && auto.drawnSize(on: plain) == (1280, 800),
              "1280x800 is drawn at 2560x1600 at the automatic sharpness on a 2x display, 1280x800 at 1 or on a 1x display")

        // What the game's own Options screen is given
        let menu = Command.menuLines(auto, display: display)
        check(menu.prefix(2) == ["screen\twindow\tWindow", "screen\tdesktop\tFull screen"]
                && !menu.contains(where: { $0.hasPrefix("screen\texclusive") }),
              "the game's menu offers Window and Full screen, and the display's mode switch only when the file already asks for it")
        var exclusive = auto
        exclusive.screen = .exclusive
        check(Command.menuLines(exclusive, display: display).contains("screen\texclusive\tFull screen, own display mode"),
              "the game's menu offers the display's mode switch when the file asks for it")
        check(menu.contains("resolution\t1920x1080\t4K (3840 x 2160)")
                && menu.contains("resolution\t1280x720\t1440p (2560 x 1440)")
                && menu.contains("resolution\t1280x800\t2560 x 1600 - recommended")
                && menu.contains("resolution\tnative\tMatch this display (4112 x 2656)"),
              "the game's menu names the sizes as the window does, with plain characters: \(menu)")
        check(menu.allSatisfy { $0.unicodeScalars.allSatisfy { $0.isASCII } }, "the game's menu is plain ASCII")
        check(menu.suffix(2) == ["current\tscreen\twindow", "current\tresolution\t1280x800"],
              "the game's menu ends with the current Screen and Resolution")
        check(Command.menuLines(odd, display: display).contains("resolution\t1366x768\t2732 x 1536 - set in the file"),
              "a size the file holds that the list does not offer is in the game's menu too")

        // The game's Controls screen: the Control pictures choices
        check(menu.filter { $0.hasPrefix("pictures\t") }
                == ["pictures\tauto\tAutomatic", "pictures\toriginal\tOriginal game", "pictures\tmouse\tMouse",
                    "pictures\tmagic-mouse\tMagic Mouse", "pictures\ttrackpad\tTrackpad"],
              "the game's menu offers the five Control pictures choices, named as the window names them: \(menu)")
        check(menu.contains("current\tpictures\tauto") && menu.filter { $0.hasPrefix("current\t") }.count == 3,
              "the game's menu says which Control pictures choice is in use: Automatic in a file that does not say")
        for chosen in ControlPictures.allCases {
            var p = auto
            p.controlPictures = chosen
            check(Command.menuLines(p, display: display).contains("current\tpictures\t\(chosen.rawValue)"),
                  "the game's menu says \(chosen.rawValue) when the file does")
        }
        let named: [(String?, String)] = [("trackpad", "Automatic (Trackpad)"), ("magic-mouse", "Automatic (Magic Mouse)"),
                                          ("mouse", "Automatic (Mouse)"), ("Trackpad", "Automatic (Trackpad)"),
                                          (nil, "Automatic"), ("", "Automatic"), ("auto", "Automatic"),
                                          ("original", "Automatic"), ("touchpad", "Automatic")]
        for (given, title) in named {
            check(Command.menuLines(auto, display: display, automatic: given)
                    .contains("pictures\tauto\t\(title)"),
                  "Automatic is named \"\(title)\" when the launcher found \(given ?? "nothing")")
        }
        check(Command.menuLines(auto, display: display, automatic: "trackpad")
                .filter({ $0.hasPrefix("pictures\t") && !$0.hasPrefix("pictures\tauto\t") })
                == menu.filter({ $0.hasPrefix("pictures\t") && !$0.hasPrefix("pictures\tauto\t") }),
              "only Automatic's name changes with what the launcher found")
        check(Command.menuLines(auto, display: display, automatic: "trackpad").allSatisfy { $0.unicodeScalars.allSatisfy { $0.isASCII } },
              "the game's menu is plain ASCII with Automatic's device named too")
        UpdateSelfTest.run()

        Command.say(failures == 0 ? "all checks passed" : "\(failures) checks failed")
        return failures == 0 ? 0 : 1
    }
}

// MARK: - Updates
//
// The Updates section of the window, and the same steps without a window (--update-check, --update).
// Nothing here runs unless the player presses the button or a script runs one of those switches: the app
// never looks for an update by itself, and nothing is installed without the press.
//
// Where an update comes from: the project's releases page. Besides the zip of the two apps, every release
// carries a small manifest (update.json) and its signature (update.json.sig). The app reads
// <releases page>/latest/download/update.json (GitHub answers with the newest release's file) and trusts it
// only when the signature checks against the public key this app was built with (BWUpdatePublicKey in its
// Info.plist). The manifest names the zip, its size and its SHA-256; the zip is fetched from the same
// release and thrown away unless both match. It is then unpacked in a hidden folder beside the game app
// (after its entry names are checked and, once unpacked, its links), and each new app must be the one
// expected: the right bundle identifier, the release number the manifest names, a valid code seal. Only
// then are the apps swapped in, one atomic exchange each, and if the second fails the first is put back.
// The apps that were there go to the Trash. The player's game folder, saved games and settings
// (~/Library/Application Support/Black & White) are never touched.
//
// A release number goes up and never down: an equal or older published version is "up to date". A copy
// built on this Mac has no release number and does not know where to look, so it cannot update itself.
//
// For tests: BW_UPDATE_BASE_URL (a folder on this Mac, file:, or a server on this Mac, http://127.0.0.1)
// replaces the releases page and needs BW_UPDATE_PUBLIC_KEY beside it; nothing else can redirect an update.
// BW_UPDATE_SETTINGS_APP names the Settings app to replace when this program is not running from one, and
// BW_UPDATE_BACKUP_DIR is where the replaced apps go instead of the Trash.

/// A release number: one to four whole numbers separated by dots ("0.4.0"). Anything else is refused, so a
/// number that is not understood can never look newer than the one installed.
struct ReleaseNumber: Comparable, Hashable, CustomStringConvertible, Sendable {
    let parts: [Int]

    init?(_ text: String) {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(pieces.count) else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.count <= 6, piece.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                  let n = Int(piece) else { return nil }
            parts.append(n)
        }
        self.parts = parts
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    private func padded(to n: Int) -> [Int] { parts + Array(repeating: 0, count: max(0, n - parts.count)) }

    static func == (a: ReleaseNumber, b: ReleaseNumber) -> Bool {
        let n = max(a.parts.count, b.parts.count)
        return a.padded(to: n) == b.padded(to: n)
    }

    static func < (a: ReleaseNumber, b: ReleaseNumber) -> Bool {
        let n = max(a.parts.count, b.parts.count)
        return a.padded(to: n).lexicographicallyPrecedes(b.padded(to: n))
    }

    func hash(into hasher: inout Hasher) {
        var p = parts
        while p.count > 1, p.last == 0 { p.removeLast() }
        hasher.combine(p)
    }
}

/// Why an update did not happen, in the words the window shows.
enum UpdateError: Error, Equatable {
    case notAvailableHere(String)
    case network(String)
    case notPublished
    case manifest(String)
    case signature(String)
    case gameOpen
    case location(String)
    case permission(String)
    case space(Int64)
    case system(String)
    case integrity(String)
    case archive(String)
    case app(String)
    case install(String, restored: Bool)
    case cancelled

    var message: String {
        switch self {
        case .notAvailableHere(let why): return why
        case .network(let detail):
            let why = detail.hasSuffix(".") ? String(detail.dropLast()) : detail
            return "The releases page could not be reached (\(why)). Check the connection and try again."
        case .notPublished:
            return "No update information is published at the moment. If a newer version has been released, it is on the releases page."
        case .manifest(let why): return "The update information could not be used: \(why). Nothing was downloaded."
        case .signature(let why):
            return "The update's signature did not check out (\(why)), so nothing was downloaded. A newer version, if there is one, is on the releases page."
        case .gameOpen: return "Black & White is open. Close it first (it saves as it quits), then update."
        case .location(let why): return why
        case .permission(let folder):
            return "This app cannot change the apps in \(folder). If they are on a disk image or a read-only disk, copy them to your Applications folder first; otherwise allow “Black & White Settings” under System Settings, Privacy & Security, App Management."
        case .space(let need):
            return "There is not enough free space to update: about \(ByteCountFormatter.string(fromByteCount: need, countStyle: .file)) is needed while it installs."
        case .system(let why): return why
        case .integrity(let why):
            return "The download was not what was announced (\(why)), so it was thrown away and nothing was changed."
        case .archive(let why): return "The download could not be unpacked safely (\(why)). Nothing was changed."
        case .app(let why): return "The new apps did not pass their checks (\(why)). Nothing was changed."
        case .install(let why, let restored):
            return restored
                ? "The update could not be finished (\(why)). The apps you had are back as they were."
                : "The update could not be finished (\(why)), and the apps you had could not all be put back. Download the current release from the releases page."
        case .cancelled: return "Cancelled. Nothing was changed."
        }
    }

    /// Whether the releases page is worth offering as the way on.
    var offersReleasesPage: Bool {
        switch self {
        case .gameOpen, .location, .space, .cancelled, .notAvailableHere: return false
        default: return true
        }
    }
}

/// What a release's manifest says, once every field has been checked.
struct UpdateOffer: Equatable, Sendable {
    let version: ReleaseNumber
    let released: String?
    let minimumSystem: ReleaseNumber?
    let zipName: String
    let zipSize: Int64
    let zipSHA256: String
    let notes: String
}

/// The manifest as it is written (update.json).
struct UpdateManifest: Decodable {
    struct Zip: Decodable {
        let name: String
        let size: Int64
        let sha256: String
    }
    let schema: Int
    let product: String
    let version: String
    let released: String?
    let minimumSystemVersion: String?
    let zip: Zip
    let notes: String?
}

enum UpdateRules {
    static let product = "black-and-white-macos"
    static let schema = 1
    static let manifestLimit = 64 * 1024
    static let signatureLimit = 4 * 1024
    static let zipBytes: ClosedRange<Int64> = (1 << 20)...(2 << 30)
    /// The two apps an update replaces, by name, with the bundle identifier each must have.
    static let apps: [(name: String, identifier: String)] = [
        ("Black & White.app", "local.blackandwhite.native"),
        ("Black & White Settings.app", "local.blackandwhite.native.settings"),
    ]
    static let releaseKey = "BWReleaseVersion"

    static func isHex64(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    /// A file name safe to put in a URL path and a folder: letters, digits, dot, dash, underscore; ends .zip.
    static func validZipName(_ name: String) -> Bool {
        !name.contains("..") && name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,98}\.zip$"#, options: .regularExpression) != nil
    }

    static func validRepository(_ repo: String) -> Bool {
        repo.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]{0,38}/[A-Za-z0-9][A-Za-z0-9_.-]{0,98}$"#, options: .regularExpression) != nil
    }

    /// The manifest's fields, checked. Nothing in it is used as a path or a URL except the zip's name, which
    /// is restricted above, and the version, which must be a release number.
    static func offer(from manifest: Data) throws -> UpdateOffer {
        guard manifest.count <= manifestLimit else { throw UpdateError.manifest("it is larger than it should be") }
        let m: UpdateManifest
        do { m = try JSONDecoder().decode(UpdateManifest.self, from: manifest) } catch {
            throw UpdateError.manifest("it could not be read")
        }
        guard m.schema == schema else {
            throw UpdateError.manifest("it is in a form this version of the app does not know (get the new version from the releases page)")
        }
        guard m.product == product else { throw UpdateError.manifest("it is for something else") }
        guard let version = ReleaseNumber(m.version) else { throw UpdateError.manifest("its version is not a release number") }
        guard validZipName(m.zip.name) else { throw UpdateError.manifest("the zip's name is not an ordinary file name") }
        guard zipBytes.contains(m.zip.size) else { throw UpdateError.manifest("the zip's size is not believable") }
        guard isHex64(m.zip.sha256) else { throw UpdateError.manifest("the zip's checksum is not a SHA-256") }
        var minimum: ReleaseNumber?
        if let text = m.minimumSystemVersion {
            guard let n = ReleaseNumber(text) else { throw UpdateError.manifest("the macOS version it needs is not a number") }
            minimum = n
        }
        let released = m.released.flatMap { $0.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil ? $0 : nil }
        return UpdateOffer(version: version, released: released, minimumSystem: minimum, zipName: m.zip.name,
                           zipSize: m.zip.size, zipSHA256: m.zip.sha256, notes: String((m.notes ?? "").prefix(4000)))
    }

    /// What is wrong with the name of a zip entry, if anything: it must stay inside the folder it is unpacked into.
    static func entryProblem(_ name: String) -> String? {
        if name.isEmpty { return "an entry has no name" }
        if name.hasPrefix("/") { return "an entry has an absolute path (\(name))" }
        if name.contains("\0") || name.contains("\\") { return "an entry has an odd name (\(name))" }
        if name.split(separator: "/", omittingEmptySubsequences: false).contains("..") {
            return "an entry leaves the folder (\(name))"
        }
        return nil
    }

    /// A redirect is followed only to GitHub itself or the hosts it serves release files from (and, for a
    /// test feed, the same server or a folder on this Mac).
    static func redirectAllowed(_ url: URL, testBase: URL?) -> Bool {
        if let base = testBase {
            if url.isFileURL { return base.isFileURL }
            return !base.isFileURL && url.scheme == base.scheme && url.host == base.host && url.port == base.port
        }
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }

    /// The test feed named by BW_UPDATE_BASE_URL: a folder on this Mac or a server on this Mac, nothing else.
    static func testBase(from text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme else { return nil }
        if scheme == "file" { return url }
        if scheme == "http", let host = url.host, host == "127.0.0.1" || host == "localhost" || host == "::1" { return url }
        return nil
    }
}

enum UpdateTrust {
    /// A public key as the 32 raw bytes, from its base64 text.
    static func publicKey(_ text: String) -> Data? {
        guard let d = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), d.count == 32 else { return nil }
        return d
    }

    /// A signature file holds the 64-byte Ed25519 signature as base64 text.
    static func signature(fromFile data: Data) -> Data? {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let d = Data(base64Encoded: text), d.count == 64 else { return nil }
        return d
    }

    static func isValid(signature: Data, for message: Data, key: Data) -> Bool {
        guard let k = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else { return false }
        return k.isValidSignature(signature, for: message)
    }

    static func sha256Hex(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Eight bytes of the key's SHA-256, for telling keys apart in a message.
    static func fingerprint(_ key: Data) -> String {
        SHA256.hash(data: key).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// What this app was built to know about updates (its Info.plist), or why it cannot update.
struct UpdateConfig: Sendable {
    let installed: ReleaseNumber?
    let base: URL
    let publicKey: Data
    let testFeed: Bool

    var releasesPage: URL { testFeed ? base : base.appendingPathComponent("releases") }
    func latest(_ file: String) -> URL { base.appendingPathComponent("releases/latest/download/\(file)") }
    func asset(_ offer: UpdateOffer) -> URL {
        base.appendingPathComponent("releases/download/v\(offer.version)/\(offer.zipName)")
    }
    static func load() -> Result<UpdateConfig, UpdateError> {
        let info = Bundle.main.infoDictionary ?? [:]
        let installed = (info[UpdateRules.releaseKey] as? String).flatMap(ReleaseNumber.init)
        let env = ProcessInfo.processInfo.environment
        if let raw = env["BW_UPDATE_BASE_URL"], !raw.isEmpty {
            guard let base = UpdateRules.testBase(from: raw) else {
                return .failure(.notAvailableHere("BW_UPDATE_BASE_URL may only name a folder on this Mac (file:) or a server on this Mac (http://127.0.0.1)."))
            }
            guard let key = env["BW_UPDATE_PUBLIC_KEY"].flatMap(UpdateTrust.publicKey) else {
                return .failure(.notAvailableHere("BW_UPDATE_PUBLIC_KEY (base64, 32 bytes) is needed with BW_UPDATE_BASE_URL."))
            }
            return .success(UpdateConfig(installed: installed, base: base, publicKey: key, testFeed: true))
        }
        guard installed != nil, let repo = info["BWUpdateRepository"] as? String, UpdateRules.validRepository(repo),
              let keyText = info["BWUpdatePublicKey"] as? String, let key = UpdateTrust.publicKey(keyText),
              let base = URL(string: "https://github.com/\(repo)") else {
            return .failure(.notAvailableHere("This copy was built on this Mac rather than downloaded as a release, so it has no release number and does not know where to look for updates."))
        }
        return .success(UpdateConfig(installed: installed, base: base, publicKey: key, testFeed: false))
    }
}

/// The two apps an update replaces, where they are now.
struct UpdateTargets: Sendable {
    let game: URL
    let settings: URL

    @MainActor
    static func resolve() throws -> UpdateTargets {
        try UpdateService.checkNotTranslocated(Bundle.main.bundleURL)
        guard let game = Locations.gameApp else {
            throw UpdateError.location("Black & White.app was not found beside this app or in your Applications folder, so there is nothing to update.")
        }
        let settings: URL
        if let p = Locations.environment["BW_UPDATE_SETTINGS_APP"], !p.isEmpty {
            settings = URL(fileURLWithPath: p)
        } else if Bundle.main.bundleURL.pathExtension == "app" {
            settings = Bundle.main.bundleURL
        } else {
            throw UpdateError.location("This program is not running from an app, so it cannot replace itself.")
        }
        return UpdateTargets(game: game.resolvingSymlinksInPath(), settings: settings.resolvingSymlinksInPath())
    }
}

enum UpdatePhase: Sendable {
    case downloading(received: Int64, total: Int64)
    case verifying, unpacking, checking, installing
}

struct UpdateReport: Sendable {
    let version: ReleaseNumber
    let settingsApp: URL
    /// Where the apps that were replaced went (the Trash, or BW_UPDATE_BACKUP_DIR).
    let retired: [URL]
    /// Set when the replaced apps could not be moved away and were left in this hidden folder.
    let leftBehind: URL?
}

/// A log of what an update did, in the logs folder beside the game's.
final class UpdateLog: @unchecked Sendable {
    let url: URL?
    private let lock = NSLock()

    /// `file: false` keeps no file (the self-test).
    init(file keep: Bool = true) {
        guard keep else { url = nil; return }
        let dir = Locations.logs
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let file = dir.appendingPathComponent("update-\(f.string(from: Date())).log")
        url = FileManager.default.createFile(atPath: file.path, contents: nil) ? file : nil
    }

    func line(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let url, let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        try? handle.write(contentsOf: Data("\(f.string(from: Date())) \(text)\n".utf8))
    }
}

enum Tool {
    /// Runs a program and returns its exit status and everything it printed.
    static func run(_ path: String, _ args: [String]) async throws -> (status: Int32, output: String) {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                do { try p.run() } catch { cont.resume(throwing: error); return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                cont.resume(returning: (p.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
        }
    }
}

/// Follows a redirect only to where a release file can legitimately be.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let allow: @Sendable (URL) -> Bool
    private(set) var refused = false

    init(allow: @escaping @Sendable (URL) -> Bool) { self.allow = allow }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if let url = request.url, allow(url) {
            completionHandler(request)
        } else {
            refused = true
            completionHandler(nil)
        }
    }
}

/// Downloads one file to a place of its own, reporting progress, refusing a redirect to anywhere else and a
/// file larger than announced.
final class ZipDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let limit: Int64
    private let allow: @Sendable (URL) -> Bool
    private let progress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var task: URLSessionDownloadTask?

    init(destination: URL, limit: Int64, allow: @escaping @Sendable (URL) -> Bool,
         progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.limit = limit
        self.allow = allow
        self.progress = progress
    }

    func run(_ request: URLRequest) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                continuation = c
                lock.unlock()
                if Task.isCancelled { finish(CancellationError()); return }
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 30
                config.requestCachePolicy = .reloadIgnoringLocalCacheData
                let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                let t = session.downloadTask(with: request)
                lock.lock()
                task = t
                lock.unlock()
                t.resume()
            }
        } onCancel: {
            self.lock.lock()
            let t = self.task
            self.lock.unlock()
            t?.cancel()
        }
    }

    private func fail(_ error: Error) {
        lock.lock()
        if failure == nil { failure = error }
        lock.unlock()
    }

    private func finish(_ error: Error?) {
        lock.lock()
        let c = continuation
        continuation = nil
        let f = failure ?? error
        lock.unlock()
        if let f { c?.resume(throwing: f) } else { c?.resume() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit {
            fail(UpdateError.integrity("the file is larger than announced"))
            downloadTask.cancel()
            return
        }
        progress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : limit)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            fail(UpdateError.network("HTTP \(http.statusCode)"))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            fail(UpdateError.network("the download could not be kept: \(error.localizedDescription)"))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if let url = request.url, allow(url) {
            completionHandler(request)
        } else {
            fail(UpdateError.network("the server sent the download somewhere it should not go"))
            completionHandler(nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        if let error {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled {
                // a cancel we asked for because of a failure is reported as that failure (finish prefers it)
                finish(CancellationError())
            } else {
                finish(UpdateError.network(error.localizedDescription))
            }
        } else {
            finish(nil)
        }
    }
}

enum UpdateService {
    enum Outcome {
        case current(installed: ReleaseNumber?, latest: ReleaseNumber)
        case available(UpdateOffer)
    }

    // MARK: looking

    /// Reads the newest release's manifest and signature and says whether it is newer than this app.
    static func check(config: UpdateConfig, log: UpdateLog) async throws -> Outcome {
        log.line("checking \(config.latest("update.json").absoluteString)")
        let manifest = try await fetchSmall(config.latest("update.json"), limit: UpdateRules.manifestLimit, config: config)
        let signatureFile: Data
        do {
            signatureFile = try await fetchSmall(config.latest("update.json.sig"), limit: UpdateRules.signatureLimit, config: config)
        } catch UpdateError.notPublished {
            throw UpdateError.signature("the release has no signature file")
        }
        guard let signature = UpdateTrust.signature(fromFile: signatureFile) else {
            throw UpdateError.signature("the signature file is not a signature")
        }
        guard UpdateTrust.isValid(signature: signature, for: manifest, key: config.publicKey) else {
            throw UpdateError.signature("it was not made with the key built into this app")
        }
        let offer = try UpdateRules.offer(from: manifest)
        log.line("manifest ok: version \(offer.version), \(offer.zipName), \(offer.zipSize) bytes")
        if let installed = config.installed, offer.version <= installed {
            return .current(installed: installed, latest: offer.version)
        }
        return .available(offer)
    }

    static func fetchSmall(_ url: URL, limit: Int, config: UpdateConfig) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let testBase: URL? = config.testFeed ? config.base : nil
        let guardian = RedirectGuard { UpdateRules.redirectAllowed($0, testBase: testBase) }
        do {
            let (bytes, response) = try await session.bytes(for: URLRequest(url: url), delegate: guardian)
            if guardian.refused { throw UpdateError.network("the server sent the request somewhere it should not go") }
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 404 { throw UpdateError.notPublished }
                guard http.statusCode == 200 else { throw UpdateError.network("HTTP \(http.statusCode)") }
            }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > limit { throw UpdateError.manifest("it is larger than it should be") }
            }
            return data
        } catch let e as UpdateError {
            throw e
        } catch let e as URLError {
            if guardian.refused { throw UpdateError.network("the server sent the request somewhere it should not go") }
            if e.code == .fileDoesNotExist || e.code == .resourceUnavailable { throw UpdateError.notPublished }
            if e.code == .cancelled { throw UpdateError.cancelled }
            throw UpdateError.network(e.localizedDescription)
        } catch is CancellationError {
            throw UpdateError.cancelled
        } catch {
            throw UpdateError.network(error.localizedDescription)
        }
    }

    // MARK: installing

    @MainActor static func gameIsOpen() -> Bool { Game.isRunning }

    static func checkNotTranslocated(_ app: URL) throws {
        if app.path.contains("/AppTranslocation/") {
            throw UpdateError.location("macOS is running these apps from a temporary place because they were downloaded and not moved. Move Black & White and Black & White Settings to your Applications folder, open Settings from there, and try again.")
        }
    }

    static func checkLocation(_ app: URL) throws {
        try checkNotTranslocated(app)
        let parent = app.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parent) else { throw UpdateError.permission(parent) }
    }

    /// The macOS this Mac runs, as a release number.
    static var systemNumber: ReleaseNumber? {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return ReleaseNumber("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
    }

    static func checkSystem(_ offer: UpdateOffer) throws {
        if let need = offer.minimumSystem, let have = systemNumber, have < need {
            throw UpdateError.system("Version \(offer.version) needs macOS \(need) or later; this Mac has \(have).")
        }
    }

    /// Folders an earlier update left behind (hidden, named .bw-update-…) are removed when they hold nothing
    /// of the player's: one that holds a replaced app ("previous") is left alone.
    static func cleanStale(in parent: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: []) else { return }
        for item in items where item.lastPathComponent.hasPrefix(".bw-update-") {
            if fm.fileExists(atPath: item.appendingPathComponent("previous").path) { continue }
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            if Date().timeIntervalSince(modified) > 3600 { try? fm.removeItem(at: item) }
        }
    }

    static func device(of url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemNumber] as? Int
    }

    /// Free space on the disk `url` is on: the larger of what the file system says is free and what macOS says
    /// is available for something the player asked for (which also counts space it can clear). A disk image or
    /// an external drive can report 0 for the second while the first is right, so neither is trusted alone.
    /// nil when neither can be read.
    static func freeBytes(at url: URL) -> Int64? {
        var figures: [Int64] = []
        if let important = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage {
            figures.append(important)
        }
        if let free = (try? FileManager.default.attributesOfFileSystem(forPath: url.path))?[.systemFreeSize] as? NSNumber {
            figures.append(free.int64Value)
        }
        return figures.max()
    }

    /// Every file of an unpack is inside the folder it went into, and every link ends up inside its own app.
    /// The real place of a path, every link on the way followed (realpath). For a link that points at
    /// nothing, the real folder it is in plus where the link says, worked out by hand. (Foundation's own
    /// resolver drops "/private" from a path that exists and keeps it on one that does not, so two answers
    /// from it cannot be compared.)
    static func physicalPath(_ url: URL) -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        if realpath(url.path, &buffer) != nil { return String(cString: buffer) }
        guard realpath(url.deletingLastPathComponent().path, &buffer) != nil else { return url.path }
        var parts = String(cString: buffer).split(separator: "/").map(String.init)
        let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? url.lastPathComponent
        if target.hasPrefix("/") { return target }
        for piece in target.split(separator: "/", omittingEmptySubsequences: true) {
            if piece == "." { continue }
            if piece == ".." { if !parts.isEmpty { parts.removeLast() } } else { parts.append(String(piece)) }
        }
        return "/" + parts.joined(separator: "/")
    }

    static func checkTree(root: URL) throws {
        let fm = FileManager.default
        let rootPath = physicalPath(root)
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) else {
            throw UpdateError.archive("the unpacked folder cannot be read")
        }
        var count = 0
        for case let url as URL in walker {
            count += 1
            if count > 50_000 { throw UpdateError.archive("it holds too many files") }
            // where the entry itself is (its folder resolved, the entry not, so a link is judged as a link)
            let path = physicalPath(url.deletingLastPathComponent()) + "/" + url.lastPathComponent
            guard path.hasPrefix(rootPath + "/") else { throw UpdateError.archive("a file is outside the folder it was unpacked into") }
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true else { continue }
            let relative = String(path.dropFirst(rootPath.count + 1))
            let pieces = relative.split(separator: "/")
            if pieces.count == 1 { throw UpdateError.archive("a link is where an app should be (\(relative))") }
            let target = try fm.destinationOfSymbolicLink(atPath: url.path)
            if target.hasPrefix("/") { throw UpdateError.archive("a link points outside the apps (\(url.lastPathComponent))") }
            // the app this link belongs to, and where the link really ends up once every link on the way is followed
            let owner = rootPath + "/" + pieces[0]
            let landing = physicalPath(url)
            guard landing == owner || landing.hasPrefix(owner + "/") else {
                throw UpdateError.archive("a link points outside its app (\(url.lastPathComponent))")
            }
        }
    }

    /// Everything about a finished unpack that must hold before anything is replaced: names inside the
    /// folder, links that stay inside their app, and each expected app being the right one.
    static func checkUnpacked(root: URL, offer: UpdateOffer) async throws {
        let fm = FileManager.default
        try checkTree(root: root)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        for (name, identifier) in UpdateRules.apps {
            let app = root.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: app.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw UpdateError.app("\(name) is not in the download")
            }
            let plistURL = app.appendingPathComponent("Contents/Info.plist")
            guard let data = try? Data(contentsOf: plistURL),
                  let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
                throw UpdateError.app("\(name) has no readable Info.plist")
            }
            guard plist["CFBundleIdentifier"] as? String == identifier else {
                throw UpdateError.app("\(name) is not the app it should be (identifier \(plist["CFBundleIdentifier"] as? String ?? "none"))")
            }
            guard let text = plist[UpdateRules.releaseKey] as? String, let number = ReleaseNumber(text), number == offer.version else {
                throw UpdateError.app("\(name) says it is version \(plist[UpdateRules.releaseKey] as? String ?? "unknown"), not \(offer.version)")
            }
            guard let exe = plist["CFBundleExecutable"] as? String,
                  fm.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/\(exe)").path) else {
                throw UpdateError.app("\(name) has no program to run")
            }
            if let minimum = plist["LSMinimumSystemVersion"] as? String, let need = ReleaseNumber(minimum),
               let have = ReleaseNumber("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"), have < need {
                throw UpdateError.system("\(name) needs macOS \(need) or later; this Mac has \(have).")
            }
            let seal = try await Tool.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
            guard seal.status == 0 else {
                let why = seal.output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init) ?? "its code seal is broken"
                throw UpdateError.app("\(name): \(why)")
            }
        }
    }

    /// Puts `new` where `target` is and leaves what was at `target` at `new`'s old place, in one step.
    static func exchange(_ target: URL, with new: URL) throws {
        if renamex_np(target.path, new.path, 0x2) == 0 { return }
        let code = errno
        guard code == ENOTSUP || code == ENOSYS else {
            throw code == EPERM || code == EACCES
                ? UpdateError.permission(target.deletingLastPathComponent().path)
                : UpdateError.install(String(cString: strerror(code)), restored: true)
        }
        // A disk that cannot swap two folders: two renames, the first undone if the second fails.
        let hold = new.deletingLastPathComponent().appendingPathComponent(".bw-hold-\(UUID().uuidString.prefix(8))")
        guard rename(target.path, hold.path) == 0 else { throw UpdateError.install(String(cString: strerror(errno)), restored: true) }
        guard rename(new.path, target.path) == 0 else {
            let why = String(cString: strerror(errno))
            _ = rename(hold.path, target.path)
            throw UpdateError.install(why, restored: true)
        }
        _ = rename(hold.path, new.path)
    }

    /// Moves a replaced app to the Trash (or BW_UPDATE_BACKUP_DIR). Returns where it went, nil when it could not move.
    static func retire(_ old: URL, name: String, log: UpdateLog) -> URL? {
        let fm = FileManager.default
        if let backup = ProcessInfo.processInfo.environment["BW_UPDATE_BACKUP_DIR"], !backup.isEmpty {
            let dir = URL(fileURLWithPath: backup, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var dest = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: dest.path) { dest = dir.appendingPathComponent("\(Int(Date().timeIntervalSince1970)) \(name)") }
            do {
                try fm.moveItem(at: old, to: dest)
                log.line("the previous \(name) is at \(dest.path)")
                return dest
            } catch {
                log.line("the previous \(name) could not be moved to \(dest.path): \(error.localizedDescription)")
                return nil
            }
        }
        var result: NSURL?
        do {
            try fm.trashItem(at: old, resultingItemURL: &result)
            log.line("the previous \(name) is in the Trash")
            return (result as URL?) ?? old
        } catch {
            log.line("the previous \(name) could not be moved to the Trash: \(error.localizedDescription)")
            return nil
        }
    }

    /// Unpacks a zip into `folder`, which must not exist yet, after every entry name has been read: none may
    /// leave the folder. (ditto itself keeps a path inside the folder but not a link that points outside.)
    static func unpack(zip: URL, into folder: URL) async throws {
        let names = try await Tool.run("/usr/bin/zipinfo", ["-1", zip.path])
        guard names.status == 0 else { throw UpdateError.archive("the zip's list of files could not be read") }
        for name in names.output.split(separator: "\n", omittingEmptySubsequences: true) {
            if let problem = UpdateRules.entryProblem(String(name)) { throw UpdateError.archive(problem) }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let extract = try await Tool.run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path])
        guard extract.status == 0 else { throw UpdateError.archive("the zip could not be unpacked") }
    }

    /// Downloads, checks and installs `offer`. Nothing is replaced until every check has passed.
    static func install(offer: UpdateOffer, config: UpdateConfig, targets: UpdateTargets, log: UpdateLog,
                        phase: @escaping @Sendable (UpdatePhase) -> Void) async throws -> UpdateReport {
        let fm = FileManager.default
        log.line("installing \(offer.version): game app \(targets.game.path), settings app \(targets.settings.path)")
        if await gameIsOpen() { throw UpdateError.gameOpen }
        try checkLocation(targets.game)
        try checkLocation(targets.settings)
        try checkSystem(offer)

        let parent = targets.game.deletingLastPathComponent()
        cleanStale(in: parent)
        cleanStale(in: targets.settings.deletingLastPathComponent())
        let need = offer.zipSize * 4 + 200_000_000
        if let free = freeBytes(at: parent), free < need { throw UpdateError.space(need) }
        let staging = parent.appendingPathComponent(".bw-update-\(UUID().uuidString.prefix(8))")
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            throw UpdateError.permission(parent.path)
        }
        var keepStaging = false
        defer { if !keepStaging { try? fm.removeItem(at: staging) } }

        // 1. the zip, as large and as sound as the signed manifest says
        let zip = staging.appendingPathComponent(offer.zipName)
        let request = URLRequest(url: config.asset(offer))
        let testBase: URL? = config.testFeed ? config.base : nil
        let downloader = ZipDownloader(destination: zip, limit: offer.zipSize + (1 << 20),
                                       allow: { UpdateRules.redirectAllowed($0, testBase: testBase) },
                                       progress: { phase(.downloading(received: $0, total: $1)) })
        log.line("downloading \(request.url!.absoluteString)")
        phase(.downloading(received: 0, total: offer.zipSize))
        do { try await downloader.run(request) } catch is CancellationError { throw UpdateError.cancelled }
        try Task.checkCancellation()
        phase(.verifying)
        let size = (try? fm.attributesOfItem(atPath: zip.path)[.size] as? Int64) ?? -1
        guard size == offer.zipSize else {
            throw UpdateError.integrity("\(size) bytes arrived, \(offer.zipSize) were announced")
        }
        let digest = try await Task.detached { try UpdateTrust.sha256Hex(ofFile: zip) }.value
        guard digest == offer.zipSHA256 else { throw UpdateError.integrity("its SHA-256 is not the announced one") }
        log.line("the zip matches the manifest (\(digest))")

        // 2. unpacked in the hidden folder, after its entry names are read
        try Task.checkCancellation()
        phase(.unpacking)
        let unpacked = staging.appendingPathComponent("new", isDirectory: true)
        try await unpack(zip: zip, into: unpacked)
        try? fm.removeItem(at: zip)

        // 3. each new app is the one expected
        try Task.checkCancellation()
        phase(.checking)
        try await checkUnpacked(root: unpacked, offer: offer)
        log.line("the new apps passed their checks")

        // 4. the swap: the game app, then the Settings app; the first is put back if the second fails
        try Task.checkCancellation()
        phase(.installing)
        if await gameIsOpen() { throw UpdateError.gameOpen }
        let newGame = unpacked.appendingPathComponent(UpdateRules.apps[0].name)
        var newSettings = unpacked.appendingPathComponent(UpdateRules.apps[1].name)
        var beside: URL?
        defer { if let beside { try? fm.removeItem(at: beside) } }
        if device(of: targets.settings.deletingLastPathComponent()) != device(of: staging) {
            // another disk: a copy of the checked app is made beside the old one so the swap is still one step
            let folder = targets.settings.deletingLastPathComponent().appendingPathComponent(".bw-update-\(UUID().uuidString.prefix(8))")
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            beside = folder
            let copy = folder.appendingPathComponent(UpdateRules.apps[1].name)
            try fm.copyItem(at: newSettings, to: copy)
            newSettings = copy
        }
        try exchange(targets.game, with: newGame)
        log.line("the game app is replaced")
        do {
            try exchange(targets.settings, with: newSettings)
            log.line("the Settings app is replaced")
        } catch {
            let why = (error as? UpdateError)?.message ?? error.localizedDescription
            log.line("replacing the Settings app failed: \(why)")
            var restored = true
            do {
                try exchange(targets.game, with: newGame)
                log.line("the game app is back as it was")
            } catch {
                restored = false
                keepStaging = true
                log.line("putting the game app back failed: \(error.localizedDescription)")
            }
            throw UpdateError.install(why, restored: restored)
        }

        // 5. the apps that were there go to the Trash (what cannot is kept in the hidden folder, and said so)
        var retired: [URL] = []
        var left: URL?
        let previous = staging.appendingPathComponent("previous", isDirectory: true)
        for (old, name) in [(newGame, UpdateRules.apps[0].name), (newSettings, UpdateRules.apps[1].name)] {
            if let gone = retire(old, name: name, log: log) {
                retired.append(gone)
            } else {
                try? fm.createDirectory(at: previous, withIntermediateDirectories: true)
                if (try? fm.moveItem(at: old, to: previous.appendingPathComponent(name))) != nil { left = staging; keepStaging = true }
            }
        }
        log.line("done: now \(offer.version)")
        return UpdateReport(version: offer.version, settingsApp: targets.settings, retired: retired, leftBehind: left)
    }

    /// Opens the new Settings app and ends this one, which was replaced on disk while it ran.
    @MainActor static func relaunch(_ app: URL) async {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        await withCheckedContinuation { cont in
            NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, _ in cont.resume() }
        }
        NSApp.terminate(nil)
    }
}

// MARK: - Updates: the window's part

@MainActor
final class UpdateModel: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case current(installed: String?, latest: String)
        case notPublished
        case available(UpdateOffer)
        case working(text: String, fraction: Double?)
        case done(String)
        case problem(UpdateError)
    }

    @Published private(set) var state: State = .idle
    let setup: Result<UpdateConfig, UpdateError>
    private var job: Task<Void, Never>?
    private var lastOffer: UpdateOffer?

    init(setup: Result<UpdateConfig, UpdateError> = UpdateConfig.load()) { self.setup = setup }

    /// For pictures of the window: a model in a given state, with no network.
    init(preview: State, setup: Result<UpdateConfig, UpdateError>) {
        self.setup = setup
        state = preview
    }

    var config: UpdateConfig? { if case .success(let c) = setup { return c } else { return nil } }

    var versionText: String {
        switch setup {
        case .success(let c): return c.installed.map { "Version \($0)" } ?? "Built on this Mac (no release number)"
        case .failure: return "Built on this Mac (no release number)"
        }
    }

    var note: String {
        let host = config?.base.host ?? "the releases page"
        return "Looks at \(host) when you press the button, and only then. Nothing is installed unless you press Update. The apps you have now go to the Trash; your saved games and settings are not touched."
    }

    var isBusy: Bool {
        switch state {
        case .checking, .working, .done: return true
        default: return false
        }
    }

    func availableLine(_ offer: UpdateOffer) -> String {
        let size = ByteCountFormatter.string(fromByteCount: offer.zipSize, countStyle: .file)
        let when = offer.released.map { ", released \($0)" } ?? ""
        return "Version \(offer.version) is available (\(size)\(when))."
    }

    var buttonTitle: String {
        if case .available(let offer) = state { return "Update to \(offer.version)" }
        return "Check for Updates"
    }

    func buttonEnabled(gameRunning: Bool) -> Bool {
        guard config != nil, !isBusy else { return false }
        if case .available = state { return !gameRunning }
        return true
    }

    func primaryAction() {
        if case .available(let offer) = state { install(offer) } else { check() }
    }

    func cancel() { job?.cancel() }

    func openReleasesPage() {
        if let url = config?.releasesPage { NSWorkspace.shared.open(url) }
    }

    func check() {
        guard let config, !isBusy else { return }
        state = .checking
        let log = UpdateLog()
        job = Task { [weak self] in
            do {
                switch try await UpdateService.check(config: config, log: log) {
                case .current(let installed, let latest):
                    self?.state = .current(installed: installed?.description, latest: latest.description)
                case .available(let offer):
                    self?.lastOffer = offer
                    do {
                        try UpdateService.checkSystem(offer)
                        self?.state = .available(offer)
                    } catch {
                        // newer, but not for this Mac: said now, rather than after a download
                        self?.state = .problem((error as? UpdateError) ?? .system("This Mac cannot run the new version."))
                    }
                }
            } catch UpdateError.notPublished {
                log.line("no update information is published")
                self?.state = .notPublished
            } catch {
                let e = (error as? UpdateError) ?? UpdateError.network(error.localizedDescription)
                log.line("check failed: \(e.message)")
                self?.state = .problem(e)
            }
        }
    }

    func install(_ offer: UpdateOffer) {
        guard let config, !isBusy else { return }
        state = .working(text: "Starting…", fraction: nil)
        let log = UpdateLog()
        job = Task { [weak self] in
            do {
                let targets = try UpdateTargets.resolve()
                let report = try await UpdateService.install(offer: offer, config: config, targets: targets, log: log) { phase in
                    Task { @MainActor in self?.show(phase) }
                }
                self?.state = .done(report.version.description)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await UpdateService.relaunch(report.settingsApp)
            } catch is CancellationError {
                log.line("cancelled")
                self?.state = .available(offer)
            } catch UpdateError.cancelled {
                log.line("cancelled")
                self?.state = .available(offer)
            } catch {
                let e = (error as? UpdateError) ?? UpdateError.install(error.localizedDescription, restored: true)
                log.line("update failed: \(e.message)")
                self?.state = .problem(e)
            }
        }
    }

    private func show(_ phase: UpdatePhase) {
        guard case .working = state else { return }
        switch phase {
        case .downloading(let received, let total):
            let f = total > 0 ? min(1, Double(received) / Double(total)) : nil
            let fmt = { (n: Int64) in ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
            state = .working(text: "Downloading… \(fmt(received)) of \(fmt(total))", fraction: f)
        case .verifying: state = .working(text: "Checking the download…", fraction: nil)
        case .unpacking: state = .working(text: "Unpacking…", fraction: nil)
        case .checking: state = .working(text: "Checking the new apps…", fraction: nil)
        case .installing: state = .working(text: "Installing…", fraction: nil)
        }
    }
}

struct UpdatesSection: View {
    @ObservedObject var model: UpdateModel
    let gameRunning: Bool

    var body: some View {
        Section("Updates") {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Black & White for Mac")
                    Text(model.versionText).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.buttonTitle) { model.primaryAction() }
                    .disabled(!model.buttonEnabled(gameRunning: gameRunning))
            }
            status
            if model.config != nil { Text(model.note).font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var status: some View {
        switch model.state {
        case .idle:
            if case .failure(let why) = model.setup {
                Text(why.message).font(.caption).foregroundStyle(.secondary)
            } else if gameRunning {
                Text("Black & White is open. Close it before updating.").font(.caption).foregroundStyle(.secondary)
            }
        case .checking:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking for a newer version…") }
        case .current(let installed, let latest):
            if let installed, ReleaseNumber(installed) != ReleaseNumber(latest) {
                Text("You have \(installed); the newest release is \(latest). Nothing to update.")
            } else {
                Text("You have the newest version (\(latest)).")
            }
        case .notPublished:
            VStack(alignment: .leading, spacing: 6) {
                Text(UpdateError.notPublished.message)
                Button("Open the Releases Page") { model.openReleasesPage() }
            }
        case .available(let offer):
            VStack(alignment: .leading, spacing: 6) {
                Text(model.availableLine(offer))
                if gameRunning { Text("Black & White is open. Close it before updating.").font(.caption).foregroundStyle(.secondary) }
                if !offer.notes.isEmpty {
                    DisclosureGroup("What's new") {
                        Text(offer.notes).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        case .working(let text, let fraction):
            VStack(alignment: .leading, spacing: 6) {
                if let fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
                HStack {
                    Text(text)
                    Spacer()
                    if fraction != nil { Button("Cancel") { model.cancel() } }
                }
            }
        case .done(let version):
            Label("Updated to \(version). This window reopens in a moment.", systemImage: "checkmark.circle")
        case .problem(let error):
            VStack(alignment: .leading, spacing: 6) {
                Label(error.message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                if error.offersReleasesPage { Button("Open the Releases Page") { model.openReleasesPage() } }
            }
        }
    }
}

// MARK: - Updates: without a window

/// Lines for a script, one `name=value` each, written from any thread.
enum UpdateConsole {
    private static let lock = NSLock()
    static func say(_ s: String) {
        lock.lock()
        defer { lock.unlock() }
        FileHandle.standardOutput.write(Data((s + "\n").utf8))
    }
}

extension Command {
    /// Runs `body` while the main run loop keeps turning, the way restartGame waits for the game. With
    /// `interruptible`, Ctrl-C cancels the work instead of ending the program in the middle of it.
    static func waiting(interruptible: Bool = false, _ body: @escaping @MainActor () async -> Int32) -> Int32 {
        final class Box { var finished = false; var code: Int32 = 0 }
        let box = Box()
        let task = Task { @MainActor in
            box.code = await body()
            box.finished = true
        }
        var interrupt: DispatchSourceSignal?
        if interruptible {
            signal(SIGINT, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
            source.setEventHandler { task.cancel() }
            source.resume()
            interrupt = source
        }
        while !box.finished { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
        interrupt?.cancel()
        return box.code
    }

    /// --update-info: what this app knows about updates. Always exits 0; `update=` says whether it can.
    static func updateInfo() -> Int32 {
        switch UpdateConfig.load() {
        case .success(let c):
            say("installed=\(c.installed?.description ?? "none")")
            say("update=available")
            say("feed=\(c.testFeed ? "test" : "releases")")
            say("source=\(c.releasesPage.absoluteString)")
            say("key=\(UpdateTrust.fingerprint(c.publicKey))")
        case .failure(let why):
            let installed = (Bundle.main.infoDictionary?[UpdateRules.releaseKey] as? String) ?? "none"
            say("installed=\(installed)")
            say("update=unavailable")
            say("why=\(why.message)")
        }
        return 0
    }

    /// --update-check and --update: look, and for --update also install what is found.
    static func updateRun(install: Bool) -> Int32 {
        waiting(interruptible: true) {
            let log = UpdateLog()
            switch UpdateConfig.load() {
            case .failure(let why):
                say("result=unavailable")
                say("error=\(why.message)")
                return 1
            case .success(let config):
                say("installed=\(config.installed?.description ?? "none")")
                do {
                    switch try await UpdateService.check(config: config, log: log) {
                    case .current(_, let latest):
                        say("result=current")
                        say("latest=\(latest)")
                        return 0
                    case .available(let offer):
                        say("latest=\(offer.version)")
                        say("zip=\(offer.zipName)")
                        say("size=\(offer.zipSize)")
                        say("sha256=\(offer.zipSHA256)")
                        if let released = offer.released { say("released=\(released)") }
                        guard install else { say("result=newer"); return 0 }
                        let targets = try UpdateTargets.resolve()
                        final class Mark: @unchecked Sendable { var percent = -1 }
                        let mark = Mark()
                        let report = try await UpdateService.install(offer: offer, config: config, targets: targets, log: log) { phase in
                            switch phase {
                            case .downloading(let received, let total):
                                let pct = Int(Double(received) / Double(max(total, 1)) * 10) * 10
                                if pct != mark.percent { mark.percent = pct; UpdateConsole.say("phase=downloading \(pct)%") }
                            case .verifying: UpdateConsole.say("phase=verifying")
                            case .unpacking: UpdateConsole.say("phase=unpacking")
                            case .checking: UpdateConsole.say("phase=checking")
                            case .installing: UpdateConsole.say("phase=installing")
                            }
                        }
                        say("result=updated")
                        say("updated=\(report.version)")
                        for url in report.retired { say("previous=\(url.path)") }
                        if let left = report.leftBehind { say("left-behind=\(left.path)") }
                        if let url = log.url { say("log=\(url.path)") }
                        return 0
                    }
                } catch {
                    let e = (error as? UpdateError) ?? UpdateError.network(error.localizedDescription)
                    if case .notPublished = e { say("result=not-published"); return 0 }
                    if case .cancelled = e { log.line("cancelled"); say("result=cancelled"); say("error=\(e.message)"); return 1 }
                    log.line("failed: \(e.message)")
                    say("result=error")
                    say("error=\(e.message)")
                    if let url = log.url { say("log=\(url.path)") }
                    return 1
                }
            }
        }
    }

    /// What --snapshot can draw: the whole window, or its Updates section in one state.
    static func snapshotView(_ name: String) -> (view: AnyView, size: CGSize)? {
        let page = URL(string: "https://github.com/AOJ222/Mac-and-White")!
        let installed = ReleaseNumber("0.4.0")
        let ready: Result<UpdateConfig, UpdateError> = .success(
            UpdateConfig(installed: installed, base: page, publicKey: Data(repeating: 1, count: 32), testFeed: false))
        let dev: Result<UpdateConfig, UpdateError> = .failure(
            .notAvailableHere("This copy was built on this Mac rather than downloaded as a release, so it has no release number and does not know where to look for updates."))
        let offer = UpdateOffer(version: ReleaseNumber("0.5.0")!, released: "2026-11-30", minimumSystem: nil,
                                zipName: "Black-and-White-macOS-v0.5.0.zip", zipSize: 138_412_032, zipSHA256: String(repeating: "ab", count: 32),
                                notes: "Saved games can be renamed and deleted from the game's menu.\nThe window and full screen behave the way other Mac apps do.")
        func section(_ state: UpdateModel.State, setup: Result<UpdateConfig, UpdateError>? = nil, running: Bool = false,
                     height: CGFloat) -> (view: AnyView, size: CGSize) {
            let model = UpdateModel(preview: state, setup: setup ?? ready)
            let view = Form { UpdatesSection(model: model, gameRunning: running) }.formStyle(.grouped).frame(width: 600, height: height)
            return (AnyView(view), CGSize(width: 600, height: height))
        }
        switch name {
        case "window":
            return (AnyView(SettingsView(updates: UpdateModel(preview: .idle, setup: ready))), CGSize(width: 600, height: 720))
        case "window-tall":
            return (AnyView(SettingsView(updates: UpdateModel(preview: .available(offer), setup: ready), height: 1150)), CGSize(width: 600, height: 1150))
        case "idle": return section(.idle, height: 175)
        case "checking": return section(.checking, height: 200)
        case "current": return section(.current(installed: "0.4.0", latest: "0.4.0"), height: 200)
        case "available": return section(.available(offer), height: 270)
        case "available-game-open": return section(.available(offer), running: true, height: 300)
        case "downloading": return section(.working(text: "Downloading… 62.3 MB of 138.4 MB", fraction: 0.45), height: 225)
        case "installing": return section(.working(text: "Installing…", fraction: nil), height: 225)
        case "done": return section(.done("0.5.0"), height: 200)
        case "not-published": return section(.notPublished, height: 235)
        case "unavailable": return section(.idle, setup: dev, height: 190)
        case "problem-signature": return section(.problem(.signature("it was not made with the key built into this app")), height: 270)
        case "problem-network": return section(.problem(.network("The Internet connection appears to be offline.")), height: 235)
        case "problem-permission": return section(.problem(.permission("/Applications")), height: 275)
        case "problem-restored": return section(.problem(.install("the Settings app could not be replaced", restored: true)), height: 250)
        default: return nil
        }
    }

    /// --snapshot FILE.png [STATE] [dark]: the window or one state of its Updates section as a picture, drawn
    /// off screen (for the notes; it opens nothing the player can see).
    static func snapshot(_ args: [String]) -> Int32 {
        guard let path = args.first else { return fail("usage: --snapshot FILE.png [window|window-tall|idle|checking|current|available|available-game-open|downloading|installing|done|not-published|unavailable|problem-signature|problem-network|problem-permission|problem-restored] [dark]") }
        let name = args.dropFirst().first(where: { $0 != "dark" }) ?? "window"
        guard let (view, size) = snapshotView(name) else { return fail("unknown picture \(name)") }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: args.contains("dark") ? .darkAqua : .aqua)
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        for _ in 0..<4 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        }
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return fail("no picture could be made") }
        rep.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return fail("no picture could be made") }
        do { try png.write(to: URL(fileURLWithPath: path)) } catch { return fail("\(path) could not be written") }
        say("wrote \(path) (\(Int(size.width * scale)) x \(Int(size.height * scale)))")
        return 0
    }

    /// --update-inspect ZIP VERSION: whether this app would accept ZIP as release VERSION, by the same
    /// unpacking and checks an update makes after the download (nothing is installed or kept). For the
    /// person making a release, before it is published.
    static func updateInspect(_ args: [String]) -> Int32 {
        guard args.count == 2, let version = ReleaseNumber(args[1]) else { return fail("usage: --update-inspect ZIP VERSION") }
        return waiting {
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory.appendingPathComponent("bw-update-inspect-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: scratch) }
            let zip = URL(fileURLWithPath: args[0])
            let offer = UpdateOffer(version: version, released: nil, minimumSystem: nil, zipName: zip.lastPathComponent,
                                    zipSize: 0, zipSHA256: "", notes: "")
            do {
                let folder = scratch.appendingPathComponent("new", isDirectory: true)
                try await UpdateService.unpack(zip: zip, into: folder)
                try await UpdateService.checkUnpacked(root: folder, offer: offer)
                say("inspect=ok")
                return 0
            } catch {
                say("inspect=refused")
                say("error=\((error as? UpdateError)?.message ?? error.localizedDescription)")
                return 1
            }
        }
    }

    /// --update-verify MANIFEST SIGNATURE: whether the manifest was signed with the key in this app.
    static func updateVerify(_ args: [String]) -> Int32 {
        guard args.count == 2 else { return fail("usage: --update-verify update.json update.json.sig") }
        guard case .success(let config) = UpdateConfig.load() else {
            say("signature=unchecked")
            return fail("this app has no update key to check with")
        }
        guard let manifest = FileManager.default.contents(atPath: args[0]),
              let signatureFile = FileManager.default.contents(atPath: args[1]) else { return fail("the files could not be read") }
        guard let signature = UpdateTrust.signature(fromFile: signatureFile),
              UpdateTrust.isValid(signature: signature, for: manifest, key: config.publicKey) else {
            say("signature=invalid")
            return 1
        }
        say("signature=valid")
        say("key=\(UpdateTrust.fingerprint(config.publicKey))")
        do {
            let offer = try UpdateRules.offer(from: manifest)
            say("version=\(offer.version)")
            say("zip=\(offer.zipName)")
            say("size=\(offer.zipSize)")
            say("sha256=\(offer.zipSHA256)")
            return 0
        } catch {
            say("manifest=\((error as? UpdateError)?.message ?? "unreadable")")
            return 1
        }
    }
}

// MARK: - Updates: self-test

@MainActor
enum UpdateSelfTest {
    static func hex(_ s: String) -> Data {
        var d = Data()
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            d.append(UInt8(s[i..<j], radix: 16)!)
            i = j
        }
        return d
    }

    static func manifest(version: String = "0.5.0", name: String = "Black-and-White-macOS-v0.5.0.zip",
                         size: String = "136000000", sha: String = String(repeating: "ab", count: 32),
                         schema: Int = 1, product: String = "black-and-white-macos", notes: String = "Fixes.") -> Data {
        Data("""
        {"schema":\(schema),"product":"\(product)","version":"\(version)","released":"2026-11-30","minimumSystemVersion":"27.0",\
        "zip":{"name":"\(name)","size":\(size),"sha256":"\(sha)"},"notes":"\(notes)"}
        """.utf8)
    }

    static func offerError(_ data: Data) -> String {
        do { _ = try UpdateRules.offer(from: data); return "accepted" } catch let e as UpdateError {
            if case .manifest = e { return "manifest" }
            return "other"
        } catch { return "other" }
    }

    static func treeResult(_ build: (URL, FileManager) throws -> Void) -> String {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("bw-update-tree-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try build(root, fm)
            try UpdateService.checkTree(root: root)
            return "ok"
        } catch let e as UpdateError {
            if case .archive = e { return "refused: " + e.message }
            return "other"
        } catch { return "other" }
    }

    static func run() {
        let say = SelfTest.check

        // release numbers
        let n = { (s: String) in ReleaseNumber(s) }
        say(n("0.4.0") != nil && n("0.4") == n("0.4.0") && n("0.4.1")! > n("0.4.0")! && n("0.10.0")! > n("0.9.9")!
                && n("1.0.0")! > n("0.99.99")! && n("0.4.0.1")! > n("0.4.0")! && !(n("0.4.0")! < n("0.4")!),
            "release numbers compare by their numbers, and 0.4 is 0.4.0")
        say(Set([n("0.4")!, n("0.4.0")!, n("0.4.0.0")!]).count == 1, "equal release numbers are one value in a set")
        say(["", "v0.4", "0.4-beta", "1..2", "1.2.3.4.5", "-1", "1.2 ", " 1", "١.٢", "1234567.0", "0.4.x", ".1", "1."]
                .allSatisfy { n($0) == nil },
            "anything that is not one to four plain numbers is not a release number")

        // the signature scheme, against the published test vectors (RFC 8032, section 7.1) and against CryptoKit
        let sk1 = hex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
        let pk1 = hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
        let sig1 = hex("e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
                       + "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
        let pk2 = hex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
        let sig2 = hex("92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")
        // (CryptoKit signs with a little randomness, so its signature of the empty message is not byte for byte
        // the RFC's; what must hold is that the key it derives is the RFC's and that what it signs verifies)
        let derived = try? Curve25519.Signing.PrivateKey(rawRepresentation: sk1)
        let own = try? derived?.signature(for: Data())
        say(derived?.publicKey.rawRepresentation == pk1 && own.map { UpdateTrust.isValid(signature: $0, for: Data(), key: pk1) } == true,
            "CryptoKit derives the first RFC 8032 test public key from its secret key, and what it signs verifies")
        say(UpdateTrust.isValid(signature: sig1, for: Data(), key: pk1)
                && UpdateTrust.isValid(signature: sig2, for: Data([0x72]), key: pk2),
            "the published test signatures verify")
        var flipped = sig1
        flipped[10] ^= 1
        say(!UpdateTrust.isValid(signature: flipped, for: Data(), key: pk1)
                && !UpdateTrust.isValid(signature: sig1, for: Data([0]), key: pk1)
                && !UpdateTrust.isValid(signature: sig1, for: Data(), key: pk2)
                && !UpdateTrust.isValid(signature: Data(sig1.dropLast()), for: Data(), key: pk1)
                && !UpdateTrust.isValid(signature: sig1, for: Data(), key: Data(repeating: 0, count: 31)),
            "a changed signature, message, key or length does not verify")
        say(UpdateTrust.publicKey(pk1.base64EncodedString()) == pk1 && UpdateTrust.publicKey("not base64") == nil
                && UpdateTrust.publicKey(Data(repeating: 1, count: 31).base64EncodedString()) == nil
                && UpdateTrust.signature(fromFile: Data((sig1.base64EncodedString() + "\n").utf8)) == sig1
                && UpdateTrust.signature(fromFile: Data("AAAA".utf8)) == nil,
            "keys and signatures are read from base64 text and nothing of another size")

        // what a manifest may say
        say(offerError(manifest()) == "accepted", "a well-formed manifest is accepted")
        let faults: [(String, Data)] = [
            ("another schema", manifest(schema: 2)),
            ("another product", manifest(product: "something-else")),
            ("a version that is not a number", manifest(version: "v0.5.0")),
            ("a zip name that climbs out of its folder", manifest(name: "../Black-and-White.zip")),
            ("a zip name with a folder in it", manifest(name: "x/Black-and-White.zip")),
            ("a zip name that is not a zip", manifest(name: "Black-and-White.dmg")),
            ("a zip name with a space", manifest(name: "Black and White.zip")),
            ("a zero size", manifest(size: "0")),
            ("a negative size", manifest(size: "-5")),
            ("a size of terabytes", manifest(size: "9000000000000")),
            ("a short checksum", manifest(sha: "abcd")),
            ("a capital-letter checksum", manifest(sha: String(repeating: "AB", count: 32))),
            ("no JSON at all", Data("hello".utf8)),
            ("too many bytes", manifest(notes: String(repeating: "x", count: 70_000))),
        ]
        for (what, data) in faults { say(offerError(data) == "manifest", "a manifest with \(what) is refused") }
        say((try? UpdateRules.offer(from: manifest(notes: String(repeating: "n", count: 5000))))?.notes.count == 4000,
            "the notes are cut at 4000 characters")

        // names of zip entries
        say(UpdateRules.entryProblem("Black & White.app/Contents/Info.plist") == nil
                && UpdateRules.entryProblem("Black & White.app/") == nil
                && UpdateRules.entryProblem("../x") != nil && UpdateRules.entryProblem("a/../../x") != nil
                && UpdateRules.entryProblem("/etc/hosts") != nil && UpdateRules.entryProblem("a\\b") != nil
                && UpdateRules.entryProblem("") != nil && UpdateRules.entryProblem("a/./b..c") == nil,
            "a zip entry must stay inside the folder it is unpacked into")

        // where a download may be sent
        let u = { (s: String) in URL(string: s)! }
        say(UpdateRules.redirectAllowed(u("https://github.com/x/y"), testBase: nil)
                && UpdateRules.redirectAllowed(u("https://objects.githubusercontent.com/z"), testBase: nil)
                && UpdateRules.redirectAllowed(u("https://release-assets.githubusercontent.com/z"), testBase: nil),
            "a download may be sent to GitHub and its release-file hosts")
        say(!UpdateRules.redirectAllowed(u("http://github.com/x"), testBase: nil)
                && !UpdateRules.redirectAllowed(u("https://example.com/x"), testBase: nil)
                && !UpdateRules.redirectAllowed(u("https://github.com.example.com/x"), testBase: nil)
                && !UpdateRules.redirectAllowed(u("https://evilgithub.com/x"), testBase: nil)
                && !UpdateRules.redirectAllowed(u("https://githubusercontent.com.example.com/x"), testBase: nil)
                && !UpdateRules.redirectAllowed(u("file:///etc/hosts"), testBase: nil)
                && !UpdateRules.redirectAllowed(u("ftp://github.com/x"), testBase: nil),
            "and nowhere else: not plain http, not a look-alike name, not a file")
        let fileBase = u("file:///tmp/feed"), webBase = u("http://127.0.0.1:8123")
        say(UpdateRules.redirectAllowed(u("file:///tmp/feed/x"), testBase: fileBase)
                && !UpdateRules.redirectAllowed(u("https://github.com/x"), testBase: fileBase)
                && UpdateRules.redirectAllowed(u("http://127.0.0.1:8123/x"), testBase: webBase)
                && !UpdateRules.redirectAllowed(u("http://127.0.0.1:9/x"), testBase: webBase)
                && !UpdateRules.redirectAllowed(u("file:///tmp/x"), testBase: webBase),
            "a test feed may send a download only to itself")
        say(UpdateRules.testBase(from: "file:///tmp/feed") != nil && UpdateRules.testBase(from: "http://127.0.0.1:8123") != nil
                && UpdateRules.testBase(from: "http://localhost:8123") != nil
                && UpdateRules.testBase(from: "http://example.com") == nil && UpdateRules.testBase(from: "https://127.0.0.1") == nil
                && UpdateRules.testBase(from: "https://github.com/x/y") == nil && UpdateRules.testBase(from: "") == nil
                && UpdateRules.testBase(from: "ftp://127.0.0.1") == nil,
            "a test feed can only be a folder on this Mac or a plain-http server on this Mac")
        say(UpdateRules.validZipName("Black-and-White-macOS-v0.5.0.zip") && !UpdateRules.validZipName(".zip")
                && !UpdateRules.validZipName("a..b.zip") && !UpdateRules.validZipName("-x.zip")
                && UpdateRules.validRepository("AOJ222/Mac-and-White") && !UpdateRules.validRepository("a/b/c")
                && !UpdateRules.validRepository("../x") && !UpdateRules.validRepository("x y/z"),
            "zip names and the releases repository are plain names")
        let sample = UpdateConfig(installed: n("0.4.0"), base: u("https://github.com/AOJ222/Mac-and-White"),
                                  publicKey: pk1, testFeed: false)
        let sampleOffer = try! UpdateRules.offer(from: manifest())
        say(sample.latest("update.json").absoluteString == "https://github.com/AOJ222/Mac-and-White/releases/latest/download/update.json"
                && sample.asset(sampleOffer).absoluteString == "https://github.com/AOJ222/Mac-and-White/releases/download/v0.5.0/Black-and-White-macOS-v0.5.0.zip"
                && sample.releasesPage.absoluteString == "https://github.com/AOJ222/Mac-and-White/releases",
            "the addresses an update uses are the project's releases page")

        // what an unpacked download may hold
        say(treeResult { root, fm in
                try fm.createDirectory(at: root.appendingPathComponent("A.app/Contents/Frameworks/X.framework/Versions/1"), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: root.appendingPathComponent("A.app/Contents/Frameworks/X.framework/Versions/Current").path,
                                          withDestinationPath: "1")
                try fm.createSymbolicLink(atPath: root.appendingPathComponent("A.app/Contents/Frameworks/X.framework/X").path,
                                          withDestinationPath: "Versions/Current/X")
            } == "ok", "links that stay inside their app are fine")
        say(treeResult { root, fm in
                try fm.createDirectory(at: root.appendingPathComponent("A.app/Contents"), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: root.appendingPathComponent("A.app/Contents/gone").path, withDestinationPath: "../nothing/here")
            } == "ok", "a link to something that is not there, inside its app, is fine")
        say(treeResult { root, fm in
                try fm.createDirectory(at: root.appendingPathComponent("A.app/Contents"), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: root.appendingPathComponent("A.app/Contents/gone").path, withDestinationPath: "../../outside/x")
            }.contains("outside its app"), "a link to something that is not there, outside its app, is refused")
        say(treeResult { root, fm in
                try fm.createDirectory(at: root.appendingPathComponent("A.app"), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: root.appendingPathComponent("A.app/out").path, withDestinationPath: "/etc/hosts")
            }.contains("outside the apps"), "a link to an absolute path is refused")
        say(treeResult { root, fm in
                try fm.createDirectory(at: root.appendingPathComponent("A.app/Contents"), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: root.appendingPathComponent("A.app/Contents/up").path, withDestinationPath: "../..")
            }.contains("outside its app"), "a link that climbs out of its app is refused")
        say(treeResult { root, fm in
                try fm.createDirectory(at: root.appendingPathComponent("A.app/deep/er"), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: root.appendingPathComponent("A.app/hop").path, withDestinationPath: "deep/er")
                try fm.createSymbolicLink(atPath: root.appendingPathComponent("A.app/deep/er/up").path, withDestinationPath: "../../..")
            }.contains("outside its app"), "a link that climbs out through another link is refused")
        say(treeResult { root, fm in
                try fm.createDirectory(at: root.appendingPathComponent("B.app"), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: root.appendingPathComponent("A.app").path, withDestinationPath: "B.app")
            }.contains("where an app should be"), "a link where an app should be is refused")
        say(treeResult { root, fm in
                try fm.createDirectory(at: root.appendingPathComponent("A.app"), withIntermediateDirectories: true)
                try fm.createDirectory(at: root.appendingPathComponent("B.app"), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: root.appendingPathComponent("A.app/other").path, withDestinationPath: "../B.app")
            }.contains("outside its app"), "a link from one app into another is refused")

        // the swap
        let fm = FileManager.default
        let area = fm.temporaryDirectory.appendingPathComponent("bw-update-swap-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? fm.removeItem(at: area) }
        let oldApp = area.appendingPathComponent("old.app"), newApp = area.appendingPathComponent("new.app")
        try? fm.createDirectory(at: oldApp, withIntermediateDirectories: true)
        try? fm.createDirectory(at: newApp, withIntermediateDirectories: true)
        try? Data("old".utf8).write(to: oldApp.appendingPathComponent("v"))
        try? Data("new".utf8).write(to: newApp.appendingPathComponent("v"))
        var swapped = false
        do { try UpdateService.exchange(oldApp, with: newApp); swapped = true } catch { swapped = false }
        say(swapped && (try? String(contentsOf: oldApp.appendingPathComponent("v"), encoding: .utf8)) == "new"
                && (try? String(contentsOf: newApp.appendingPathComponent("v"), encoding: .utf8)) == "old",
            "the swap puts the new app in place and leaves the old one where the new one was, in one step")
        var refused = false
        do { try UpdateService.exchange(oldApp, with: area.appendingPathComponent("nothing.app")) } catch { refused = true }
        say(refused && (try? String(contentsOf: oldApp.appendingPathComponent("v"), encoding: .utf8)) == "new",
            "a swap with something that is not there fails and changes nothing")

        // free space: read from the file system as well as from macOS's "available for important use" figure
        say((UpdateService.freeBytes(at: area) ?? 0) > 0, "free space on an ordinary disk is read, and is more than nothing")

        // looking for an update: a signed folder feed, every answer a check can give
        let done = Command.waiting {
            await feed()
            return 0
        }
        say(done == 0, "the feed checks ran")
    }

    static func feed() async {
        let say = SelfTest.check
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("bw-update-feed-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let dir = base.appendingPathComponent("releases/latest/download", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let key = Curve25519.Signing.PrivateKey()
        let stranger = Curve25519.Signing.PrivateKey()

        func publish(_ manifest: Data, signedBy signer: Curve25519.Signing.PrivateKey?, signature: String? = nil) {
            try? manifest.write(to: dir.appendingPathComponent("update.json"))
            let sigURL = dir.appendingPathComponent("update.json.sig")
            if let signature {
                try? Data(signature.utf8).write(to: sigURL)
            } else if let signer, let sig = try? signer.signature(for: manifest) {
                try? Data((sig.base64EncodedString() + "\n").utf8).write(to: sigURL)
            } else {
                try? fm.removeItem(at: sigURL)
            }
        }

        func look(installed: String?) async -> String {
            let config = UpdateConfig(installed: installed.flatMap { ReleaseNumber($0) }, base: base,
                                      publicKey: key.publicKey.rawRepresentation, testFeed: true)
            do {
                switch try await UpdateService.check(config: config, log: UpdateLog(file: false)) {
                case .available(let offer): return "available \(offer.version)"
                case .current(_, let latest): return "current \(latest)"
                }
            } catch let e as UpdateError {
                switch e {
                case .notPublished: return "not-published"
                case .signature: return "signature"
                case .manifest: return "manifest"
                default: return "other: \(e.message)"
                }
            } catch { return "other: \(error)" }
        }

        say(await look(installed: "0.4.0") == "not-published", "a release that publishes nothing is \"nothing published\", not an error")
        publish(manifest(version: "0.5.0"), signedBy: key)
        say(await look(installed: "0.4.0") == "available 0.5.0", "a newer signed release is offered")
        say(await look(installed: nil) == "available 0.5.0", "a copy without a release number is offered any signed release")
        publish(manifest(version: "0.4.0"), signedBy: key)
        say(await look(installed: "0.4.0") == "current 0.4.0", "the same release is up to date")
        publish(manifest(version: "0.3.9"), signedBy: key)
        say(await look(installed: "0.4.0") == "current 0.3.9", "an older release is never offered")
        publish(manifest(version: "0.4"), signedBy: key)
        say(await look(installed: "0.4.0") == "current 0.4", "0.4 and 0.4.0 are the same release")
        publish(manifest(version: "0.5.0"), signedBy: stranger)
        say(await look(installed: "0.4.0") == "signature", "a manifest signed with another key is refused")
        publish(manifest(version: "0.5.0"), signedBy: nil)
        say(await look(installed: "0.4.0") == "signature", "a manifest with no signature file is refused")
        publish(manifest(version: "0.5.0"), signedBy: key, signature: "AAAA")
        say(await look(installed: "0.4.0") == "signature", "a signature file that is not a signature is refused")
        publish(manifest(version: "0.5.0"), signedBy: key)
        let tampered = Data(String(decoding: manifest(version: "0.5.0"), as: UTF8.self).replacingOccurrences(of: "0.5.0", with: "9.9.9").utf8)
        try? tampered.write(to: dir.appendingPathComponent("update.json"))
        say(await look(installed: "0.4.0") == "signature", "a manifest changed after it was signed is refused")
        publish(manifest(schema: 2), signedBy: key)
        say(await look(installed: "0.4.0") == "manifest", "a signed manifest in a form this app does not know is refused, with a reason")
        publish(manifest(name: "../Black-and-White.zip"), signedBy: key)
        say(await look(installed: "0.4.0") == "manifest", "a signed manifest naming a file outside the release is refused")
        publish(manifest(notes: String(repeating: "x", count: 70_000)), signedBy: key)
        say(await look(installed: "0.4.0") == "manifest", "a signed manifest that is far too large is refused")
    }
}

// MARK: - Start

@main
struct Entry {
    @MainActor
    static func main() {
        if let code = Command.run(Array(CommandLine.arguments.dropFirst())) { exit(code) }
        SettingsApp.main()
    }
}
