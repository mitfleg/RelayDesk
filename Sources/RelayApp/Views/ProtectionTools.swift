import AppKit
import SwiftUI
import RelayCore

@MainActor
struct TraceControls: View {
    @ObservedObject var guardModel: ClaudeGuard
    @Environment(\.colorScheme) private var scheme
    private var p: Palette { Palette(scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Сверять IP на claude.ai и api.anthropic.com", isOn: Binding(
                get: { guardModel.verifyServices }, set: { guardModel.setVerification($0) }))
                .disabled(!guardModel.enabled && !guardModel.verifyServices)
            Text("Если хотя бы один сайт видит другой IP или не ответил, шлюз закроется до успешной проверки.")
                .font(.caption).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
            if let route = guardModel.route { TraceResult(route: route) }
        }
    }
}

private struct TraceResult: View {
    let route: RouteTrace
    var service: ProxyService = .claude
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { rows }
            VStack(alignment: .leading) { rows }
        }.font(.caption)
    }

    @ViewBuilder private var rows: some View {
        mark(service == .claude ? "claude.ai" : "ipify", route.web)
        mark(service == .claude ? "api.anthropic.com" : "Cloudflare", route.api)
    }

    private func mark(_ name: String, _ verdict: GuardVerdict) -> some View {
        let p = Palette(scheme)
        let result = verdict == .allowed ? "IP совпадает" : verdict == .unknownIP ? "IP отличается" : "нет подтверждения"
        return Label("\(name) · \(result)", systemImage: verdict == .allowed ? "checkmark.circle" : "exclamationmark.triangle")
            .foregroundStyle(verdict == .allowed ? p.green : p.amber)
    }
}

@MainActor
struct LeakControls: View {
    @ObservedObject var guardModel: ClaudeGuard
    @ObservedObject var protection: ApplicationProtection
    var profiles: Profiles = Profiles()
    var screenShareMode = false
    @State private var service = ProxyService.claude
    @Environment(\.colorScheme) private var scheme
    @State private var unavailable = false

    var body: some View {
        let p = Palette(scheme)
        VStack(alignment: .leading, spacing: 10) {
            LiquidSegmentedPicker(
                options: ProxyService.displayOrder,
                selection: $service,
                title: \.title
            ).disabled(protection.checking != nil)
            HStack(spacing: 8) {
                Button(protection.checking != nil ? "Проверяем…" : "IP, DNS и IPv6") {
                    protection.diagnose(service, using: guardModel, serverTimezone: profiles.active(for: service)?.locale?.timezone)
                }.disabled(protection.checking != nil || !protection.verified.contains(service))
                Button(protection.checkingMatrix ? "Маршруты ИИ…" : "Доступность ИИ") {
                    protection.checkAIRoutes(service, using: guardModel)
                }.disabled(protection.checkingMatrix || !protection.verified.contains(service))
                Button(protection.checkingReputation ? "Чистота IP…" : "Репутация IP") {
                    protection.checkIPReputation(service, using: guardModel)
                }.disabled(protection.checkingReputation || !protection.verified.contains(service))
                Button("WebRTC ↗") {
                    guard let page = Bundle.main.url(forResource: "webrtc-check", withExtension: "html") else {
                        unavailable = true
                        return
                    }
                    unavailable = !NSWorkspace.shared.open(page)
                }
            }.buttonStyle(ActionStyle())
            if unavailable { Text("Не удалось открыть локальную проверку WebRTC.").foregroundStyle(p.amber) }
            if let diagnostic = protection.diagnostic, diagnostic.service == service {
                let result = diagnostic.result
                TraceResult(route: result.route, service: service)
                Text("DNS на Mac — \(path(result.dns))")
                Text("IPv6 на Mac — \(path(result.ipv6))")
                Text("IPv6 через шлюз — " + (result.proxyIPv6 == .allowed ? "IP совпадает" :
                    result.proxyIPv6 == .unknownIP ? "другой адрес" : "адрес не подтверждён"))
                if let proxyColo = result.externalDNS.proxyColo {
                    let directText = result.externalDNS.directColo.map { " (напрямую на Mac: \($0))" } ?? ""
                    Text("Узел Cloudflare через прокси — \(proxyColo)\(directText)")
                        .foregroundStyle(result.externalDNS.differs ? p.green : p.amber)
                }
                timezoneRow(result.timezone, p: p)
            }
            if let matrix = protection.aiMatrix, matrix.service == service {
                Divider()
                Text("Маршруты и скорость до ИИ").font(.caption.weight(.semibold))
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                    ForEach(matrix.entries) { entry in
                        aiEntryRow(entry, p: p)
                    }
                }
            }
            if let rep = protection.reputation, rep.service == service {
                Divider()
                let report = rep.report
                HStack(spacing: 8) {
                    Image(systemName: report.risk == .clean ? "checkmark.shield" : report.risk == .listed ? "exclamationmark.octagon" : "questionmark.circle")
                        .foregroundStyle(report.risk == .clean ? p.green : report.risk == .listed ? p.red : p.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Репутация IP: \(report.risk.rawValue) (проверено баз: \(report.checkedLists))")
                            .font(.caption.weight(.semibold))
                        if !report.hits.isEmpty {
                            Text("Найден в: \(report.hits.joined(separator: ", "))").font(.caption).foregroundStyle(p.red)
                        }
                        if let org = report.organization {
                            if screenShareMode {
                                Text("ASN / провайдер: \(PrivacyRedactor.hiddenIPPlaceholder)")
                                    .font(.caption).foregroundStyle(p.dim)
                            } else {
                                Text("ASN / провайдер: \(org)\(report.country.map { " (\($0))" } ?? "")")
                                    .font(.caption).foregroundStyle(p.dim)
                            }
                        }
                    }
                }
            }
            Text("Для проверки нужен подтверждённый маршрут. DNS и IPv6 показывают возможный выход вне туннеля. Фактический путь DNS-запросов браузера может отличаться.")
                .font(.caption).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func timezoneRow(_ tz: TimezoneCheck, p: Palette) -> some View {
        switch tz.status {
        case .matched(let system):
            let tzText = screenShareMode ? PrivacyRedactor.hiddenIPPlaceholder : system
            Label("Часовой пояс Mac совпадает с сервером (\(tzText))", systemImage: "checkmark.circle")
                .font(.caption).foregroundStyle(p.green)
        case .mismatch(let system, let server):
            let sysText = screenShareMode ? PrivacyRedactor.hiddenIPPlaceholder : system
            Label("Часовой пояс Mac (\(sysText)) отличается от сервера (\(server)) — программы, запущенные через RelayDesk, получают TZ сервера",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(p.amber).fixedSize(horizontal: false, vertical: true)
        case .unknown:
            EmptyView()
        }
    }

    private func aiEntryRow(_ entry: AIRouteEntry, p: Palette) -> some View {
        let icon: String
        let color: Color
        let detail: String
        switch entry.status {
        case .verified(let ms): icon = "checkmark.circle.fill"; color = p.green; detail = "IP совпал · \(ms) мс"
        case .reachable(let ms): icon = "checkmark.circle"; color = p.green; detail = "доступен · \(ms) мс"
        case .slow(let ms): icon = "tortoise"; color = p.amber; detail = "медленно · \(ms) мс"
        case .ipMismatch: icon = "exclamationmark.triangle.fill"; color = p.red; detail = "другой IP!"
        case .geoBlockedOrDenied(let code): icon = "hand.raised.fill"; color = p.red; detail = "блок HTTP \(code)"
        case .unreachable: icon = "xmark.circle"; color = p.amber; detail = "нет ответа"
        }
        return Label("\(entry.title): \(detail)", systemImage: icon)
            .font(.caption)
            .foregroundStyle(color)
    }

    private func path(_ route: LeakCheck.Path) -> String {
        switch route {
        case .local: return "локальная служба, дальнейший путь неизвестен"
        case .tunnel: return "через туннель"
        case .other: return "обнаружен маршрут вне туннеля"
        case .unknown: return "маршрут не определён"
        }
    }
}

@MainActor
struct IsolationControls: View {
    @ObservedObject var guardModel: ClaudeGuard
    @State private var copied = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Нужны Docker Desktop, Node.js 22+ и открытый шлюз. При первом запуске Docker скачает образ и Claude Code. Войдите в Claude отдельно. Файлы останутся в томе Docker без доступа к папкам Mac.")
                .font(.caption).foregroundStyle(Palette(scheme).dim).fixedSize(horizontal: false, vertical: true)
            Button(copied ? "Команда скопирована" : "Скопировать команду для Linux") {
                guard let executable = Bundle.main.executablePath else { return }
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString("\(Run.quote(executable)) \(ProtectedClaude.isolatedFlag)", forType: .string)
            }.buttonStyle(ActionStyle()).disabled(!guardModel.enabled)
        }
    }
}
