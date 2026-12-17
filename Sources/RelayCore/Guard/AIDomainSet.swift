import Foundation

public enum AIDomainGroup: String, Codable, CaseIterable, Identifiable, Sendable {
    case openai
    case gemini
    case perplexity
    case codingIDEs

    public var id: Self { self }

    public var title: String {
        switch self {
        case .openai: return "ChatGPT / OpenAI"
        case .gemini: return "Google Gemini / AI Studio"
        case .perplexity: return "Perplexity"
        case .codingIDEs: return "Cursor / Windsurf"
        }
    }

    public var domains: [String] {
        switch self {
        case .openai:
            return ["chatgpt.com", "openai.com", "oaistatic.com", "oaiusercontent.com", "livekit.cloud", "sora.com"]
        case .gemini:
            return ["gemini.google.com", "aistudio.google.com", "generativelanguage.googleapis.com",
                    "makersuite.google.com", "clients6.google.com",
                    "content-alkalimakersuite-pa.googleapis.com", "accounts.google.com"]
        case .perplexity:
            return ["perplexity.ai", "pplx.ai"]
        case .codingIDEs:
            return ["cursor.com", "cursor.sh", "cursorapi.com", "codeium.com",
                    "codeiumdata.com", "windsurf.com", "windsurf.build", "exa.ai"]
        }
    }
}

public enum AIDomainSet {
    public static func allDomains(base: [String] = ClientRouting.domains,
                                  groups: Set<AIDomainGroup> = [],
                                  custom: [String] = []) -> [String] {
        var result: [String] = []
        func appendUnique(_ list: [String]) {
            for item in list {
                let normalized = item.trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    .lowercased()
                guard !normalized.isEmpty, !result.contains(normalized) else { continue }
                result.append(normalized)
            }
        }
        appendUnique(base)
        for group in AIDomainGroup.allCases where groups.contains(group) {
            appendUnique(group.domains)
        }
        appendUnique(custom)
        return result
    }

    public static func parseCustomDomains(_ raw: String) throws -> [String] {
        var result: [String] = []
        for token in raw.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }) {
            let domain = String(token)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased()
            guard domain.contains("."), !InputRules.ip(domain), InputRules.host(domain) else {
                throw RelayError("Некорректный домен «\(token)». Укажите домен без https://, например chat.example.com")
            }
            if !result.contains(domain) { result.append(domain) }
        }
        return result
    }
}
