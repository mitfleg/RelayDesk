import AppKit
import SwiftUI
import RelayCore

@MainActor
final class AccountConnection: ObservableObject {
    @Published private(set) var pairing: Pairing?
    @Published private(set) var login: String?
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var lastSync: Date?
    @Published private(set) var device: DeviceKey?
    @Published private(set) var waiting = Set<String>()
    private weak var session: Session?
    private let client = AccountClient()
    private var timer: Task<Void, Never>?
    private var task: Task<Void, Never>?
    private var expires: Date?
    private var disconnected = false
    private var subscriptions: [(String, Date)] = []
    var companion: LocalExtensionServer.CompanionAccount {
        if disconnected { return .init(state: .signedOut) }
        guard device != nil else { return .init(state: pairing == nil ? .signedOut : .checking) }
        guard let lastSync, login != nil else { return .init(state: message == nil ? .checking : .delayed) }
        if Date().timeIntervalSince(lastSync) > 125 { return .init(state: .delayed) }
        return .init(state: .signedIn, plans: subscriptions.filter { $0.1 > Date() }.map { $0.0 })
    }

    func start(_ model: Session) {
        guard session == nil, !model.demo else { return }
        session = model
        do { device = try DeviceKeychain.read() }
        catch { message = "Не удалось прочитать ключ устройства. Проверьте доступ к Связке ключей."; return }
        if device == nil && model.profiles.servers.contains(where: { $0.account != nil }) {
            disconnected = true
        }
        refresh()
    }

    func stop() {
        timer?.cancel()
        task?.cancel()
        session = nil
    }

    func openCabinet() {
        var url = URLComponents(url: AccountClient.cabinet, resolvingAgainstBaseURL: false)!
        if let pairing { url.fragment = "connect=" + pairing.ticket }
        if let link = url.url { NSWorkspace.shared.open(link) }
    }

    func connect() {
        guard !busy, session != nil, device == nil, pairing == nil else { return }
        busy = true
        message = nil
        task = Task {
            defer { busy = false }
            do {
                if let saved = try DeviceKeychain.read() {
                    device = saved
                    schedule(0)
                    return
                }
                let pending = try await client.begin()
                guard !Task.isCancelled else { return }
                pairing = pending
                expires = Date().addingTimeInterval(300)
                openCabinet()
                schedule(2)
            } catch DeviceError.keychain {
                message = "Разрешите RelayDesk доступ к Связке ключей."
            } catch { message = AccountClient.publicSite ? "Кабинет недоступен. Проверьте соединение и повторите вход." : "Кабинет недоступен. Проверьте, запущен ли сайт на этом Mac." }
        }
    }

    private func schedule(_ seconds: TimeInterval) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) } catch { return }
            self?.refresh()
        }
    }

    private var key: DeviceKey? { device ?? pairing.map { DeviceKey(ticket: $0.ticket, secret: $0.secret) } }

    func disconnect() {
        guard !busy, let key, let model = session else { return }
        timer?.cancel()
        busy = true
        task = Task {
            defer { busy = false }
            var offline = false
            do {
                try await client.disconnect(key)
            } catch DeviceError.revoked {
                // Already revoked by the browser.
            } catch {
                offline = true
            }
            await detach(model)
            if offline && !disconnected {
                message = "На этом Mac выполнен выход. Кабинет был недоступен. Удалите Mac · \(key.label) в разделе «Устройства»."
            }
        }
    }

    private func detach(_ model: Session) async {
        disconnected = true
        pairing = nil
        if model.activity != nil || model.blocked { schedule(3); return }
        do {
            model.activity = "Отключаем подписки"
            defer { model.activity = nil; model.refresh() }
            if device != nil || disconnected && model.profiles.servers.contains(where: { $0.account != nil }) {
                try await prune(model, keeping: [])
                try DeviceKeychain.delete()
            }
            login = nil; device = nil; lastSync = nil; message = nil; waiting = []
            subscriptions = []
            disconnected = false
        } catch {
            message = "Завершаем выход. Повторим отключение профилей автоматически."
            schedule(15)
        }
    }

    func refresh() {
        guard !busy, let model = session else { return }
        guard disconnected || key != nil else { return }
        guard !model.blocked, model.activity == nil else { schedule(3); return }
        timer?.cancel()
        busy = true
        task = Task {
            defer { busy = false }
            if disconnected { await detach(model); return }
            guard let key else { return }
            if let expires, pairing != nil && expires <= Date() {
                pairing = nil; message = "Срок кода истёк. Войдите ещё раз."; return
            }
            do {
                let known = AccountProfiles.known(model.profiles, paths: model.paths)
                guard let snapshot = try await client.sync(key, known: known) else { schedule(2); return }
                guard !Task.isCancelled else { return }
                if device == nil {
                    do { try DeviceKeychain.save(key) }
                    catch {
                        try? await client.disconnect(key)
                        pairing = nil
                        message = "Не удалось сохранить вход в Связке ключей. Повторите вход."
                        return
                    }
                    device = key; pairing = nil
                }
                login = snapshot.login
                subscriptions = snapshot.grants.map { ($0.plan, $0.expires) }
                guard model.activity == nil, !model.blocked else { schedule(3); return }
                try await install(snapshot, on: model)
                lastSync = Date()
            } catch DeviceError.revoked {
                let pending = pairing != nil
                await detach(model)
                message = pending ? "Код недействителен. Начните вход заново." : "Сеанс завершён. Войдите снова."
                return
            } catch {
                message = "Не удалось обновить подключения. Повторим автоматически."
                if device != nil && model.activity == nil && !model.blocked && !Task.isCancelled {
                    model.activity = "Проверяем сроки подписок"
                    defer { model.activity = nil }
                    let valid = Set(model.profiles.servers.compactMap { $0.account }.filter { $0.expires > Date() }.map(\.grant))
                    try? await prune(model, keeping: valid)
                }
            }
            let remaining = model.profiles.servers.compactMap { $0.account?.expires.timeIntervalSinceNow }.filter { $0 > 0 }.min() ?? 60
            schedule(pairing != nil ? 3 : min(60, max(1, remaining + 0.5)))
        }
    }

    private func prune(_ model: Session, keeping grants: Set<String>) async throws {
        let old = model.profiles
        let removed = Set(old.servers.filter { p in p.account.map { !grants.contains($0.grant) } ?? false }.map(\.id))
        guard !removed.isEmpty else { return }
        let next = AccountProfiles.removing(removed, from: old)
        try await AccountProfiles.commit(next, replacing: old, paths: model.paths) {
            try await model.change($0, success: "Подписки обновлены.", allowWhileSuspended: true)
        }
    }

    private func install(_ snapshot: AccountSnapshot, on model: Session) async throws {
        let grants = snapshot.grants.filter { $0.expires > Date() }
        waiting = Set(grants.filter { $0.status == .repair }.map(\.id))
        let ids = Set(grants.map(\.id))
        let stale = model.profiles.servers.contains { $0.account.map { !ids.contains($0.grant) } ?? false }
        let updates = grants.filter { $0.status == .ready && $0.link != nil }
        message = waiting.isEmpty ? nil : "Кабинет проверяет замену. Подключение обновится автоматически."
        guard stale || !updates.isEmpty else { return }
        model.activity = "Обновляем подключения"
        defer { model.activity = nil; model.refresh() }
        try await prune(model, keeping: ids)
        for grant in updates.sorted(by: { $0.plan == "plus" && $1.plan != "plus" }) {
            let previous = model.profiles.servers.first { $0.account?.grant == grant.id }
            let paths = model.paths
            do {
                let (profile, secret) = try await Task.detached(priority: .utility) {
                    try AccountProfiles.prepare(grant, previous: previous) { candidate, password in
                        let result = try UpstreamRunner.test(candidate, paths: paths, secretOverride: password)
                        guard let ip = result.probe.ip else { throw DeviceError.invalid }
                        return (ip, result.locale)
                    }
                }.value
                try Task.checkCancellation()
                guard grant.expires > Date() else { continue }
                let old = model.profiles
                let next = AccountProfiles.applying(profile, to: old)
                try await AccountProfiles.commit(next, replacing: old, paths: paths, secret: (profile, secret)) {
                    try await model.change($0, success: "\(profile.name) · подключение обновлено.", allowWhileSuspended: true)
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                message = "\(grant.title) · новый маршрут не прошёл проверку на Mac. Повторим через минуту."
            }
        }
    }
}
