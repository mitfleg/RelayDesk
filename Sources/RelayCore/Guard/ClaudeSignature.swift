import Darwin
import Foundation
import Security

public enum ClaudeSignature {
    private static let flags = SecCSFlags(rawValue: 0)
    private static let codeIdentifier = "com.anthropic.claude-code"
    private static let codeRequirement = makeRequirement(for: [codeIdentifier])
    private static let desktopRequirement = makeRequirement(for: [ClientRouting.desktop, ClientRouting.desktop + ".helper"])
    private static let clientRequirement = makeRequirement(for: [
        codeIdentifier,
        "com.anthropic.claudefordesktop",
        "com.anthropic.claudefordesktop.helper",
        "com.anthropic.claude.ios-sim",
    ])

    public static func isCode(at url: URL) -> Bool {
        matchesFile(url, requirement: codeRequirement)
    }

    public static func isDesktop(at url: URL) -> Bool {
        matchesFile(url, requirement: desktopRequirement)
    }

    public static func isClient(at url: URL) -> Bool {
        matchesFile(url, requirement: clientRequirement)
    }

    public static func isClient(auditToken: Data) -> Bool {
        guard auditToken.count == MemoryLayout<audit_token_t>.size, let clientRequirement else { return false }
        let attributes = [kSecGuestAttributeAudit as String: auditToken] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, flags, &code) == errSecSuccess,
              let code else { return false }
        return SecCodeCheckValidity(code, flags, clientRequirement) == errSecSuccess
    }

    private static func matchesFile(_ url: URL, requirement: SecRequirement?) -> Bool {
        var code: SecStaticCode?
        guard let requirement,
              SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess,
              let code else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private static func makeRequirement(for identifiers: [String]) -> SecRequirement? {
        let identifiers = identifiers.map { "identifier \"\($0)\"" }.joined(separator: " or ")
        let rule = #"anchor apple generic and certificate leaf[subject.OU] = "Q6L2SF6YDW""#
            + " and (\(identifiers))"
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess else { return nil }
        return requirement
    }
}
