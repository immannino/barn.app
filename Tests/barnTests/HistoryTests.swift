@testable import BarnKit
import XCTest

final class HistoryTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("barn-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("-proj"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func write(_ id: String, _ lines: [String]) throws {
        try lines.joined(separator: "\n").write(to: dir.appendingPathComponent("-proj/\(id).jsonl"), atomically: true, encoding: .utf8)
    }

    func testIndexesTitleCwdAndPrompt() throws {
        let cwd = NSTemporaryDirectory()
        try write("abc-123", [
            #"{"type":"mode","mode":"normal"}"#,
            #"{"type":"user","isMeta":true,"message":{"role":"user","content":"<local-command-caveat>x</local-command-caveat>"},"cwd":"\#(cwd)"}"#,
            #"{"type":"user","message":{"role":"user","content":"fix the flaky login test"},"cwd":"\#(cwd)"}"#,
            #"{"type":"ai-title","aiTitle":"Fix login test"}"#,
        ])
        try write("untitled", [#"{"type":"mode","mode":"normal"}"#])
        let found = SessionHistory(projectsDir: dir).scan()
        XCTAssertEqual(found.map(\.sessionID), ["abc-123"], "sessions with no cwd or text are skipped")
        XCTAssertEqual(found[0].title, "Fix login test")
        XCTAssertEqual(found[0].firstPrompt, "fix the flaky login test")
        XCTAssertEqual(found[0].cwd, cwd)
    }

    func testSkipsSessionsWhoseDirectoryIsGone() throws {
        try write("gone", [#"{"type":"user","message":{"content":"hi"},"cwd":"/no/such/dir/anywhere"}"#])
        XCTAssertTrue(SessionHistory(projectsDir: dir).scan().isEmpty)
    }

    func testResumeCommandQuoting() {
        let e = HistoryEntry(sessionID: "abc-123", cwd: "/Users/me/it's here", title: nil, firstPrompt: nil, lastActive: .now)
        XCTAssertEqual(Resume.command(for: e), #"cd '/Users/me/it'\''s here' && claude --resume abc-123"#)
        XCTAssertTrue(Resume.isSafeID("bb46f1cc-08bc-4bc8"))
        XCTAssertFalse(Resume.isSafeID("x; rm -rf ~"))
    }

    /// The resume runs *inside* an interactive login shell, so rc files finish before claude starts.
    func testResumeScriptRunsAfterShellStartup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = dir.appendingPathComponent("bin"), work = dir.appendingPathComponent("it's here")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A fake `claude` that records where it ran and whether startup files had already run.
        let claude = bin.appendingPathComponent("claude")
        try "#!/bin/sh\necho \"$PWD|$BARN_RC_RAN|$*\"\n".write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        try "export BARN_RC_RAN=yes\nexport PATH=\"\(bin.path):$PATH\"\n"
            .write(to: dir.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)

        let e = HistoryEntry(sessionID: "abc-123", cwd: work.path, title: nil, firstPrompt: nil, lastActive: .now)
        // Swap the trailing `exec zsh -l` for `exit` so the test doesn't hang in a shell.
        let script = Resume.script(for: e, shell: "/bin/zsh").replacingOccurrences(of: "exec '\\''/bin/zsh'\\'' -l", with: "exit")
        let file = dir.appendingPathComponent("resume.sh")
        try script.write(to: file, atomically: true, encoding: .utf8)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [file.path]
        p.environment = ["ZDOTDIR": dir.path, "HOME": dir.path, "PATH": "/usr/bin:/bin"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        let line = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(line.contains("\(work.resolvingSymlinksInPath().path)|yes|--resume abc-123")
                      || line.contains("\(work.path)|yes|--resume abc-123"), line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "script should delete itself")
    }
}
