import Foundation
import CryptoKit
import RelayCore

enum AccountProfiles {
    static func hash(_ secret: String) -> String {
        SHA256.hash(data: Data(secret.utf8)).map { String(format:"%02x", $0) }.joined()
    }

    static func known(_ db: Profiles, paths: Paths) -> [String:String] {
        var result = [String:String]()
        for profile in db.servers {
            guard let binding = profile.account,
                  let secret = UpstreamSecretStore.load(for: profile.secretID, paths: paths),
                  hash(secret) == profile.upstream?.secretHash else { continue }
            result[binding.grant] = binding.revision
        }
        return result
    }

    static func removing(_ ids: Set<String>, from db: Profiles) -> Profiles {
        var next = db
        let removing = Set(db.servers.filter { $0.account != nil && ids.contains($0.id) }.map(\.id))
        next.servers.removeAll { removing.contains($0.id) }
        for service in ProxyService.allCases {
            if let id = next.activeID(for: service), removing.contains(id) { next.setActiveID(nil, for: service) }
            if let id = next.backupID(for: service), removing.contains(id) { next.setBackupID(nil, for: service) }
        }
        return next
    }

    static func applying(_ profile: Profile, to db: Profiles) -> Profiles {
        var next = db
        if let idx = next.servers.firstIndex(where: { $0.id == profile.id }) {
            next.servers[idx] = profile
        } else {
            next.servers.append(profile)
            if db.servers.isEmpty {
                for service in profile.services { next.setActiveID(profile.id, for: service) }
            }
        }
        return next
    }

    // Only the existing grant can replace its own profile. Never match on a hostname or country.
    static func prepare(_ grant: Subscription, previous: Profile?,
                        verify: (Profile, String) throws -> (String, ServerLocale?)) throws -> (Profile, String) {
        guard grant.status == .ready, let link = grant.link, let revision = grant.revision,
              previous == nil || previous?.account?.grant == grant.id,
              let parsed = try? UpstreamURIParser.parse(link), parsed.config.proto == .vless,
              parsed.config.tls, parsed.config.valid, let secret = parsed.secret, UUID(uuidString: secret) != nil
        else { throw DeviceError.invalid }
        var config = parsed.config
        config.secretHash = hash(secret)
        config.directInterface = previous?.upstream?.directInterface
        var profile = Profile(id: previous?.id ?? UUID().uuidString, name: "RelayDesk " + grant.title,
                              host: config.server, username: "proxy", sshPort: config.port,
                              services: previous?.services ?? Set(ProxyService.allCases), upstream: config)
        profile.account = AccountBinding(grant: grant.id, revision: revision, expires: grant.expires)
        guard profile.valid else { throw DeviceError.invalid }
        let (ip, locale) = try verify(profile, secret)
        guard InputRules.ip(ip), grant.plan != "private" || InputRules.sameIP(profile.host, ip) else {
            throw DeviceError.invalid
        }
        profile.egressIP = ip
        profile.locale = locale ?? ServerLocale(countryCode: grant.code.uppercased())
        guard profile.valid else { throw DeviceError.invalid }
        return (profile, secret)
    }

    @MainActor static func commit(_ next: Profiles, replacing old: Profiles, paths: Paths,
                                  secret: (Profile, String)? = nil,
                                  change: (Profiles) async throws -> Void) async throws {
        guard next.valid else { throw DeviceError.invalid }
        if let (profile, value) = secret {
            try UpstreamSecretStore.save(value, for: profile.secretID, paths: paths)
        }
        do {
            try await change(next)
        } catch {
            if let (profile, _) = secret, !old.servers.contains(where: { $0.secretID == profile.secretID }),
               !FileManager.default.fileExists(atPath: paths.journal.path) {
                UpstreamSecretStore.remove(for: profile.secretID, paths: paths)
            }
            throw error
        }
        for removed in old.servers where removed.account != nil && !next.servers.contains(where: { $0.secretID == removed.secretID }) {
            UpstreamSecretStore.remove(for: removed.secretID, paths: paths)
        }
        for service in ProxyService.allCases where old.active(for: service)?.account != nil && next.active(for: service)?.upstream == nil {
            let label: String
            switch service {
            case .claude: label = paths.label(old.legacyTunnel == true)
            case .antigravity: label = Paths.geminiTunnelLabel
            case .bb: label = Paths.bbTunnelLabel
            }
            try? FileManager.default.removeItem(at: paths.upstreams.appendingPathComponent(label + ".json"))
        }
    }
}
