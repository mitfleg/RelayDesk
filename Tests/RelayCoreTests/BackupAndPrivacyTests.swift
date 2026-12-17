import XCTest
@testable import RelayCore

final class BackupAndPrivacyTests: XCTestCase {
    func testPrivacyRedactorMasksIPAndEndpoints() {
        XCTAssertEqual(PrivacyRedactor.displayIP("203.0.113.42", hidden: false), "203.0.113.42")
        XCTAssertEqual(PrivacyRedactor.displayIP("203.0.113.42", hidden: true), PrivacyRedactor.hiddenIPPlaceholder)
        XCTAssertEqual(PrivacyRedactor.displayIP(nil, hidden: false), "—")
        XCTAssertEqual(PrivacyRedactor.displayEndpoint("root@203.0.113.42:22", hidden: true),
                       "root@" + PrivacyRedactor.hiddenIPPlaceholder)
        let profile = Profile(name: "DE", host: "203.0.113.10", username: "root", egressIP: "203.0.113.42")
        let line = PrivacyRedactor.displayDiagnosticLine("Проверен · 203.0.113.42 · 45 мс", server: profile, hidden: true)
        XCTAssertFalse(line.contains("203.0.113.42"))
        XCTAssertTrue(line.contains(PrivacyRedactor.hiddenIPPlaceholder))
    }

    func testAIBackupScrubsSecretsConvertsJSONLAndSkipsUnchanged() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("relaydesk-backup-test-\(UUID().uuidString)")
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let dst = root.appendingPathComponent("backup", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let claudeDir = fakeHome.appendingPathComponent(".claude", isDirectory: true)
        let projectsDir = claudeDir.appendingPathComponent("projects/demo", isDirectory: true)
        try fm.createDirectory(at: projectsDir, withIntermediateDirectories: true)

        try "Always verify".write(to: claudeDir.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
        try "{\"oauthToken\":\"super-secret\"}".write(to: claudeDir.appendingPathComponent(".credentials.json"), atomically: true, encoding: .utf8)
        try "{\"env\":{\"ANTHROPIC_API_KEY\":\"sk-ant-123\",\"LANG\":\"en_US.UTF-8\"}}"
            .write(to: claudeDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)

        let jsonl = """
        {"type":"user","message":{"role":"user","content":"Привет"}}
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Готово"}]}}
        """
        try jsonl.write(to: projectsDir.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)

        let first = try AIBackupManager.runBackup(home: fakeHome, destination: dst)
        XCTAssertEqual(first.filesCopied, 3) // CLAUDE.md, settings.json, session.jsonl
        XCTAssertEqual(first.transcriptsConverted, 1)
        XCTAssertFalse(fm.fileExists(atPath: dst.appendingPathComponent("Claude Code/.credentials.json").path))

        let scrubbedSettings = try String(contentsOf: dst.appendingPathComponent("Claude Code/settings.json"), encoding: .utf8)
        XCTAssertFalse(scrubbedSettings.contains("sk-ant-123"))
        XCTAssertTrue(scrubbedSettings.contains("[REDACTED]"))
        XCTAssertTrue(scrubbedSettings.contains("en_US.UTF-8"))

        let md = try String(contentsOf: dst.appendingPathComponent("Claude Code/projects/demo/session.md"), encoding: .utf8)
        XCTAssertTrue(md.contains("### User"))
        XCTAssertTrue(md.contains("Привет"))
        XCTAssertTrue(md.contains("### Assistant"))
        XCTAssertTrue(md.contains("Готово"))

        // Second incremental run skips unchanged files.
        let second = try AIBackupManager.runBackup(home: fakeHome, destination: dst)
        XCTAssertEqual(second.filesCopied, 0)
        XCTAssertEqual(second.transcriptsConverted, 0)
        XCTAssertEqual(second.filesSkipped, 4)
    }

    func testImportsClaudeWebExportConversations() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("relaydesk-webimport-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let exportFile = root.appendingPathComponent("conversations.json")
        let json = """
        [
          {
            "uuid": "12345678-abcd",
            "name": "Architecture Plan",
            "chat_messages": [
              {"sender": "human", "text": "Compare Kill Switches"},
              {"sender": "assistant", "text": "Gate + sandbox prevents packet leaks."}
            ]
          }
        ]
        """
        try json.write(to: exportFile, atomically: true, encoding: .utf8)
        let imported = try AIBackupManager.importWebExport(from: exportFile, destination: root.appendingPathComponent("out"))
        XCTAssertEqual(imported, 1)
        let saved = try String(contentsOf: root.appendingPathComponent("out/Web Chats/Architecture Plan-12345678.md"), encoding: .utf8)
        XCTAssertTrue(saved.contains("Compare Kill Switches"))
        XCTAssertTrue(saved.contains("Gate + sandbox prevents packet leaks."))
    }

    func testAIBackupSkipsSymlinksScrubsNonJSONFilesAndSanitizesImportPaths() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("relaydesk-backup-hard-\(UUID().uuidString)")
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let dst = root.appendingPathComponent("backup", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let claudeDir = fakeHome.appendingPathComponent(".claude", isDirectory: true)
        let codexDir = fakeHome.appendingPathComponent(".codex", isDirectory: true)
        try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)

        let outsideSecret = root.appendingPathComponent("host-secret.txt")
        try "PRIVATE".write(to: outsideSecret, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: claudeDir.appendingPathComponent("CLAUDE.md"), withDestinationURL: outsideSecret)

        // Malformed JSON with trailing comma should still be text-scrubbed (fail-closed).
        try "{ \"ANTHROPIC_API_KEY\": \"sk-ant-secretvalue12345678\", }".write(
            to: claudeDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8
        )
        try "model = \"gpt-5\"\napi_key = \"sk-proj-secretvalue1234567890123\"\n".write(
            to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8
        )

        let summary = try AIBackupManager.runBackup(home: fakeHome, destination: dst)
        XCTAssertFalse(fm.fileExists(atPath: dst.appendingPathComponent("Claude Code/CLAUDE.md").path))
        XCTAssertGreaterThanOrEqual(summary.filesSkipped, 1)

        let settingsOut = try String(contentsOf: dst.appendingPathComponent("Claude Code/settings.json"), encoding: .utf8)
        XCTAssertFalse(settingsOut.contains("sk-ant-secretvalue12345678"))
        XCTAssertTrue(settingsOut.contains("[REDACTED]"))

        let tomlOut = try String(contentsOf: dst.appendingPathComponent("Codex CLI/config.toml"), encoding: .utf8)
        XCTAssertFalse(tomlOut.contains("sk-proj-secretvalue1234567890123"))
        XCTAssertTrue(tomlOut.contains("[REDACTED]"))

        let traversalExport = root.appendingPathComponent("traversal.json")
        let exportJSON = """
        [
          {
            "uuid": "../../../evil",
            "name": "Report",
            "chat_messages": [
              {"sender": "human", "text": "Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9_secret"}
            ]
          }
        ]
        """
        try exportJSON.write(to: traversalExport, atomically: true, encoding: .utf8)
        let imported = try AIBackupManager.importWebExport(from: traversalExport, destination: dst)
        XCTAssertEqual(imported, 1)
        XCTAssertFalse(fm.fileExists(atPath: dst.appendingPathComponent("evil.md").path))
        let webFiles = try fm.contentsOfDirectory(atPath: dst.appendingPathComponent("Web Chats").path)
        XCTAssertEqual(webFiles.count, 1)
        let importedText = try String(contentsOf: dst.appendingPathComponent("Web Chats/\(webFiles[0])"), encoding: .utf8)
        XCTAssertFalse(importedText.contains("eyJhbGci"))
    }

    func testPrivacyRedactorFreeTextMasksIPsAndConfiguredHosts() {
        let up = UpstreamConfig(proto: .vless, server: "vless.secret-node.example", port: 443, sni: "mask.sni.example")
        let profile = Profile(name: "Edge", host: "ssh.secret-node.example", username: "root",
                              egressIP: "203.0.113.77", upstream: up)
        let profiles = Profiles(activeID: profile.id, servers: [profile])
        let input = "Сбой подключения к 198.51.100.88 (2001:db8::42) через ssh.secret-node.example / mask.sni.example"
        let hidden = PrivacyRedactor.redactFreeText(input, profiles: profiles, hidden: true)
        XCTAssertFalse(hidden.contains("198.51.100.88"))
        XCTAssertFalse(hidden.contains("2001:db8::42"))
        XCTAssertFalse(hidden.contains("ssh.secret-node.example"))
        XCTAssertFalse(hidden.contains("mask.sni.example"))
        XCTAssertTrue(hidden.contains(PrivacyRedactor.hiddenIPPlaceholder))
        XCTAssertEqual(PrivacyRedactor.redactFreeText(input, profiles: profiles, hidden: false), input)
    }

    func testAIBackupBacksUpAllToolFoldersFollowsTrustedSkillSymlinksAndReportsProgress() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("relaydesk-backup-multi-\(UUID().uuidString)")
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let dst = root.appendingPathComponent("backup", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let claudeSkill = fakeHome.appendingPathComponent(".claude/skills/video-skill", isDirectory: true)
        let geminiSkills = fakeHome.appendingPathComponent(".gemini/skills", isDirectory: true)
        let geminiConfig = fakeHome.appendingPathComponent(".gemini/config", isDirectory: true)
        let agentsSkills = fakeHome.appendingPathComponent(".agents/skills/sec-skill", isDirectory: true)
        let cursorRules = fakeHome.appendingPathComponent(".cursor/rules", isDirectory: true)
        for dir in [claudeSkill, geminiSkills, geminiConfig, agentsSkills, cursorRules] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        try "# Video Skill".write(to: claudeSkill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        // Symlink inside .gemini/skills pointing to trusted .claude/skills
        try fm.createSymbolicLink(
            at: geminiSkills.appendingPathComponent("video-skill"),
            withDestinationURL: claudeSkill
        )
        try "{\"mcpServers\":{}}".write(to: geminiConfig.appendingPathComponent("mcp_config.json"), atomically: true, encoding: .utf8)
        try "# Sec Skill".write(to: agentsSkills.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try "Always write tests".write(to: cursorRules.appendingPathComponent("core.md"), atomically: true, encoding: .utf8)

        final class Counter: @unchecked Sendable { var sections: Set<String> = [] }
        let counter = Counter()
        let summary = try AIBackupManager.runBackup(home: fakeHome, destination: dst, onProgress: { p in
            counter.sections.insert(p.section)
        })

        XCTAssertTrue(fm.fileExists(atPath: dst.appendingPathComponent("Gemini CLI/skills/video-skill/SKILL.md").path))
        XCTAssertTrue(fm.fileExists(atPath: dst.appendingPathComponent("Gemini CLI/config/mcp_config.json").path))
        XCTAssertTrue(fm.fileExists(atPath: dst.appendingPathComponent("Agents Skills/skills/sec-skill/SKILL.md").path))
        XCTAssertTrue(fm.fileExists(atPath: dst.appendingPathComponent("Cursor/rules/core.md").path))
        XCTAssertEqual(Set(summary.sectionsBackedUp), ["Claude Code", "Gemini & Antigravity", "Agents Skills", "Cursor"])
        XCTAssertFalse(counter.sections.isEmpty)
    }

    func testStreamingLargeJSONLWithOversizedBase64CodexAndAntigravityFormatsAndCancellation() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("relaydesk-backup-stream-\(UUID().uuidString)")
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let dst = root.appendingPathComponent("backup", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let codexSessions = fakeHome.appendingPathComponent(".codex/sessions/2026/12/16", isDirectory: true)
        let agyLogs = fakeHome.appendingPathComponent(".gemini/antigravity/brain/conv-1/.system_generated/logs", isDirectory: true)
        let agyConv = fakeHome.appendingPathComponent(".gemini/antigravity/brain/conv-1", isDirectory: true)
        let claudeSkill = fakeHome.appendingPathComponent(".claude/skills/ui", isDirectory: true)
        for dir in [codexSessions, agyLogs, agyConv, claudeSkill] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Binary PNG header + NUL bytes inside skill must be cloned intact without UTF-8 corruption, while .whl is skipped.
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0xFF, 0xFE])
        try pngBytes.write(to: claudeSkill.appendingPathComponent("icon.png"))
        try Data(repeating: 0x41, count: 4096).write(to: claudeSkill.appendingPathComponent("pkg.whl"))
        try Data(repeating: 0x89, count: 2048).write(to: agyConv.appendingPathComponent("screenshot.png"))
        try "# Walkthrough".write(to: agyConv.appendingPathComponent("walkthrough.md"), atomically: true, encoding: .utf8)

        // Build a multi-megabyte Codex JSONL with 220 KB base64 tool dumps that must be skipped without loading into JSONSerialization.
        let giantBlob = String(repeating: "A", count: 220_000)
        var codexLines: [String] = []
        codexLines.append(#"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Проверь ключ sk-ant-secretkey1234567890"}]}}"#)
        for _ in 0..<12 {
            codexLines.append("{\"type\":\"response_item\",\"payload\":{\"type\":\"function_call_output\",\"output\":\"\(giantBlob)\"}}")
        }
        codexLines.append(#"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Ключ очищен, утечек нет."}]}}"#)
        try codexLines.joined(separator: "\n").write(
            to: codexSessions.appendingPathComponent("rollout-1.jsonl"), atomically: true, encoding: .utf8
        )

        // Antigravity transcript.jsonl + duplicate transcript_full.jsonl (full must be ignored).
        let agyJSONL = """
        {"type":"USER_INPUT","content":"Сделай редизайн Liquid Glass"}
        {"type":"PLANNER_RESPONSE","content":"Готово, применено матовое стекло."}
        """
        try agyJSONL.write(to: agyLogs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
        try agyJSONL.write(to: agyLogs.appendingPathComponent("transcript_full.jsonl"), atomically: true, encoding: .utf8)

        // Cancellation before start must stop immediately.
        XCTAssertThrowsError(try AIBackupManager.runBackup(
            home: fakeHome, destination: dst, options: .appWithConversations, shouldCancel: { true }
        ))

        let start = ContinuousClock.now
        let summary = try AIBackupManager.runBackup(
            home: fakeHome, destination: dst, options: .appWithConversations
        )
        let elapsed = start.duration(to: .now)
        XCTAssertLessThan(elapsed, .seconds(2))
        XCTAssertEqual(summary.transcriptsConverted, 2)

        // No duplicate raw .jsonl files or brain screenshots/.whl wheels written.
        XCTAssertFalse(fm.fileExists(atPath: dst.appendingPathComponent("Codex CLI/sessions/2026/12/16/rollout-1.jsonl").path))
        XCTAssertFalse(fm.fileExists(atPath: dst.appendingPathComponent("Claude Code/skills/ui/pkg.whl").path))
        XCTAssertFalse(fm.fileExists(atPath: dst.appendingPathComponent("Gemini CLI/antigravity/brain/conv-1/screenshot.png").path))
        XCTAssertFalse(fm.fileExists(atPath: dst.appendingPathComponent("Gemini CLI/antigravity/brain/conv-1/transcript_full.md").path))

        // Binary skill PNG preserved byte-for-byte.
        let copiedPNG = try Data(contentsOf: dst.appendingPathComponent("Claude Code/skills/ui/icon.png"))
        XCTAssertEqual(copiedPNG, pngBytes)

        // Codex & Antigravity Markdown transcripts extracted and scrubbed.
        let codexMD = try String(contentsOf: dst.appendingPathComponent("Codex CLI/sessions/2026/12/16/rollout-1.md"), encoding: .utf8)
        XCTAssertTrue(codexMD.contains("Проверь ключ [REDACTED]"))
        XCTAssertFalse(codexMD.contains("sk-ant-secretkey"))
        XCTAssertTrue(codexMD.contains("Ключ очищен, утечек нет."))

        let agyMD = try String(contentsOf: dst.appendingPathComponent("Gemini CLI/antigravity/brain/conv-1/transcript.md"), encoding: .utf8)
        XCTAssertTrue(agyMD.contains("Сделай редизайн Liquid Glass"))
        XCTAssertTrue(agyMD.contains("Готово, применено матовое стекло."))
    }
}
