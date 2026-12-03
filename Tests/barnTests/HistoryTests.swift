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
}
