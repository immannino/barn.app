import AppKit
import Carbon.HIToolbox
import Combine
import ServiceManagement

/// A global shortcut: virtual key code + Carbon modifier flags.
struct KeyCombo: Codable, Equatable {
    var keyCode: Int
    var modifiers: Int

    static let switcherDefault = KeyCombo(keyCode: kVK_Space, modifiers: controlKey | optionKey)
    static let deckDefault = KeyCombo(keyCode: kVK_ANSI_D, modifiers: controlKey | optionKey)

    init(keyCode: Int, modifiers: Int) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods = 0
        if flags.contains(.command) { mods |= cmdKey }
        if flags.contains(.option) { mods |= optionKey }
        if flags.contains(.control) { mods |= controlKey }
        if flags.contains(.shift) { mods |= shiftKey }
        let isFunctionKey = Self.functionKeys[Int(event.keyCode)] != nil
        // Plain letters would hijack typing everywhere; require a real modifier.
        guard isFunctionKey || mods & (cmdKey | optionKey | controlKey) != 0 else { return nil }
        self.init(keyCode: Int(event.keyCode), modifiers: mods)
    }

    var display: String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey != 0 { s += "⌥" }
        if modifiers & shiftKey != 0 { s += "⇧" }
        if modifiers & cmdKey != 0 { s += "⌘" }
        return s + keyName
    }

    var keyName: String {
        if let name = Self.specialKeys[keyCode] ?? Self.functionKeys[keyCode] { return name }
        // Translate through the current keyboard layout so ⌥⌘Z shows as Z on AZERTY too.
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            UCKeyTranslate(raw.bindMemory(to: UCKeyboardLayout.self).baseAddress, UInt16(keyCode),
                           UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "?" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }

    /// A system shortcut (Spotlight, input sources, Mission Control…) using the same combo.
    var systemConflict: Bool {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let list = unmanaged?.takeRetainedValue() as? [[String: Any]] else { return false }
        return list.contains { entry in
            guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let mods = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return false }
            return code == keyCode && mods & Self.carbonMask == modifiers & Self.carbonMask
        }
    }

    private static let carbonMask = cmdKey | optionKey | controlKey | shiftKey

    private static let specialKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "⎋", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑",
        kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]
    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19",
    ]
}

/// User preferences, persisted in UserDefaults.
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    /// nil = shortcut turned off.
    @Published var switcherHotKey: KeyCombo? { didSet { save(switcherHotKey, "switcherHotKey") } }
    @Published var deckHotKey: KeyCombo? { didSet { save(deckHotKey, "deckHotKey") } }
    @Published var disabledKinds: Set<String> { didSet { save(disabledKinds, "disabledKinds") } }
    @Published var customKinds: [AgentKind] { didSet { save(customKinds, "customKinds") } }
    @Published var deckColumns: Int { didSet { defaults.set(deckColumns, forKey: "deckColumns") } }
    @Published var deckLayout: DeckLayout { didSet { defaults.set(deckLayout.rawValue, forKey: "deckLayout") } }
    @Published var deckSize: DeckSize { didSet { defaults.set(deckSize.rawValue, forKey: "deckSize") } }
    @Published var deckFont: DeckFont { didSet { defaults.set(deckFont.rawValue, forKey: "deckFont") } }
    @Published var deckFontFamily: String { didSet { defaults.set(deckFontFamily, forKey: "deckFontFamily") } }
    /// The deck's opacity while the pointer isn't over it, 0.25…1.
    @Published var deckOpacity: Double { didSet { defaults.set(deckOpacity, forKey: "deckOpacity") } }
    /// First-run welcome dismissed.
    @Published var welcomed: Bool { didSet { defaults.set(welcomed, forKey: "welcomed") } }
    @Published var notifyWaiting: Bool { didSet { defaults.set(notifyWaiting, forKey: "notifyWaiting") } }
    @Published var notifyReady: Bool { didSet { defaults.set(notifyReady, forKey: "notifyReady") } }
    @Published var notificationSound: Bool { didSet { defaults.set(notificationSound, forKey: "notificationSound") } }
    /// barn's own noises (Chimes.swift), each cue with its own switch under the master one.
    @Published var soundsOn: Bool { didSet { defaults.set(soundsOn, forKey: "soundsOn") } }
    @Published var soundComings: Bool { didSet { defaults.set(soundComings, forKey: "soundComings") } }
    @Published var soundWaiting: Bool { didSet { defaults.set(soundWaiting, forKey: "soundWaiting") } }
    @Published var soundReady: Bool { didSet { defaults.set(soundReady, forKey: "soundReady") } }
    @Published var soundJump: Bool { didSet { defaults.set(soundJump, forKey: "soundJump") } }
    @Published var soundVolume: Double { didSet { defaults.set(soundVolume, forKey: "soundVolume") } }
    /// The user's own looks (presets aren't stored), and which look is on: a saved look's id
    /// or "preset:<name>".
    @Published var looks: [SavedLook] { didSet { save(looks, "looks") } }
    @Published var activeLookID: String { didSet { defaults.set(activeLookID, forKey: "activeLookID") } }
    /// Force Touch trackpad taps alongside the sounds, and as the switcher selection moves.
    @Published var haptics: Bool { didSet { defaults.set(haptics, forKey: "haptics") } }
    /// Confetti bursts over a card when its agent finishes.
    @Published var confetti: Bool { didSet { defaults.set(confetti, forKey: "confettiOnDone") } }
    /// Fold a VS Code window's Claude sessions into one agent (the busiest), since the extension
    /// keeps a process alive for every conversation tab.
    @Published var onePerWindow: Bool { didSet { defaults.set(onePerWindow, forKey: "onePerWindow") } }
    /// Search past Claude Code sessions from the switcher and resume them on ↵.
    @Published var showHistory: Bool { didSet { defaults.set(showHistory, forKey: "showHistory") } }
    @Published var resumeTerminal: ResumeTerminal { didSet { defaults.set(resumeTerminal.rawValue, forKey: "resumeTerminal") } }
    /// Shortcuts that failed to register because another app owns them.
    @Published var hotKeyErrors: Set<String> = []
    /// True while a shortcut field is capturing keys; global hotkeys are unregistered meanwhile.
    @Published var isRecordingHotKey = false
    /// The menu bar icon is squeezed out (usually behind the notch), so macOS isn't drawing it.
    @Published var menuBarIconHidden = false
    /// Settings has already opened once on its own to explain a hidden menu bar icon.
    @Published var hiddenIconExplained: Bool { didSet { defaults.set(hiddenIconExplained, forKey: "hiddenIconExplained") } }

    private init() {
        switcherHotKey = Self.load("switcherHotKey", default: KeyCombo.switcherDefault)
        deckHotKey = Self.load("deckHotKey", default: KeyCombo.deckDefault)
        disabledKinds = Self.load("disabledKinds", default: [])
        customKinds = Self.load("customKinds", default: [])
        let cols = UserDefaults.standard.integer(forKey: "deckColumns")
        deckColumns = cols == 0 ? 4 : cols
        let d0 = UserDefaults.standard
        deckLayout = d0.string(forKey: "deckLayout").flatMap(DeckLayout.init) ?? .tiles
        deckSize = d0.string(forKey: "deckSize").flatMap(DeckSize.init) ?? .m
        deckFont = d0.string(forKey: "deckFont").flatMap(DeckFont.init) ?? .system
        deckFontFamily = d0.string(forKey: "deckFontFamily") ?? ""
        deckOpacity = d0.object(forKey: "deckOpacity") as? Double ?? 1
        let d = UserDefaults.standard
        d.register(defaults: ["notifyWaiting": true, "notifyReady": false, "notificationSound": true,
                              "soundsOn": false, "soundComings": true, "soundWaiting": true, "soundReady": true,
                              "soundJump": true, "soundVolume": 0.6, "haptics": false, "onePerWindow": false, "confettiOnDone": false, "showHistory": true])
        welcomed = d.bool(forKey: "welcomed")
        hiddenIconExplained = d.bool(forKey: "hiddenIconExplained")
        notifyWaiting = d.bool(forKey: "notifyWaiting")
        notifyReady = d.bool(forKey: "notifyReady")
        notificationSound = d.bool(forKey: "notificationSound")
        soundsOn = d.bool(forKey: "soundsOn")
        soundComings = d.bool(forKey: "soundComings")
        soundWaiting = d.bool(forKey: "soundWaiting")
        soundReady = d.bool(forKey: "soundReady")
        soundJump = d.bool(forKey: "soundJump")
        soundVolume = d.double(forKey: "soundVolume")
        haptics = d.bool(forKey: "haptics")
        confetti = d.bool(forKey: "confettiOnDone")
        onePerWindow = d.bool(forKey: "onePerWindow")
        showHistory = d.bool(forKey: "showHistory")
        resumeTerminal = d.string(forKey: "resumeTerminal").flatMap(ResumeTerminal.init) ?? .auto
        looks = Self.load("looks", default: [])
        activeLookID = d.string(forKey: "activeLookID") ?? Self.presetID(Look.barn)
    }

    static func presetID(_ look: Look) -> String { "preset:\(look.name)" }

    /// Every look you can pick, presets first, as (id, look).
    var allLooks: [(id: String, look: Look)] {
        Look.presets.filter { Look.isListed($0) || Self.presetID($0) == activeLookID }.map { (Self.presetID($0), $0) }
            + looks.map { ($0.id, $0.look) }
    }

    /// The look cards are drawn with. Falls back to barn's own if the active one was deleted.
    var activeLook: Look {
        if Stress.isOn { return Stress.look }
        return looks.first { $0.id == activeLookID }?.look
            ?? Look.presets.first { Self.presetID($0) == activeLookID }
            ?? .barn
    }

    func soundEnabled(for cue: Chimes.Cue) -> Bool {
        switch cue {
        case .arrive, .leave: soundComings
        case .needsYou: soundWaiting
        case .ready: soundReady
        case .jump: soundJump
        }
    }

    /// What the scanner should look for right now.
    var activeKinds: [AgentKind] {
        AgentKind.builtIns.filter { !disabledKinds.contains($0.id) } + customKinds
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                Log.write("launch at login: \(error)")
            }
            objectWillChange.send()
        }
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private static func load<T: Decodable>(_ key: String, default value: T) -> T {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(T.self, from: data) else { return value }
        return decoded
    }
}
