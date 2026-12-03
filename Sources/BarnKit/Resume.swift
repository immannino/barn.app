import AppKit

/// Where a resumed session opens.
enum ResumeTerminal: String, CaseIterable, Identifiable {
    case auto, rex, ghostty, iterm, terminal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "whichever is open"
        case .rex: "Rex"
        case .ghostty: "Ghostty"
        case .iterm: "iTerm2"
        case .terminal: "Terminal"
        }
    }

    var bundleID: String? {
        switch self {
        case .auto: nil
        case .rex: Rex.bundleID
        case .ghostty: "com.mitchellh.ghostty"
        case .iterm: "com.googlecode.iterm2"
        case .terminal: "com.apple.Terminal"
        }
    }

    /// Auto picks a terminal that's already running, then one that's installed, then Terminal.
    func resolved() -> ResumeTerminal {
        guard self == .auto else { return self }
        let order: [ResumeTerminal] = [.rex, .ghostty, .iterm, .terminal]
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return order.first { running.contains($0.bundleID!) }
            ?? order.first { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID!) != nil }
            ?? .terminal
    }
}

/// Opens a past Claude Code session in a new terminal tab: `cd <dir> && claude --resume <id>`.
enum Resume {
    /// Session ids come from file names on disk; only let plain ones near a shell.
    static func isSafeID(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
    }

    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// What you'd type yourself.
    static func command(for entry: HistoryEntry) -> String {
        "cd \(quote(entry.cwd)) && claude --resume \(entry.sessionID)"
    }

    /// For terminals that run a command instead of typing into a shell (Ghostty): a login,
    /// interactive shell so `claude` is on PATH, which stays open when claude exits.
    static func shellInvocation(for entry: HistoryEntry, shell: String) -> String {
        "\(quote(shell)) -lic \(quote("\(command(for: entry)); exec \(quote(shell)) -l"))"
    }

    @MainActor
    static func open(_ entry: HistoryEntry) {
        if CommandLine.arguments.contains("--demo") { return }
        guard isSafeID(entry.sessionID) else { return }
        Chimes.shared.play(.jump)
        let terminal = Settings.shared.resumeTerminal.resolved()
        let host = terminal.bundleID.flatMap { id in
            NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == id }
        }
        if !NSApp.isActive { NSApp.activate() }
        if let host { NSApp.yieldActivation(to: host) }
        DispatchQueue.global(qos: .userInteractive).async {
            Log.write("resume \(entry.sessionID) in \(terminal.rawValue): \(command(for: entry))")
            let ok = spawn(entry, in: terminal)
            DispatchQueue.main.async {
                if let id = terminal.bundleID {
                    NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.activate()
                }
                if !ok { Log.write("resume failed in \(terminal.rawValue)") }
            }
        }
    }

    private static func spawn(_ entry: HistoryEntry, in terminal: ResumeTerminal) -> Bool {
        let typed = escape(command(for: entry))
        switch terminal {
        case .rex:
            return Rex.resume(entry)
        case .ghostty:
            let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
            return run("""
            tell application "Ghostty"
                set cfg to new surface configuration
                set initial working directory of cfg to "\(escape(entry.cwd))"
                set command of cfg to "\(escape(shellInvocation(for: entry, shell: shell)))"
                if (count of windows) is 0 then
                    new window with configuration cfg
                else
                    new tab in (front window) with configuration cfg
                end if
                activate
            end tell
            """) != nil
        case .iterm:
            return run("""
            tell application "iTerm2"
                activate
                if (count of windows) is 0 then
                    create window with default profile
                else
                    tell current window to create tab with default profile
                end if
                tell current session of current window to write text "\(typed)"
            end tell
            """) != nil
        case .terminal, .auto:
            return run("""
            tell application "Terminal"
                activate
                do script "\(typed)"
            end tell
            """) != nil
        }
    }

    @discardableResult
    private static func run(_ source: String) -> String? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { Log.write("AppleScript failed: \(error)") }
        return error == nil ? (result?.stringValue ?? "") : nil
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
