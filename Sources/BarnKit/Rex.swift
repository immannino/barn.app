import AppKit
import Darwin

/// Rex (rex.app) is a terminal multiplexer: its server owns the shells, so an agent's parent
/// chain ends at a background `rex` server, not at an app barn could raise. Rex puts
/// `REX_SESSION`, `REX_BLOCK` and `REX_BIN_DIR` in every pane's environment, which is how
/// barn finds the pane an agent runs in and drives it with the `rex` CLI.
enum Rex {
    static let bundleID = "com.superlogical.rex"

    struct Pane: Equatable {
        var session: String
        var block: String
        /// Full path to the `rex` binary the pane was started by, when known.
        var bin: String?
    }

    /// The Rex pane a process runs in, read from its environment. nil outside Rex.
    static func pane(of pid: pid_t) -> Pane? {
        let env = environment(of: pid)
        guard let block = env["REX_BLOCK"], let session = env["REX_SESSION"] else { return nil }
        return Pane(session: session, block: block, bin: env["REX_BIN_DIR"].map { $0 + "/rex" })
    }

    /// KERN_PROCARGS2: argc, exec path, argv, then NAME=value environment strings.
    static func environment(of pid: pid_t) -> [String: String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [:] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [:] }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        var skipped: Int32 = 0
        while skipped < argc, i < size {
            while i < size, buf[i] != 0 { i += 1 }
            i += 1
            skipped += 1
        }
        var env: [String: String] = [:]
        while i < size {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            if i > start, let s = String(bytes: buf[start..<i], encoding: .utf8), let eq = s.firstIndex(of: "=") {
                env[String(s[..<eq])] = String(s[s.index(after: eq)...])
            }
            i += 1
        }
        return env
    }

    /// The `rex` binary: the one the pane was started with, else the usual places.
    static func cli(preferring bin: String? = nil) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [bin,
                          "\(home)/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
                          "/opt/homebrew/bin/rex", "/usr/local/bin/rex", "\(home)/.local/bin/rex"]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The pane's tab and pane get focus on the server, then the app is raised on that session.
    static func focus(_ pane: Pane) -> Bool {
        guard let rex = cli(preferring: pane.bin) else { return false }
        guard run(rex, ["focus", "-s", pane.session, pane.block]) != nil else { return false }
        if let name = sessionName(pane.session, rex: rex) {
            osa("tell application \"Rex\" to show \"\(escape(name))\"")
        }
        return true
    }

    /// Open `claude --resume` in a new Rex tab, in the first session. Started through a login,
    /// interactive shell so the user's rc files run first, and the tab stays a shell afterwards.
    static func resume(_ entry: HistoryEntry, shell: String) -> Bool {
        guard let rex = cli(), let session = sessions(rex: rex).first else { return false }
        let inner = "\(Resume.command(for: entry)); exec \(Resume.quote(shell)) -l"
        let ok = run(rex, ["run", "-s", session.id, "-c", entry.cwd, "--shell=none",
                           "--", shell, "-lic", inner]) != nil
        if ok { osa("tell application \"Rex\" to show \"\(escape(session.name))\"") }
        return ok
    }

    private static func sessions(rex: String) -> [(id: String, name: String)] {
        guard let out = run(rex, ["ls", "--json"]),
              let o = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any],
              let list = o["sessions"] as? [[String: Any]] else { return [] }
        return list.compactMap { s in
            guard let id = s["session_id"] as? String else { return nil }
            return (id, s["label"] as? String ?? "")
        }
    }

    private static func sessionName(_ id: String, rex: String) -> String? {
        sessions(rex: rex).first { $0.id == id }?.name
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            Log.write("rex \(args.prefix(2).joined(separator: " ")) failed (\(p.terminationStatus))")
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    private static func osa(_ source: String) -> Bool {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { Log.write("AppleScript failed: \(error)") }
        return error == nil
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
