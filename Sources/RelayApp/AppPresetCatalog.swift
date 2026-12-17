import Foundation
import RelayCore

struct AppPreset: Identifiable, Sendable {
    let id: String
    let name: String
    let category: String
    let target: AppTarget
    let defaultService: ProxyService
    let hint: String
}

enum AppPresetCatalog {
    static let all: [AppPreset] = [
        // ИИ-приложения
        AppPreset(id: ClientRouting.desktop, name: "Claude Desktop", category: "ИИ",
                  target: AppTarget(id: ClientRouting.desktop, name: "Claude Desktop", team: "Q6L2SF6YDW"),
                  defaultService: .claude, hint: "Настольный клиент Anthropic"),
        AppPreset(id: "com.anthropic.claude-code", name: "Claude Code", category: "ИИ",
                  target: AppTarget(id: "com.anthropic.claude-code", name: "Claude Code", team: "Q6L2SF6YDW",
                                    launchArgument: ProtectedClaude.cliFlag),
                  defaultService: .claude, hint: "CLI-агент Anthropic"),
        AppPreset(id: "com.openai.chat", name: "ChatGPT", category: "ИИ",
                  target: AppTarget(id: "com.openai.chat", name: "ChatGPT", team: "2DC432GLL2",
                                    alternateBundleIDs: ["com.openai.codex"]),
                  defaultService: .claude, hint: "Настольное приложение OpenAI"),
        AppPreset(id: "ai.perplexity.mac", name: "Perplexity", category: "ИИ",
                  target: AppTarget(id: "ai.perplexity.mac", name: "Perplexity", team: "7S8W4W365S"),
                  defaultService: .claude, hint: "Настольное приложение Perplexity"),

        // ИИ-редакторы и CLI-агенты
        AppPreset(id: "com.google.antigravity", name: "Antigravity", category: "Код и CLI",
                  target: AppTarget(id: "com.google.antigravity", name: "Antigravity", team: "EQHXZ8M8AV"),
                  defaultService: .antigravity, hint: "IDE Antigravity"),
        AppPreset(id: "dev.bb.desktop", name: "BB", category: "Код и CLI",
                  target: AppTarget(id: "dev.bb.desktop", name: "BB", team: "9QCU24SXK5"),
                  defaultService: .bb, hint: "Клиент BB"),
        AppPreset(id: "com.todesktop.230313mzl4w4u92", name: "Cursor", category: "Код и CLI",
                  target: AppTarget(id: "com.todesktop.230313mzl4w4u92", name: "Cursor", team: "VDXQ22DGB9"),
                  defaultService: .claude, hint: "AI IDE Cursor"),
        AppPreset(id: "com.exafunction.windsurf", name: "Windsurf", category: "Код и CLI",
                  target: AppTarget(id: "com.exafunction.windsurf", name: "Windsurf", team: "83Z2LHX6XW"),
                  defaultService: .claude, hint: "AI IDE Windsurf"),
        AppPreset(id: "com.microsoft.VSCode", name: "Visual Studio Code", category: "Код и CLI",
                  target: AppTarget(id: "com.microsoft.VSCode", name: "Visual Studio Code", team: "UBF8T346G9"),
                  defaultService: .claude, hint: "VS Code + GitHub Copilot"),
        AppPreset(id: "cli.codex", name: "Codex CLI", category: "Код и CLI",
                  target: AppTarget(id: "cli.codex", name: "Codex CLI", team: nil, binaryName: "codex"),
                  defaultService: .claude, hint: "Консольный агент OpenAI Codex"),
        AppPreset(id: "cli.gemini", name: "Gemini CLI", category: "Код и CLI",
                  target: AppTarget(id: "cli.gemini", name: "Gemini CLI", team: nil, binaryName: "gemini"),
                  defaultService: .antigravity, hint: "Консольный агент Google Gemini"),
        AppPreset(id: "cli.opencode", name: "OpenCode", category: "Код и CLI",
                  target: AppTarget(id: "cli.opencode", name: "OpenCode", team: nil, binaryName: "opencode"),
                  defaultService: .claude, hint: "Консольный агент OpenCode"),

        // Работа, браузеры и мессенджеры
        AppPreset(id: "com.figma.Desktop", name: "Figma", category: "Работа",
                  target: AppTarget(id: "com.figma.Desktop", name: "Figma", team: "T8RA8NE3B7"),
                  defaultService: .claude, hint: "Редактор Figma"),
        AppPreset(id: "ru.keepcoder.Telegram", name: "Telegram", category: "Работа",
                  target: AppTarget(id: "ru.keepcoder.Telegram", name: "Telegram", team: "6N38VWS5BX"),
                  defaultService: .claude, hint: "Мессенджер Telegram (App Store)"),
        AppPreset(id: "com.tdesktop.Telegram", name: "Telegram Desktop", category: "Работа",
                  target: AppTarget(id: "com.tdesktop.Telegram", name: "Telegram Desktop", team: "C67CF9S4VU"),
                  defaultService: .claude, hint: "Мессенджер Telegram Desktop"),
        AppPreset(id: "com.hnc.Discord", name: "Discord", category: "Работа",
                  target: AppTarget(id: "com.hnc.Discord", name: "Discord", team: "53Q6R32WPB"),
                  defaultService: .claude, hint: "Мессенджер Discord"),
        AppPreset(id: "com.google.Chrome", name: "Google Chrome", category: "Браузеры",
                  target: AppTarget(id: "com.google.Chrome", name: "Google Chrome", team: "EQHXZ8M8AV"),
                  defaultService: .claude, hint: "Пауза всех окон Chrome при сбое"),
        AppPreset(id: "com.brave.Browser", name: "Brave Browser", category: "Браузеры",
                  target: AppTarget(id: "com.brave.Browser", name: "Brave Browser", team: "KL8N8XSYF4"),
                  defaultService: .claude, hint: "Пауза всех окон Brave при сбое"),
        AppPreset(id: "org.mozilla.firefox", name: "Firefox", category: "Браузеры",
                  target: AppTarget(id: "org.mozilla.firefox", name: "Firefox", team: "43AQ936H96"),
                  defaultService: .claude, hint: "Пауза всех окон Firefox при сбое"),
        AppPreset(id: "company.thebrowser.Browser", name: "Arc", category: "Браузеры",
                  target: AppTarget(id: "company.thebrowser.Browser", name: "Arc", team: "S6N382Y83G"),
                  defaultService: .claude, hint: "Пауза всех окон Arc при сбое")
    ]
}
