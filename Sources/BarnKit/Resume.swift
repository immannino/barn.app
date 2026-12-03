import AppKit

/// Where a resumed session opens.
enum ResumeTerminal: String, CaseIterable, Identifiable {
    case auto, rex, ghostty, iterm, terminal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "automatic"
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

    var isInstalled: Bool {
        guard let id = bundleID else { return true }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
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

    /// Runs the command *inside* a login, interactive shell, so ~/.zprofile and ~/.zshrc finish
    /// before claude starts (no typing into a shell that's still starting up). When claude
    /// exits, the tab carries on as an ordinary shell.
    static func shellInvocation(for entry: HistoryEntry, shell: String) -> String {
        "\(quote(shell)) -lic \(quote("\(command(for: entry)); exec \(quote(shell)) -l"))"
    }

    /// A throwaway script holding the invocation, for terminals whose "run this command"
    /// option splits on spaces instead of parsing shell quotes (iTerm2). It deletes itself.
    static func script(for entry: HistoryEntry, shell: String) -> String {
        "#!/bin/sh\nrm -f \"$0\"\nexec \(shellInvocation(for: entry, shell: shell))\n"
    }

    private static var userShell: String {
        ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    private static func writeScript(for entry: HistoryEntry) -> String? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("barn-resume", isDirectory: true)
        let url = dir.appendingPathComponent("\(entry.sessionID).sh")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try script(for: entry, shell: userShell).write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch {
            Log.write("resume script failed: \(error)")
            return nil
        }
        return url.path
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
        switch terminal {
        case .rex:
            return Rex.resume(entry, shell: userShell)
        case .ghostty:
            let shell = userShell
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
            guard let path = writeScript(for: entry), !path.contains(" ") else { return false }
            return run("""
            tell application "iTerm2"
                activate
                if (count of windows) is 0 then
                    create window with default profile command "\(escape(path))"
                else
                    tell current window to create tab with default profile command "\(escape(path))"
                end if
            end tell
            """) != nil
        case .terminal, .auto:
            return run("""
            tell application "Terminal"
                activate
                do script "\(escape(command(for: entry)))"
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
