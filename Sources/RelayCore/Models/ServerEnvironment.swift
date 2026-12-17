import Foundation

public struct ServerLocale: Codable, Equatable, Sendable {
    public var countryCode: String?
    public var timezone: String?
    public var language: String?
    public var posixLocale: String?
    public var appleLocale: String?

    public init(countryCode: String? = nil, timezone: String? = nil,
                language: String? = nil, posixLocale: String? = nil, appleLocale: String? = nil) {
        self.countryCode = countryCode
        self.timezone = timezone
        self.language = language
        self.posixLocale = posixLocale
        self.appleLocale = appleLocale
    }

    public var valid: Bool {
        (countryCode == nil || InputRules.countryCode(countryCode!))
            && (timezone == nil || InputRules.timezone(timezone!))
            && (language == nil || InputRules.languageTag(language!))
            && (posixLocale == nil || InputRules.posixLocale(posixLocale!))
            && (appleLocale == nil || InputRules.languageTag(appleLocale!))
    }

    public var isEmpty: Bool {
        countryCode == nil && timezone == nil && language == nil && posixLocale == nil && appleLocale == nil
    }

    public var summary: String? {
        let parts = [countryCode, timezone, language].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public var resolvedAppleLocale: String? {
        if let appleLocale, InputRules.languageTag(appleLocale) { return appleLocale }
        if let posixLocale, let base = posixLocale.split(separator: ".").first {
            let candidate = String(base)
            if InputRules.languageTag(candidate) { return candidate }
        }
        if let language, InputRules.languageTag(language) {
            return language.replacingOccurrences(of: "-", with: "_")
        }
        return nil
    }

    public var resolvedLanguageEnv: String? {
        guard let language, InputRules.languageTag(language) else { return nil }
        let normalized = language.replacingOccurrences(of: "-", with: "_")
        let base = language.split(separator: "-").first.map(String.init)
        if let base, base != normalized {
            return "\(normalized):\(base)"
        }
        return normalized
    }

    private static let countryDefaults: [String: (language: String, posix: String, apple: String)] = [
        "US": ("en-US", "en_US.UTF-8", "en_US"),
        "GB": ("en-GB", "en_GB.UTF-8", "en_GB"),
        "CA": ("en-CA", "en_CA.UTF-8", "en_CA"),
        "AU": ("en-AU", "en_AU.UTF-8", "en_AU"),
        "NZ": ("en-NZ", "en_NZ.UTF-8", "en_NZ"),
        "IE": ("en-IE", "en_IE.UTF-8", "en_IE"),
        "SG": ("en-SG", "en_SG.UTF-8", "en_SG"),
        "IN": ("en-IN", "en_IN.UTF-8", "en_IN"),
        "DE": ("de-DE", "de_DE.UTF-8", "de_DE"),
        "AT": ("de-AT", "de_AT.UTF-8", "de_AT"),
        "CH": ("de-CH", "de_CH.UTF-8", "de_CH"),
        "NL": ("nl-NL", "nl_NL.UTF-8", "nl_NL"),
        "BE": ("nl-BE", "nl_BE.UTF-8", "nl_BE"),
        "FR": ("fr-FR", "fr_FR.UTF-8", "fr_FR"),
        "LU": ("fr-LU", "fr_LU.UTF-8", "fr_LU"),
        "FI": ("fi-FI", "fi_FI.UTF-8", "fi_FI"),
        "SE": ("sv-SE", "sv_SE.UTF-8", "sv_SE"),
        "NO": ("nb-NO", "nb_NO.UTF-8", "nb_NO"),
        "DK": ("da-DK", "da_DK.UTF-8", "da_DK"),
        "IS": ("is-IS", "is_IS.UTF-8", "is_IS"),
        "ES": ("es-ES", "es_ES.UTF-8", "es_ES"),
        "MX": ("es-MX", "es_MX.UTF-8", "es_MX"),
        "AR": ("es-AR", "es_AR.UTF-8", "es_AR"),
        "IT": ("it-IT", "it_IT.UTF-8", "it_IT"),
        "PT": ("pt-PT", "pt_PT.UTF-8", "pt_PT"),
        "BR": ("pt-BR", "pt_BR.UTF-8", "pt_BR"),
        "PL": ("pl-PL", "pl_PL.UTF-8", "pl_PL"),
        "CZ": ("cs-CZ", "cs_CZ.UTF-8", "cs_CZ"),
        "SK": ("sk-SK", "sk_SK.UTF-8", "sk_SK"),
        "RO": ("ro-RO", "ro_RO.UTF-8", "ro_RO"),
        "MD": ("ro-MD", "ro_MD.UTF-8", "ro_MD"),
        "HU": ("hu-HU", "hu_HU.UTF-8", "hu_HU"),
        "BG": ("bg-BG", "bg_BG.UTF-8", "bg_BG"),
        "HR": ("hr-HR", "hr_HR.UTF-8", "hr_HR"),
        "RS": ("sr-RS", "sr_RS.UTF-8", "sr_RS"),
        "GR": ("el-GR", "el_GR.UTF-8", "el_GR"),
        "TR": ("tr-TR", "tr_TR.UTF-8", "tr_TR"),
        "LT": ("lt-LT", "lt_LT.UTF-8", "lt_LT"),
        "LV": ("lv-LV", "lv_LV.UTF-8", "lv_LV"),
        "EE": ("et-EE", "et_EE.UTF-8", "et_EE"),
        "JP": ("ja-JP", "ja_JP.UTF-8", "ja_JP"),
        "KR": ("ko-KR", "ko_KR.UTF-8", "ko_KR"),
        "HK": ("zh-HK", "zh_HK.UTF-8", "zh_HK"),
        "TW": ("zh-TW", "zh_TW.UTF-8", "zh_TW"),
        "AE": ("ar-AE", "ar_AE.UTF-8", "ar_AE"),
        "IL": ("he-IL", "he_IL.UTF-8", "he_IL"),
        "UA": ("uk-UA", "uk_UA.UTF-8", "uk_UA"),
        "KZ": ("ru-KZ", "ru_KZ.UTF-8", "ru_KZ"),
        "GE": ("ka-GE", "ka_GE.UTF-8", "ka_GE"),
        "AM": ("hy-AM", "hy_AM.UTF-8", "hy_AM"),
        "RU": ("ru-RU", "ru_RU.UTF-8", "ru_RU"),
    ]

    public static func from(countryCode rawCountry: String?, timezone rawTimezone: String?) -> ServerLocale? {
        let country = rawCountry?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let validCountry = country.flatMap { InputRules.countryCode($0) ? $0 : nil }
        let tz = rawTimezone?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validTZ = tz.flatMap { InputRules.timezone($0) ? $0 : nil }
        guard validCountry != nil || validTZ != nil else { return nil }
        let preset = validCountry.flatMap { countryDefaults[$0] } ?? ("en-US", "en_US.UTF-8", "en_US")
        return ServerLocale(countryCode: validCountry,
                            timezone: validTZ,
                            language: preset.language,
                            posixLocale: preset.posix,
                            appleLocale: preset.apple)
    }

    public static func custom(countryCode: String? = nil, timezone: String?,
                              language: String?, posixLocale: String?) -> ServerLocale? {
        func clean(_ s: String?) -> String? {
            guard let s else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        let cc = clean(countryCode)?.uppercased()
        let tz = clean(timezone)
        let lang = clean(language)
        let posix = clean(posixLocale) ?? lang.map { $0.replacingOccurrences(of: "-", with: "_") + ".UTF-8" }
        let apple = posix?.split(separator: ".").first.map(String.init)
            ?? lang?.replacingOccurrences(of: "-", with: "_")
        let result = ServerLocale(countryCode: cc, timezone: tz, language: lang, posixLocale: posix, appleLocale: apple)
        return result.isEmpty ? nil : result
    }
}

public struct PrivacySettings: Codable, Equatable, Sendable {
    public static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    public var syncServerLocale: Bool
    public var protectWebRTC: Bool
    public var disableClaudeTelemetry: Bool
    public var overrideUserAgent: Bool
    public var customUserAgent: String?
    public var extraProtectedGroups: Set<AIDomainGroup>
    public var customProtectedDomains: [String]

    public init(syncServerLocale: Bool = true, protectWebRTC: Bool = true,
                disableClaudeTelemetry: Bool = true, overrideUserAgent: Bool = true,
                customUserAgent: String? = nil,
                extraProtectedGroups: Set<AIDomainGroup> = [],
                customProtectedDomains: [String] = []) {
        self.syncServerLocale = syncServerLocale
        self.protectWebRTC = protectWebRTC
        self.disableClaudeTelemetry = disableClaudeTelemetry
        self.overrideUserAgent = overrideUserAgent
        self.customUserAgent = customUserAgent
        self.extraProtectedGroups = extraProtectedGroups
        self.customProtectedDomains = customProtectedDomains
    }

    private enum CodingKeys: String, CodingKey {
        case syncServerLocale, protectWebRTC, disableClaudeTelemetry, overrideUserAgent, customUserAgent
        case extraProtectedGroups, customProtectedDomains
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        syncServerLocale = try c.decodeIfPresent(Bool.self, forKey: .syncServerLocale) ?? true
        protectWebRTC = try c.decodeIfPresent(Bool.self, forKey: .protectWebRTC) ?? true
        disableClaudeTelemetry = try c.decodeIfPresent(Bool.self, forKey: .disableClaudeTelemetry) ?? true
        overrideUserAgent = try c.decodeIfPresent(Bool.self, forKey: .overrideUserAgent) ?? true
        customUserAgent = try c.decodeIfPresent(String.self, forKey: .customUserAgent)
        extraProtectedGroups = try c.decodeIfPresent(Set<AIDomainGroup>.self, forKey: .extraProtectedGroups) ?? []
        customProtectedDomains = try c.decodeIfPresent([String].self, forKey: .customProtectedDomains) ?? []
    }

    public var protectedDomains: [String] {
        AIDomainSet.allDomains(groups: extraProtectedGroups, custom: customProtectedDomains)
    }

    public var effectiveUserAgent: String? {
        guard overrideUserAgent else { return nil }
        if let customUserAgent {
            let trimmed = customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, InputRules.userAgent(trimmed) { return trimmed }
        }
        return Self.defaultUserAgent
    }

    public var valid: Bool {
        let validUA: Bool
        if let customUserAgent {
            let trimmed = customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
            validUA = trimmed.isEmpty || InputRules.userAgent(trimmed)
        } else {
            validUA = true
        }
        return validUA && customProtectedDomains.allSatisfy { InputRules.host($0) && !InputRules.ip($0) }
    }
}

public enum ClientLaunchConfig {
    public static let managedCodeEnvKeys = [
        "TZ", "LANG", "LC_ALL", "LC_CTYPE", "LC_MESSAGES", "LC_TIME", "LANGUAGE",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING",
    ]

    public static func environment(for service: ProxyService, proxyURL: String,
                                   profiles: Profiles, includeLocalhostBypass: Bool) -> [String: String] {
        var values: [String: String] = [:]
        for key in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"] {
            values[key] = proxyURL
        }
        let bypass = includeLocalhostBypass ? "localhost,127.0.0.1,::1" : ""
        values["NO_PROXY"] = bypass
        values["no_proxy"] = bypass
        values["NODE_USE_ENV_PROXY"] = "1"

        let privacy = profiles.privacy
        if privacy.syncServerLocale, let locale = profiles.active(for: service)?.locale, locale.valid {
            if let tz = locale.timezone {
                values["TZ"] = tz
            }
            if let posix = locale.posixLocale {
                values["LANG"] = posix
                values["LC_ALL"] = posix
                values["LC_CTYPE"] = posix
                values["LC_MESSAGES"] = posix
                values["LC_TIME"] = posix
            }
            if let languageEnv = locale.resolvedLanguageEnv {
                values["LANGUAGE"] = languageEnv
            }
        }
        if service == .claude && privacy.disableClaudeTelemetry {
            values["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
            values["DISABLE_TELEMETRY"] = "1"
            values["DISABLE_ERROR_REPORTING"] = "1"
        }
        return values
    }

    public static func electronArguments(for service: ProxyService, proxyURL: String,
                                         profiles: Profiles, extraArguments: [String] = []) -> [String] {
        var args = [
            "--proxy-server=\(proxyURL)",
            "--proxy-bypass-list=localhost;127.0.0.1;[::1]",
            "--disable-quic",
        ]
        let privacy = profiles.privacy
        if privacy.protectWebRTC {
            args.append("--force-webrtc-ip-handling-policy=disable_non_proxied_udp")
        }
        if privacy.syncServerLocale, let locale = profiles.active(for: service)?.locale, locale.valid {
            if let language = locale.language {
                args.append("--lang=\(language)")
                args.append("-AppleLanguages")
                args.append("(\(language))")
            }
            if let apple = locale.resolvedAppleLocale {
                args.append("-AppleLocale")
                args.append(apple)
            }
        }
        if let userAgent = privacy.effectiveUserAgent {
            args.append("--user-agent=\(userAgent)")
        }
        args.append(contentsOf: extraArguments)
        return args
    }
}
