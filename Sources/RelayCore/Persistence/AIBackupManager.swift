import Darwin
import Foundation

public struct BackupProgress: Equatable, Sendable {
    public let section: String
    public let item: String
    public let processedFiles: Int

    public init(section: String, item: String, processedFiles: Int) {
        self.section = section
        self.item = item
        self.processedFiles = processedFiles
    }
}

public struct BackupOptions: Equatable, Sendable {
    public var includeConversations: Bool
    public var maxConversationAgeDays: Int?
    public var maxConversationsPerSection: Int
    public var maxRawJSONLBytes: Int
    public var maxConfigFileBytes: Int

    public init(includeConversations: Bool = true,
                maxConversationAgeDays: Int? = 30,
                maxConversationsPerSection: Int = 200,
                maxRawJSONLBytes: Int = 256 * 1024,
                maxConfigFileBytes: Int = 5 * 1024 * 1024) {
        self.includeConversations = includeConversations
        self.maxConversationAgeDays = maxConversationAgeDays
        self.maxConversationsPerSection = maxConversationsPerSection
        self.maxRawJSONLBytes = maxRawJSONLBytes
        self.maxConfigFileBytes = maxConfigFileBytes
    }

    /// Fast background preset: backs up all instructions, rules, skills, prompts, agents, plugins, and configs (< 0.5 s).
    public static let configsAndSkillsOnly = BackupOptions(
        includeConversations: false,
        maxConversationAgeDays: nil,
        maxConversationsPerSection: 0,
        maxRawJSONLBytes: 0,
        maxConfigFileBytes: 5 * 1024 * 1024
    )

    /// UI preset when conversation history is enabled: converts recent sessions directly to clean Markdown without raw .jsonl dumps.
    public static let appWithConversations = BackupOptions(
        includeConversations: true,
        maxConversationAgeDays: 30,
        maxConversationsPerSection: 150,
        maxRawJSONLBytes: 0,
        maxConfigFileBytes: 5 * 1024 * 1024
    )

    /// Default programmatic preset.
    public static let standard = BackupOptions()
}

public struct BackupSummary: Equatable, Sendable {
    public let filesCopied: Int
    public let filesSkipped: Int
    public let transcriptsConverted: Int
    public let sectionsBackedUp: [String]
    public let destinationPath: String
    public let finishedAt: Date

    public init(filesCopied: Int, filesSkipped: Int, transcriptsConverted: Int,
                sectionsBackedUp: [String] = [],
                destinationPath: String, finishedAt: Date = Date()) {
        self.filesCopied = filesCopied
        self.filesSkipped = filesSkipped
        self.transcriptsConverted = transcriptsConverted
        self.sectionsBackedUp = sectionsBackedUp
        self.destinationPath = destinationPath
        self.finishedAt = finishedAt
    }
}

public enum AIBackupManager {
    private static let maxImportBytes = 250 * 1024 * 1024
    private static let maxBinaryAssetBytes = 1024 * 1024
    private static let streamChunkBytes = 64 * 1024
    private static let maxStreamLineBytes = 128 * 1024
    private static let maxMarkdownOutputBytes = 512 * 1024

    private final class SingleFlightGate: @unchecked Sendable {
        private let lock = NSLock()
        private var running = false

        func tryAcquire() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if running { return false }
            running = true
            return true
        }

        func release() {
            lock.lock()
            running = false
            lock.unlock()
        }
    }

    private static let runGate = SingleFlightGate()

    private static let secretFilenames: Set<String> = [
        ".credentials.json", "credentials.json", "auth.json", "oauth_creds.json",
        "oauth.json", "token.json", "tokens.json", ".npmrc", ".netrc", ".pypirc",
        "id_rsa", "id_ed25519", "id_ecdsa", ".dockercfg", "credentials", "cookies.sqlite"
    ]
    private static let secretSuffixes: [String] = [
        ".pem", ".key", ".p12", ".pfx", ".kdbx", ".sqlite", ".sqlite-wal", ".sqlite-shm", ".db", ".lock"
    ]
    private static let skippedDirectoryNames: Set<String> = [
        "node_modules", ".git", ".venv", "venv", "__pycache__", ".pytest_cache", ".mypy_cache",
        "Cache", "cache", "tmp", ".tmp", "logs", "crashes", "daemon", "persistent_terminals",
        "browser_evidence", "browser_sandbox", "tasks", "steps", "scratch", "dist", "build", "target",
        "tool-results", "subagents"
    ]
    private static let skippedBinaryExtensions: Set<String> = [
        "whl", "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "iso",
        "mp4", "mov", "avi", "mkv", "webm", "mp3", "wav", "flac", "ogg", "m4a",
        "dylib", "so", "node", "wasm", "pyc", "pyo", "o", "a", "exe", "dll", "bin", "pb"
    ]
    private static let binaryAssetExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "ico", "icns", "bmp", "tiff", "pdf",
        "ttf", "otf", "woff", "woff2", "eot"
    ]
    private static let textExtensions: Set<String> = [
        "md", "mdc", "markdown", "txt", "json", "jsonl", "toml", "yaml", "yml", "conf", "ini",
        "cfg", "properties", "xml", "xsd", "html", "htm", "css", "scss", "svg",
        "sh", "zsh", "bash", "fish", "py", "js", "mjs", "cjs", "ts", "tsx", "jsx",
        "swift", "rs", "go", "rb", "php", "java", "kt", "c", "h", "cpp", "hpp",
        "sql", "graphql", "prompt", "cursorrules", "rules"
    ]
    private static let secretKeyPatterns = [
        "KEY", "TOKEN", "SECRET", "PASSWORD", "PASSWD", "AUTH", "COOKIE", "CREDENTIAL", "BEARER", "PRIVATE"
    ]

    private static let fastTokenRegexes: [(markers: [[UInt8]], regex: NSRegularExpression, replacement: String)] = {
        let specs: [([String], String, String)] = [
            (["sk-ant-"], #"sk-ant-[A-Za-z0-9_-]{12,}"#, "[REDACTED]"),
            (["sk-"], #"sk-(?:proj-|svcacct-|admin-)?[A-Za-z0-9_-]{20,}"#, "[REDACTED]"),
            (["AIza"], #"AIza[0-9A-Za-z_-]{20,}"#, "[REDACTED]"),
            (["ghp_", "gho_", "ghu_", "ghs_", "ghr_"], #"(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9_]{20,}"#, "[REDACTED]"),
            (["github_pat_"], #"github_pat_[A-Za-z0-9_]{20,}"#, "[REDACTED]"),
            (["xoxb-", "xoxa-", "xoxp-", "xoxr-", "xoxs-"], #"xox[baprs]-[A-Za-z0-9-]{12,}"#, "[REDACTED]"),
            (["Bearer "], #"\bBearer\s+[A-Za-z0-9._~+/=-]{16,}"#, "Bearer [REDACTED]"),
        ]
        return specs.compactMap { markers, pattern, replacement in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
            return (markers.map { Array($0.utf8) }, regex, replacement)
        }
    }()

    /// Bounded, line-scoped key-value secret matcher (only run on short lines <= 2 KB containing `:` or `=`).
    private static let lineKeyValueSecretRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)\b((?:[A-Za-z0-9_.-]{0,40}?(?:api_?key|access_?token|refresh_?token|auth_?token|secret_?key|client_?secret|private_?key|password|passwd))|(?:[A-Za-z0-9_.-]{1,40}_(?:token|secret|key))|(?:token|secret))(\s*[:=]\s*)(["'])(?!\[REDACTED\])([^"'\r\n]{4,})(["'])"#,
        options: []
    )
    private static let unquotedKeyValueSecretRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)\b((?:[A-Za-z0-9_.-]{0,40}?(?:api_?key|access_?token|refresh_?token|auth_?token|secret_?key|client_?secret|private_?key|password|passwd))|(?:[A-Za-z0-9_.-]{1,40}_(?:token|secret|key)))(\s*[:=]\s*)(?!true\b|false\b|null\b|none\b|\[REDACTED\])([A-Za-z0-9._~+/=-]{8,})"#,
        options: []
    )

    private static let keyValueMarkersUTF8: [[UInt8]] = [
        Array("key".utf8),
        Array("token".utf8),
        Array("secret".utf8),
        Array("password".utf8),
        Array("passwd".utf8),
    ]

    private static let roleByteMarkers: [[UInt8]] = [
        Array("\"user\"".utf8),
        Array("\"assistant\"".utf8),
        Array("\"human\"".utf8),
        Array("\"USER_INPUT\"".utf8),
        Array("\"PLANNER_RESPONSE\"".utf8),
    ]
    private static let skipLineByteMarkers: [[UInt8]] = [
        Array("\"api-request".utf8),
        Array("\"function_call_output\"".utf8),
    ]

    public static func defaultDestination(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("RelayDesk Backup", isDirectory: true)
    }

    public static func runBackup(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                 destination: URL? = nil,
                                 options: BackupOptions = .standard,
                                 shouldCancel: (@Sendable () -> Bool)? = nil,
                                 onProgress: (@Sendable (BackupProgress) -> Void)? = nil) throws -> BackupSummary {
        guard runGate.tryAcquire() else {
            throw RelayError("Резервное копирование уже выполняется.")
        }
        defer { runGate.release() }

        func checkCancelled() throws {
            if Task.isCancelled || (shouldCancel?() == true) {
                throw RelayError("Резервное копирование остановлено.")
            }
        }

        try checkCancelled()
        let root = destination ?? defaultDestination(home: home)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)

        let trustedRoots: [String] = [".claude", ".codex", ".gemini", ".agents", ".cursor"].compactMap { name in
            let dir = home.appendingPathComponent(name, isDirectory: true)
            guard (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return nil }
            return dir.resolvingSymlinksInPath().standardizedFileURL.path
        }

        func isInsideTrustedRoot(_ candidate: URL) -> Bool {
            let path = candidate.standardizedFileURL.path
            return trustedRoots.contains { path == $0 || path.hasPrefix($0 + "/") }
        }

        var copied = 0
        var skipped = 0
        var converted = 0
        var sections: Set<String> = []
        var lastProgressEmit: ContinuousClock.Instant = .now
        let cutoffDate: Date? = options.maxConversationAgeDays.map {
            Date().addingTimeInterval(-Double($0) * 86_400)
        }

        func emitProgress(section: String, item: String, force: Bool = false) {
            guard let onProgress else { return }
            let now = ContinuousClock.now
            if force || lastProgressEmit.duration(to: now) >= .milliseconds(100) {
                lastProgressEmit = now
                onProgress(BackupProgress(section: section, item: item, processedFiles: copied + skipped + converted))
            }
        }

        func isSecretFilename(_ lowerName: String) -> Bool {
            secretFilenames.contains(lowerName)
                || lowerName.hasPrefix(".env")
                || lowerName.hasPrefix("..")
                || lowerName.contains(".tmp-")
                || secretSuffixes.contains(where: { lowerName.hasSuffix($0) })
                || lowerName.contains("credentials")
                || lowerName.contains("oauth")
        }

        func resolveSource(_ src: URL, visited: inout Set<String>) -> (url: URL, values: URLResourceValues)? {
            guard fm.fileExists(atPath: src.path)
                || (try? src.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true else {
                return nil
            }
            let keys: Set<URLResourceKey> = [
                .isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey
            ]
            guard let rawValues = try? src.resourceValues(forKeys: keys) else { return nil }
            if rawValues.isSymbolicLink == true {
                let resolved = src.resolvingSymlinksInPath().standardizedFileURL
                guard isInsideTrustedRoot(resolved),
                      !visited.contains(resolved.path),
                      fm.fileExists(atPath: resolved.path),
                      let targetValues = try? resolved.resourceValues(forKeys: keys),
                      targetValues.isSymbolicLink != true else {
                    skipped += 1
                    return nil
                }
                visited.insert(resolved.path)
                return (resolved, targetValues)
            } else {
                visited.insert(src.standardizedFileURL.path)
                return (src, rawValues)
            }
        }

        // Phase 1 helper: syncs config, skills, rules, prompts, plugins (bounded text + small CoW assets).
        func syncConfigItem(from src: URL, to dst: URL, section: String, visited: Set<String> = []) throws {
            try checkCancelled()
            var nextVisited = visited
            guard let resolved = resolveSource(src, visited: &nextVisited) else { return }
            let effectiveSrc = resolved.url
            let values = resolved.values

            if values.isDirectory == true {
                let name = src.lastPathComponent
                if skippedDirectoryNames.contains(name) { return }
                let items = (try? fm.contentsOfDirectory(
                    at: effectiveSrc,
                    includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey],
                    options: [.skipsPackageDescendants]
                )) ?? []
                for item in items {
                    try syncConfigItem(from: item, to: dst.appendingPathComponent(item.lastPathComponent),
                                       section: section, visited: nextVisited)
                }
                return
            }

            autoreleasepool {
                guard values.isRegularFile == true else {
                    skipped += 1
                    return
                }
                let fileName = src.lastPathComponent
                let lowerName = fileName.lowercased()
                let ext = src.pathExtension.lowercased()

                if isSecretFilename(lowerName) || skippedBinaryExtensions.contains(ext) {
                    skipped += 1
                    return
                }
                if ext == "jsonl" {
                    // Conversation transcripts are handled by the dedicated streaming pass in Phase 2.
                    return
                }

                let fileSize = values.fileSize ?? 0
                let isBinaryAsset = binaryAssetExtensions.contains(ext)
                let maxAllowed = isBinaryAsset ? maxBinaryAssetBytes : options.maxConfigFileBytes
                if fileSize > maxAllowed {
                    skipped += 1
                    return
                }

                emitProgress(section: section, item: fileName)
                let srcMod = values.contentModificationDate

                // Fast mtime check avoids reading unchanged files into memory.
                if let srcMod,
                   let dstValues = try? dst.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                   dstValues.isRegularFile == true,
                   let dstMod = dstValues.contentModificationDate,
                   abs(dstMod.timeIntervalSince(srcMod)) < 0.5,
                   (!isBinaryAsset || dstValues.fileSize == fileSize) {
                    skipped += 1
                    sections.insert(section)
                    return
                }

                if isBinaryAsset {
                    // Zero-RAM APFS Copy-on-Write clone for small icons/fonts inside skills.
                    do {
                        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
                        if fm.fileExists(atPath: dst.path) {
                            try fm.removeItem(at: dst)
                        }
                        try fm.copyItem(at: effectiveSrc, to: dst)
                        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dst.path)
                        if let srcMod {
                            try? fm.setAttributes([.modificationDate: srcMod], ofItemAtPath: dst.path)
                        }
                        copied += 1
                        sections.insert(section)
                    } catch {
                        skipped += 1
                    }
                    return
                }

                guard let raw = try? Data(contentsOf: effectiveSrc), raw.count <= options.maxConfigFileBytes else {
                    skipped += 1
                    return
                }

                // Never decode binary files (containing NUL bytes) as UTF-8 text.
                let looksBinary = !textExtensions.contains(ext) && raw.prefix(1024).contains(0)
                let payload: Data
                if looksBinary {
                    if raw.count > maxBinaryAssetBytes {
                        skipped += 1
                        return
                    }
                    payload = raw
                } else if ext == "json" {
                    payload = scrubSecretsInJSON(raw)
                } else {
                    payload = scrubSecretsInUTF8Data(raw)
                }

                if let existing = try? Data(contentsOf: dst), existing == payload {
                    if let srcMod {
                        try? fm.setAttributes([.modificationDate: srcMod], ofItemAtPath: dst.path)
                    }
                    skipped += 1
                    sections.insert(section)
                } else if (try? Run.atomic(payload, at: dst, permissions: 0o600)) != nil {
                    if let srcMod {
                        try? fm.setAttributes([.modificationDate: srcMod], ofItemAtPath: dst.path)
                    }
                    copied += 1
                    sections.insert(section)
                } else {
                    skipped += 1
                }
            }
        }

        // Phase 2 helper: collects recent .jsonl files and stream-converts them to clean Markdown in constant RAM.
        struct TranscriptCandidate {
            let src: URL
            let dstJSONL: URL
            let dstMD: URL
            let modDate: Date
            let fileSize: Int
        }

        func collectTranscripts(in baseSrc: URL, baseDst: URL, visited: Set<String> = [],
                                into list: inout [TranscriptCandidate]) throws {
            try checkCancelled()
            var nextVisited = visited
            guard let resolved = resolveSource(baseSrc, visited: &nextVisited) else { return }
            let effectiveSrc = resolved.url
            let values = resolved.values

            if values.isDirectory == true {
                let name = baseSrc.lastPathComponent
                if skippedDirectoryNames.contains(name) { return }
                let items = (try? fm.contentsOfDirectory(
                    at: effectiveSrc,
                    includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
                    options: [.skipsPackageDescendants]
                )) ?? []
                for item in items {
                    try collectTranscripts(in: item, baseDst: baseDst.appendingPathComponent(item.lastPathComponent),
                                           visited: nextVisited, into: &list)
                }
                return
            }

            guard values.isRegularFile == true else { return }
            let lowerName = baseSrc.lastPathComponent.lowercased()
            guard lowerName.hasSuffix(".jsonl"), lowerName != "transcript_full.jsonl", !isSecretFilename(lowerName) else {
                return
            }
            let modDate = values.contentModificationDate ?? .distantPast
            if let cutoffDate, modDate < cutoffDate {
                return
            }
            let mdURL = baseDst.deletingPathExtension().appendingPathExtension("md")
            list.append(TranscriptCandidate(
                src: effectiveSrc,
                dstJSONL: baseDst,
                dstMD: mdURL,
                modDate: modDate,
                fileSize: values.fileSize ?? 0
            ))
        }

        func processTranscripts(_ candidates: [TranscriptCandidate], section: String) throws {
            guard !candidates.isEmpty else { return }
            let sorted = candidates.sorted { $0.modDate > $1.modDate }
            let selected = options.maxConversationsPerSection > 0
                ? Array(sorted.prefix(options.maxConversationsPerSection))
                : []

            for item in selected {
                try checkCancelled()
                try autoreleasepool {
                    let fileName = item.src.lastPathComponent
                    emitProgress(section: section, item: fileName)

                    let copyRawJSONL = options.maxRawJSONLBytes > 0 && item.fileSize <= options.maxRawJSONLBytes

                    if copyRawJSONL {
                        if let dstVals = try? item.dstJSONL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                           dstVals.isRegularFile == true,
                           let dstMod = dstVals.contentModificationDate,
                           abs(dstMod.timeIntervalSince(item.modDate)) < 0.5,
                           fm.fileExists(atPath: item.dstMD.path) {
                            skipped += 2
                            sections.insert(section)
                            return
                        }
                    } else {
                        if let mdVals = try? item.dstMD.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                           mdVals.isRegularFile == true,
                           let mdMod = mdVals.contentModificationDate,
                           abs(mdMod.timeIntervalSince(item.modDate)) < 0.5 {
                            skipped += 1
                            sections.insert(section)
                            return
                        }
                    }

                    if copyRawJSONL, let raw = try? Data(contentsOf: item.src), raw.count <= options.maxRawJSONLBytes {
                        let scrubbed = Data(scrubSecretsInJSONL(String(decoding: raw, as: UTF8.self)).utf8)
                        if (try? Data(contentsOf: item.dstJSONL)) == scrubbed {
                            try? fm.setAttributes([.modificationDate: item.modDate], ofItemAtPath: item.dstJSONL.path)
                            skipped += 1
                            sections.insert(section)
                        } else if (try? Run.atomic(scrubbed, at: item.dstJSONL, permissions: 0o600)) != nil {
                            try? fm.setAttributes([.modificationDate: item.modDate], ofItemAtPath: item.dstJSONL.path)
                            copied += 1
                            sections.insert(section)
                        }
                    }

                    let title = item.dstMD.deletingPathExtension().lastPathComponent
                    if let md = try streamJSONLToMarkdown(from: item.src, title: title, checkCancelled: checkCancelled) {
                        let mdData = Data(md.utf8)
                        if (try? Data(contentsOf: item.dstMD)) == mdData {
                            try? fm.setAttributes([.modificationDate: item.modDate], ofItemAtPath: item.dstMD.path)
                            skipped += 1
                            sections.insert(section)
                        } else if (try? Run.atomic(mdData, at: item.dstMD, permissions: 0o600)) != nil {
                            try? fm.setAttributes([.modificationDate: item.modDate], ofItemAtPath: item.dstMD.path)
                            converted += 1
                            if !copyRawJSONL { copied += 1 }
                            sections.insert(section)
                        }
                    } else if !copyRawJSONL {
                        skipped += 1
                    }
                }
            }
        }

        // =====================================================================
        // PHASE 1: Configurations, Instructions, Rules, Skills, Agents, Plugins
        // =====================================================================

        // 1. Claude Code (~/.claude)
        let claudeSrc = home.appendingPathComponent(".claude", isDirectory: true)
        let claudeValid = (try? claudeSrc.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            && fm.fileExists(atPath: claudeSrc.path)
        if claudeValid {
            emitProgress(section: "Claude Code", item: "~/.claude", force: true)
            let claudeDst = root.appendingPathComponent("Claude Code", isDirectory: true)
            for item in ["CLAUDE.md", "commands", "skills", "agents", "settings.json"] {
                try syncConfigItem(from: claudeSrc.appendingPathComponent(item),
                                   to: claudeDst.appendingPathComponent(item),
                                   section: "Claude Code")
            }
            // Non-JSONL memory/docs inside ~/.claude/projects (e.g. MEMORY.md)
            let claudeProjects = claudeSrc.appendingPathComponent("projects", isDirectory: true)
            if fm.fileExists(atPath: claudeProjects.path) {
                try syncConfigItem(from: claudeProjects,
                                   to: claudeDst.appendingPathComponent("projects"),
                                   section: "Claude Code")
            }
        }

        // 2. Codex CLI (~/.codex)
        let codexSrc = home.appendingPathComponent(".codex", isDirectory: true)
        let codexValid = (try? codexSrc.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            && fm.fileExists(atPath: codexSrc.path)
        if codexValid {
            emitProgress(section: "Codex CLI", item: "~/.codex", force: true)
            let codexDst = root.appendingPathComponent("Codex CLI", isDirectory: true)
            for item in ["AGENTS.md", "instructions.md", "config.toml", "rules", "skills", "prompts", "automations"] {
                try syncConfigItem(from: codexSrc.appendingPathComponent(item),
                                   to: codexDst.appendingPathComponent(item),
                                   section: "Codex CLI")
            }
        }

        // 3. Gemini CLI & Antigravity (~/.gemini)
        let geminiSrc = home.appendingPathComponent(".gemini", isDirectory: true)
        let geminiValid = (try? geminiSrc.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            && fm.fileExists(atPath: geminiSrc.path)
        if geminiValid {
            emitProgress(section: "Gemini & Antigravity", item: "~/.gemini", force: true)
            let geminiDst = root.appendingPathComponent("Gemini CLI", isDirectory: true)
            for item in ["GEMINI.md", "skills", "rules"] {
                try syncConfigItem(from: geminiSrc.appendingPathComponent(item),
                                   to: geminiDst.appendingPathComponent(item),
                                   section: "Gemini & Antigravity")
            }
            let geminiConfig = geminiSrc.appendingPathComponent("config", isDirectory: true)
            if fm.fileExists(atPath: geminiConfig.path) {
                for item in ["skills", "plugins", "projects", "mcp_config.json", "config.json"] {
                    try syncConfigItem(from: geminiConfig.appendingPathComponent(item),
                                       to: geminiDst.appendingPathComponent("config").appendingPathComponent(item),
                                       section: "Gemini & Antigravity")
                }
            }
            let antigravityDir = geminiSrc.appendingPathComponent("antigravity", isDirectory: true)
            if fm.fileExists(atPath: antigravityDir.path) {
                let agySkills = antigravityDir.appendingPathComponent("skills", isDirectory: true)
                if fm.fileExists(atPath: agySkills.path) {
                    try syncConfigItem(from: agySkills, to: geminiDst.appendingPathComponent("antigravity-skills"),
                                       section: "Gemini & Antigravity")
                }
                let agyMCP = antigravityDir.appendingPathComponent("mcp", isDirectory: true)
                if fm.fileExists(atPath: agyMCP.path) {
                    try syncConfigItem(from: agyMCP,
                                       to: geminiDst.appendingPathComponent("antigravity/mcp"),
                                       section: "Gemini & Antigravity")
                }
                // Top-level markdown artifacts (plans, walkthroughs, task lists) in brain/<conv-id>/*.md only
                let brainDir = antigravityDir.appendingPathComponent("brain", isDirectory: true)
                if fm.fileExists(atPath: brainDir.path),
                   let convDirs = try? fm.contentsOfDirectory(at: brainDir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
                    for convDir in convDirs {
                        try checkCancelled()
                        let vals = try? convDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                        guard vals?.isSymbolicLink != true, vals?.isDirectory == true else { continue }
                        let files = (try? fm.contentsOfDirectory(at: convDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
                        for file in files where file.pathExtension.lowercased() == "md" {
                            let dstMD = geminiDst.appendingPathComponent("antigravity/brain")
                                .appendingPathComponent(convDir.lastPathComponent)
                                .appendingPathComponent(file.lastPathComponent)
                            try syncConfigItem(from: file, to: dstMD, section: "Gemini & Antigravity")
                        }
                    }
                }
            }
        }

        // 4. Shared Agent Skills (~/.agents)
        let agentsSrc = home.appendingPathComponent(".agents", isDirectory: true)
        if (try? agentsSrc.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
           fm.fileExists(atPath: agentsSrc.path) {
            emitProgress(section: "Agents Skills", item: "~/.agents", force: true)
            let agentsDst = root.appendingPathComponent("Agents Skills", isDirectory: true)
            for item in ["skills", "plugins", ".skill-lock.json"] {
                try syncConfigItem(from: agentsSrc.appendingPathComponent(item),
                                   to: agentsDst.appendingPathComponent(item),
                                   section: "Agents Skills")
            }
        }

        // 5. Cursor (~/.cursor)
        let cursorSrc = home.appendingPathComponent(".cursor", isDirectory: true)
        if (try? cursorSrc.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
           fm.fileExists(atPath: cursorSrc.path) {
            emitProgress(section: "Cursor", item: "~/.cursor", force: true)
            let cursorDst = root.appendingPathComponent("Cursor", isDirectory: true)
            for item in ["rules", "prompts", "skills", "mcp.json"] {
                try syncConfigItem(from: cursorSrc.appendingPathComponent(item),
                                   to: cursorDst.appendingPathComponent(item),
                                   section: "Cursor")
            }
        }

        // =====================================================================
        // PHASE 2: Stream Conversation Transcripts (.jsonl -> Clean Markdown)
        // =====================================================================
        if options.includeConversations {
            if claudeValid {
                var claudeTranscripts: [TranscriptCandidate] = []
                try collectTranscripts(
                    in: claudeSrc.appendingPathComponent("projects"),
                    baseDst: root.appendingPathComponent("Claude Code/projects"),
                    into: &claudeTranscripts
                )
                try processTranscripts(claudeTranscripts, section: "Claude Code")
            }

            if codexValid {
                var codexTranscripts: [TranscriptCandidate] = []
                try collectTranscripts(
                    in: codexSrc.appendingPathComponent("history.jsonl"),
                    baseDst: root.appendingPathComponent("Codex CLI/history.jsonl"),
                    into: &codexTranscripts
                )
                try collectTranscripts(
                    in: codexSrc.appendingPathComponent("sessions"),
                    baseDst: root.appendingPathComponent("Codex CLI/sessions"),
                    into: &codexTranscripts
                )
                try processTranscripts(codexTranscripts, section: "Codex CLI")
            }

            if geminiValid {
                let brainDir = geminiSrc.appendingPathComponent("antigravity/brain", isDirectory: true)
                if fm.fileExists(atPath: brainDir.path),
                   let convDirs = try? fm.contentsOfDirectory(at: brainDir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
                    var agyTranscripts: [TranscriptCandidate] = []
                    for convDir in convDirs {
                        let vals = try? convDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                        guard vals?.isSymbolicLink != true, vals?.isDirectory == true else { continue }
                        let logFile = convDir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                        guard let logVals = try? logFile.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                              logVals.isSymbolicLink != true,
                              logVals.isRegularFile == true else { continue }
                        let modDate = logVals.contentModificationDate ?? .distantPast
                        if let cutoffDate, modDate < cutoffDate { continue }
                        let dstBase = root.appendingPathComponent("Gemini CLI/antigravity/brain")
                            .appendingPathComponent(convDir.lastPathComponent)
                            .appendingPathComponent("transcript.jsonl")
                        agyTranscripts.append(TranscriptCandidate(
                            src: logFile,
                            dstJSONL: dstBase,
                            dstMD: dstBase.deletingPathExtension().appendingPathExtension("md"),
                            modDate: modDate,
                            fileSize: logVals.fileSize ?? 0
                        ))
                    }
                    try processTranscripts(agyTranscripts, section: "Gemini & Antigravity")
                }
            }
        }

        let orderedSections = ["Claude Code", "Codex CLI", "Gemini & Antigravity", "Agents Skills", "Cursor"]
            .filter { sections.contains($0) }

        return BackupSummary(filesCopied: copied, filesSkipped: skipped,
                             transcriptsConverted: converted,
                             sectionsBackedUp: orderedSections,
                             destinationPath: root.path)
    }

    public static func importWebExport(from fileURL: URL,
                                      destination: URL? = nil) throws -> Int {
        let fm = FileManager.default
        let sourceValues = try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard sourceValues?.isSymbolicLink != true, sourceValues?.isRegularFile == true else {
            throw RelayError("Файл экспорта недоступен или является символической ссылкой.")
        }
        if let size = sourceValues?.fileSize, size > maxImportBytes {
            throw RelayError("Файл экспорта слишком большой (более 250 МБ).")
        }

        let root = ((destination ?? defaultDestination()).appendingPathComponent("Web Chats", isDirectory: true)).standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])

        let jsonURL: URL
        var tempUnzip: URL?
        defer { if let tempUnzip { try? fm.removeItem(at: tempUnzip) } }

        if fileURL.pathExtension.lowercased() == "zip" {
            let dir = fm.temporaryDirectory.appendingPathComponent("relaydesk-webexport-\(UUID().uuidString)").standardizedFileURL
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            tempUnzip = dir
            let unzip = Run.call("/usr/bin/ditto", ["-x", "-k", fileURL.path, dir.path], timeout: 30)
            guard unzip.ok else { throw RelayError("Не удалось распаковать архив экспорта чатов.") }
            let candidate = dir.appendingPathComponent("conversations.json").standardizedFileURL
            let candidateValues = try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard candidate.path.hasPrefix(dir.path + "/"),
                  candidateValues?.isSymbolicLink != true,
                  candidateValues?.isRegularFile == true else {
                throw RelayError("В архиве не найден корректный файл conversations.json (экспорт Claude или ChatGPT).")
            }
            if let size = candidateValues?.fileSize, size > maxImportBytes {
                throw RelayError("Файл conversations.json превышает допустимый размер 250 МБ.")
            }
            jsonURL = candidate
        } else {
            jsonURL = fileURL
        }

        let data = try Data(contentsOf: jsonURL)
        guard data.count <= maxImportBytes else {
            throw RelayError("Файл conversations.json превышает допустимый размер 250 МБ.")
        }
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            throw RelayError("Не удалось прочитать conversations.json как список диалогов.")
        }

        var count = 0
        for (index, item) in list.enumerated() {
            try autoreleasepool {
                guard let markdown = formatWebConversation(item, index: index) else { return }
                let rawTitle = (item["name"] as? String) ?? (item["title"] as? String) ?? "chat-\(index + 1)"
                let safeName = sanitizeFilename(rawTitle)
                let rawID = (item["uuid"] as? String) ?? (item["id"] as? String) ?? "\(index + 1)"
                let safeID = sanitizeIDHint(rawID, fallback: "\(index + 1)")
                let outURL = root.appendingPathComponent("\(safeName)-\(safeID).md").standardizedFileURL
                guard outURL.path.hasPrefix(root.path + "/") else {
                    throw RelayError("Обнаружен небезопасный путь при импорте чата.")
                }
                let scrubbed = scrubSecretsInText(markdown)
                try Run.atomic(Data(scrubbed.utf8), at: outURL, permissions: 0o600)
                count += 1
            }
        }
        return count
    }

    public static func scrubSecretsInJSON(_ data: Data) -> Data {
        autoreleasepool {
            guard let obj = try? JSONSerialization.jsonObject(with: data) else {
                return Data(scrubSecretsInText(String(decoding: data, as: UTF8.self)).utf8)
            }
            let sanitized = scrubObject(obj)
            guard JSONSerialization.isValidJSONObject(sanitized),
                  let out = try? JSONSerialization.data(withJSONObject: sanitized, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
                return Data(scrubSecretsInText(String(decoding: data, as: UTF8.self)).utf8)
            }
            return out
        }
    }

    public static func scrubSecretsInUTF8Data(_ raw: Data) -> Data {
        guard !raw.isEmpty else { return raw }
        let needsCheck: Bool = raw.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return false }
            return bufferMayContainSecret(base, count: buf.count)
        }
        guard needsCheck else { return raw }
        let text = String(decoding: raw, as: UTF8.self)
        let scrubbed = scrubSecretsInText(text)
        return scrubbed == text ? raw : Data(scrubbed.utf8)
    }

    public static func scrubSecretsInText(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var probe = text
        let matchedTokens: [Int] = probe.withUTF8 { buf in
            guard let base = buf.baseAddress else { return [] }
            var indices: [Int] = []
            for (idx, entry) in fastTokenRegexes.enumerated() {
                if entry.markers.contains(where: { m in memmem(base, buf.count, m, m.count) != nil }) {
                    indices.append(idx)
                }
            }
            return indices
        }

        var result = probe
        for idx in matchedTokens {
            let entry = fastTokenRegexes[idx]
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = entry.regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: entry.replacement)
        }

        // Fast SIMD byte scan over lines before creating any Swift Substring/String or running NSRegularExpression.
        let candidateLines: Bool = result.withUTF8 { buf in
            guard let base = buf.baseAddress else { return false }
            return bufferHasKeyValueCandidateLine(base, count: buf.count)
        }
        guard candidateLines else { return result }

        var changed = false
        var outLines: [String] = []
        let lines = result.split(separator: "\n", omittingEmptySubsequences: false)
        outLines.reserveCapacity(lines.count)

        for lineSub in lines {
            var lineStr = String(lineSub)
            let isCandidate: Bool = lineStr.withUTF8 { lbuf in
                guard let lbase = lbuf.baseAddress else { return false }
                return sliceIsKeyValueCandidate(lbase, count: lbuf.count)
            }
            if isCandidate {
                if let quotedRegex = lineKeyValueSecretRegex {
                    let r = NSRange(lineStr.startIndex..<lineStr.endIndex, in: lineStr)
                    let next = quotedRegex.stringByReplacingMatches(in: lineStr, options: [], range: r, withTemplate: "$1$2$3[REDACTED]$5")
                    if next != lineStr {
                        lineStr = next
                        changed = true
                    }
                }
                if let unquotedRegex = unquotedKeyValueSecretRegex {
                    let r = NSRange(lineStr.startIndex..<lineStr.endIndex, in: lineStr)
                    let next = unquotedRegex.stringByReplacingMatches(in: lineStr, options: [], range: r, withTemplate: "$1$2[REDACTED]")
                    if next != lineStr {
                        lineStr = next
                        changed = true
                    }
                }
            }
            outLines.append(lineStr)
        }
        return changed ? outLines.joined(separator: "\n") : result
    }

    private static func bufferMayContainSecret(_ base: UnsafePointer<UInt8>, count: Int) -> Bool {
        for entry in fastTokenRegexes {
            for m in entry.markers where memmem(base, count, m, m.count) != nil {
                return true
            }
        }
        return bufferHasKeyValueCandidateLine(base, count: count)
    }

    private static func bufferHasKeyValueCandidateLine(_ base: UnsafePointer<UInt8>, count: Int) -> Bool {
        guard count >= 6 else { return false }
        guard memchr(base, 0x3A, count) != nil || memchr(base, 0x3D, count) != nil else { return false }
        var lineStart = 0
        while lineStart < count {
            let rem = count - lineStart
            let nlPtr = memchr(base.advanced(by: lineStart), 0x0A, rem)
            let lineLen: Int
            if let nlPtr {
                lineLen = UnsafePointer<UInt8>(OpaquePointer(nlPtr)) - base.advanced(by: lineStart)
            } else {
                lineLen = rem
            }
            if sliceIsKeyValueCandidate(base.advanced(by: lineStart), count: lineLen) {
                return true
            }
            lineStart += lineLen + 1
        }
        return false
    }

    private static func sliceIsKeyValueCandidate(_ base: UnsafePointer<UInt8>, count: Int) -> Bool {
        guard count >= 6 && count <= 2048 else { return false }
        guard memchr(base, 0x3A, count) != nil || memchr(base, 0x3D, count) != nil else { return false }
        for kw in keyValueMarkersUTF8 {
            let klen = kw.count
            guard count >= klen else { continue }
            let limit = count - klen
            let first = kw[0]
            var i = 0
            while i <= limit {
                if (base[i] | 0x20) == first {
                    var ok = true
                    var j = 1
                    while j < klen {
                        if (base[i + j] | 0x20) != kw[j] {
                            ok = false
                            break
                        }
                        j += 1
                    }
                    if ok { return true }
                }
                i += 1
            }
        }
        return false
    }

    private static func scrubSecretsInJSONL(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var outLines: [String] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        outLines.reserveCapacity(lines.count)
        for lineSub in lines {
            if lineSub.utf8.count > maxStreamLineBytes {
                outLines.append("{\"redacted_oversized_line\":true}")
            } else {
                outLines.append(scrubSecretsInText(String(lineSub)))
            }
        }
        return outLines.joined(separator: "\n")
    }

    private static func scrubObject(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var copy: [String: Any] = [:]
            for (k, v) in dict {
                let upper = k.uppercased()
                if secretKeyPatterns.contains(where: { upper.contains($0) }) {
                    copy[k] = "[REDACTED]"
                } else {
                    copy[k] = scrubObject(v)
                }
            }
            return copy
        }
        if let arr = value as? [Any] {
            return arr.map(scrubObject)
        }
        if let str = value as? String {
            return scrubSecretsInText(str)
        }
        return value
    }

    /// Streams a .jsonl file in fixed 64 KB chunks with per-chunk autoreleasepool drainage.
    /// Memory stays O(1) regardless of whether the source file is 100 KB or 500 MB.
    public static func streamJSONLToMarkdown(from url: URL,
                                             title: String,
                                             checkCancelled: (() throws -> Void)? = nil) throws -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var markdownLines: [String] = ["# \(title)", ""]
        var markdownBytes = title.utf8.count + 4
        var hasMessages = false
        var truncatedOutput = false

        var carry = Data()
        carry.reserveCapacity(16 * 1024)
        var discardingOversizedLine = false

        func processLine(_ lineData: Data) {
            guard !lineData.isEmpty, lineData.count <= maxStreamLineBytes else { return }
            guard lineMatchesConversationRole(lineData) else { return }
            autoreleasepool {
                guard let obj = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any],
                      let turn = extractConversationTurn(from: obj) else { return }
                let clean = scrubSecretsInText(turn.text)
                guard !clean.isEmpty else { return }
                hasMessages = true
                let heading = turn.isAssistant ? "### Assistant" : "### User"
                let addedBytes = heading.utf8.count + clean.utf8.count + 4
                if markdownBytes + addedBytes > maxMarkdownOutputBytes {
                    truncatedOutput = true
                    return
                }
                markdownLines.append(heading)
                markdownLines.append("")
                markdownLines.append(clean)
                markdownLines.append("")
                markdownBytes += addedBytes
            }
        }

        while !truncatedOutput {
            try checkCancelled?()
            let shouldStop: Bool = autoreleasepool {
                guard let chunk = try? handle.read(upToCount: streamChunkBytes), !chunk.isEmpty else {
                    return true
                }
                var slice = chunk[...]
                while let nlIndex = slice.firstIndex(of: 0x0A) {
                    let segment = slice[..<nlIndex]
                    slice = slice[slice.index(after: nlIndex)...]

                    if discardingOversizedLine {
                        discardingOversizedLine = false
                        carry.removeAll(keepingCapacity: true)
                        continue
                    }

                    if carry.isEmpty {
                        if segment.count <= maxStreamLineBytes {
                            processLine(Data(segment))
                        }
                    } else if carry.count + segment.count <= maxStreamLineBytes {
                        carry.append(contentsOf: segment)
                        processLine(carry)
                        carry.removeAll(keepingCapacity: true)
                    } else {
                        carry.removeAll(keepingCapacity: true)
                    }

                    if truncatedOutput { return true }
                }

                if !slice.isEmpty {
                    if discardingOversizedLine {
                        // Keep dropping bytes until the next newline.
                    } else if carry.count + slice.count <= maxStreamLineBytes {
                        carry.append(contentsOf: slice)
                    } else {
                        carry.removeAll(keepingCapacity: true)
                        discardingOversizedLine = true
                    }
                }
                return false
            }
            if shouldStop { break }
        }

        if !discardingOversizedLine && !truncatedOutput && !carry.isEmpty {
            processLine(carry)
        }
        if truncatedOutput {
            markdownLines.append("_(…диалог сокращён для экономии места…)_")
            markdownLines.append("")
        }
        return hasMessages ? markdownLines.joined(separator: "\n") : nil
    }

    public static func convertJSONLToMarkdown(_ data: Data, title: String) -> String? {
        var markdownLines: [String] = ["# \(title)", ""]
        var hasMessages = false
        var start = data.startIndex
        let end = data.endIndex

        while start < end {
            let lineEnd = data[start..<end].firstIndex(of: 0x0A) ?? end
            let lineData = data[start..<lineEnd]
            start = lineEnd < end ? data.index(after: lineEnd) : end

            guard !lineData.isEmpty, lineData.count <= maxStreamLineBytes else { continue }
            guard lineMatchesConversationRole(Data(lineData)) else { continue }
            autoreleasepool {
                guard let obj = (try? JSONSerialization.jsonObject(with: Data(lineData))) as? [String: Any],
                      let turn = extractConversationTurn(from: obj) else { return }
                let clean = scrubSecretsInText(turn.text)
                guard !clean.isEmpty else { return }
                hasMessages = true
                markdownLines.append(turn.isAssistant ? "### Assistant" : "### User")
                markdownLines.append("")
                markdownLines.append(clean)
                markdownLines.append("")
            }
        }
        return hasMessages ? markdownLines.joined(separator: "\n") : nil
    }

    private static func lineMatchesConversationRole(_ data: Data) -> Bool {
        for skip in skipLineByteMarkers where containsBytes(data, needle: skip) {
            return false
        }
        for marker in roleByteMarkers where containsBytes(data, needle: marker) {
            return true
        }
        return false
    }

    private static func containsBytes(_ haystack: Data, needle: [UInt8]) -> Bool {
        let n = needle.count
        guard haystack.count >= n, n > 0 else { return false }
        return haystack.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return false }
            return memmem(base, rawBuf.count, needle, n) != nil
        }
    }

    private static func extractConversationTurn(from obj: [String: Any]) -> (isAssistant: Bool, text: String)? {
        let topType = (obj["type"] as? String) ?? ""

        // 1. Antigravity compact transcript format: USER_INPUT / PLANNER_RESPONSE
        if topType == "USER_INPUT" || topType == "PLANNER_RESPONSE" {
            guard let text = extractText(from: obj["content"] ?? obj["text"]), !text.isEmpty else { return nil }
            return (isAssistant: topType == "PLANNER_RESPONSE", text: text)
        }

        // 2. Codex CLI session format: {"type":"response_item","payload":{"type":"message","role":"user"|"assistant","content":[...]}}
        if topType == "response_item",
           let payload = obj["payload"] as? [String: Any],
           let role = (payload["role"] as? String)?.lowercased(),
           ["user", "assistant", "human"].contains(role) {
            guard let text = extractText(from: payload["content"] ?? payload["text"]), !text.isEmpty else { return nil }
            return (isAssistant: role == "assistant", text: text)
        }

        // 3. Claude Code & generic JSONL format
        if topType.hasPrefix("api-request") || topType == "system" || topType == "progress" {
            return nil
        }
        let role = (topType.isEmpty ? nil : topType)
            ?? (obj["role"] as? String)
            ?? ((obj["message"] as? [String: Any])?["role"] as? String)
        guard let lowerRole = role?.lowercased(),
              ["user", "assistant", "human"].contains(lowerRole) else {
            return nil
        }
        guard let text = extractText(from: obj["message"] ?? obj["content"] ?? obj["text"]),
              !text.isEmpty else {
            return nil
        }
        return (isAssistant: lowerRole == "assistant", text: text)
    }

    private static func formatWebConversation(_ item: [String: Any], index: Int) -> String? {
        let title = (item["name"] as? String) ?? (item["title"] as? String) ?? "Chat \(index + 1)"
        var blocks: [String] = ["# \(title)", ""]
        if let messages = item["chat_messages"] as? [[String: Any]] {
            for msg in messages {
                let sender = (msg["sender"] as? String) ?? "user"
                let text = (msg["text"] as? String) ?? extractText(from: msg["content"]) ?? ""
                guard !text.isEmpty else { continue }
                blocks.append(sender.lowercased() == "human" ? "### User" : "### Assistant")
                blocks.append("")
                blocks.append(text)
                blocks.append("")
            }
            return blocks.count > 2 ? blocks.joined(separator: "\n") : nil
        }
        if let mapping = item["mapping"] as? [String: [String: Any]] {
            let ordered = mapping.values.sorted {
                let t1 = (($0["message"] as? [String: Any])?["create_time"] as? Double) ?? 0
                let t2 = (($1["message"] as? [String: Any])?["create_time"] as? Double) ?? 0
                return t1 < t2
            }
            for node in ordered {
                guard let msg = node["message"] as? [String: Any],
                      let author = (msg["author"] as? [String: Any])?["role"] as? String,
                      ["user", "assistant"].contains(author),
                      let content = msg["content"] as? [String: Any],
                      let parts = content["parts"] as? [Any] else { continue }
                let text = parts.compactMap { $0 as? String }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                blocks.append(author == "user" ? "### User" : "### Assistant")
                blocks.append("")
                blocks.append(text)
                blocks.append("")
            }
            return blocks.count > 2 ? blocks.joined(separator: "\n") : nil
        }
        return nil
    }

    private static func extractText(from value: Any?) -> String? {
        if let text = value as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let dict = value as? [String: Any] {
            if let content = dict["content"] { return extractText(from: content) }
            if let text = dict["text"] as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        if let array = value as? [Any] {
            let parts = array.compactMap { item -> String? in
                if let s = item as? String { return s }
                if let d = item as? [String: Any] {
                    let t = (d["type"] as? String) ?? ""
                    if t == "thinking" || t == "tool_use" || t == "tool_result" { return nil }
                    if let text = d["text"] as? String { return text }
                }
                return nil
            }
            let joined = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>.")
        let clean = raw.components(separatedBy: invalid).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(clean.prefix(48))
        return prefix.isEmpty ? "chat" : prefix
    }

    private static func sanitizeIDHint(_ raw: String, fallback: String) -> String {
        let filtered = String(raw.unicodeScalars.filter {
            ($0.value >= 48 && $0.value <= 57) ||
            ($0.value >= 65 && $0.value <= 90) ||
            ($0.value >= 97 && $0.value <= 122) ||
            $0 == "-" || $0 == "_"
        }.prefix(8))
        return filtered.isEmpty ? fallback : filtered
    }
}
