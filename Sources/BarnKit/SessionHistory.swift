import Foundation

/// A past Claude Code conversation, found in `~/.claude/projects/<project>/<sessionId>.jsonl`.
struct HistoryEntry: Identifiable, Equatable {
    var id: String { sessionID }
    var sessionID: String
    /// The directory the session was started in. `claude --resume` only finds a session from there.
    var cwd: String
    /// Claude's custom or generated title.
    var title: String?
    /// The first thing you typed, for sessions without a title.
    var firstPrompt: String?
    var lastActive: Date

    var project: String { (cwd as NSString).lastPathComponent }
    var displayTitle: String { title ?? firstPrompt ?? project }
    /// Lowercased text the switcher searches.
    let haystack: String

    init(sessionID: String, cwd: String, title: String?, firstPrompt: String?, lastActive: Date) {
        self.sessionID = sessionID
        self.cwd = cwd
        self.title = title
        self.firstPrompt = firstPrompt
        self.lastActive = lastActive
        haystack = [title ?? "", firstPrompt ?? "", (cwd as NSString).lastPathComponent, cwd, sessionID]
            .joined(separator: " ").lowercased()
    }
}

/// Indexes past Claude Code sessions. Reads only the head and tail of each transcript, and
/// caches by size + mtime so a rescan only touches what changed. Not thread-safe: use from one queue.
final class SessionHistory: @unchecked Sendable {
    private struct Cached {
        var size: UInt64
        var mtime: Date
        var entry: HistoryEntry?
    }

    private var cache: [String: Cached] = [:]
    private let projectsDir: URL

    init(projectsDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")) {
        self.projectsDir = projectsDir
    }

    /// The most recently active sessions, newest first.
    func scan(limit: Int = 300) -> [HistoryEntry] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: projectsDir, includingPropertiesForKeys: nil) else { return [] }
        var files: [(url: URL, size: UInt64, mtime: Date)] = []
        for dir in dirs {
            // Top level only: subagent transcripts live in `<sessionId>/subagents/`.
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for url in items where url.pathExtension == "jsonl" {
                if let (size, mtime) = fileStamp(url) { files.append((url, size, mtime)) }
            }
        }
        files.sort { $0.mtime > $1.mtime }

        var out: [HistoryEntry] = []
        var seen: Set<String> = []
        for f in files.prefix(limit) {
            seen.insert(f.url.path)
            if let c = cache[f.url.path], c.size == f.size, c.mtime == f.mtime {
                if let e = c.entry { out.append(e) }
                continue
            }
            let entry = Self.parse(f.url, size: f.size, mtime: f.mtime)
            cache[f.url.path] = Cached(size: f.size, mtime: f.mtime, entry: entry)
            if let entry { out.append(entry) }
        }
        cache = cache.filter { seen.contains($0.key) }
        return out.filter { FileManager.default.fileExists(atPath: $0.cwd) }
    }

    static func parse(_ url: URL, size: UInt64, mtime: Date) -> HistoryEntry? {
        let sid = url.deletingPathExtension().lastPathComponent
        guard Resume.isSafeID(sid), let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }

        let chunk: UInt64 = 256 * 1024
        let head = (try? fh.read(upToCount: Int(min(size, 64 * 1024)))) ?? Data()
        var tail = Data()
        if size > chunk {
            try? fh.seek(toOffset: size - chunk)
            tail = (try? fh.readToEnd()) ?? Data()
        } else {
            tail = head
        }

        var cwd: String?
        var prompt: String?
        for line in head.split(separator: UInt8(ascii: "\n")) {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if cwd == nil, let c = o["cwd"] as? String, !c.isEmpty { cwd = c }
            if prompt == nil, o["type"] as? String == "user", o["isMeta"] as? Bool != true,
               let text = promptText(o) { prompt = text }
            if cwd != nil, prompt != nil { break }
        }

        var custom: String?
        var ai: String?
        for line in tail.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            switch o["type"] as? String {
            case "custom-title": if custom == nil { custom = o["customTitle"] as? String }
            case "ai-title": if ai == nil { ai = o["aiTitle"] as? String }
            default: break
            }
            if custom != nil { break }
        }

        let title = custom ?? ai
        guard let cwd, title != nil || prompt != nil else { return nil }
        return HistoryEntry(sessionID: sid, cwd: cwd, title: title, firstPrompt: prompt, lastActive: mtime)
    }

    /// The human text of a user record, skipping slash-command and IDE scaffolding.
    private static func promptText(_ o: [String: Any]) -> String? {
        guard let content = (o["message"] as? [String: Any])?["content"] else { return nil }
        var text: String?
        if let s = content as? String {
            text = s
        } else if let parts = content as? [[String: Any]] {
            text = parts.first { $0["type"] as? String == "text" }?["text"] as? String
        }
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !t.hasPrefix("<") else { return nil }
        return String(t.replacingOccurrences(of: "\n", with: " ").prefix(200))
    }
}
