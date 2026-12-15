import SwiftUI
import RelayCore

@MainActor
struct Dashboard: View {
    @ObservedObject var model: Session
    var showServers: () -> Void
    var showSettings: () -> Void
    var addServer: () -> Void
    var dismiss: () -> Void
    @State private var copiedAt: Date?
    @Environment(\.colorScheme) private var scheme
    private var p: Palette { Palette(scheme) }
    private var route: Routes? { model.snapshot?.routes }
    private var health: Health { model.health }
    private var overall: Health { model.overallHealth }
    private var activeServices: [ProxyService] {
        ProxyService.allCases.filter { model.profiles.active(for: $0) != nil }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 18).padding(.vertical, 15)
            Divider().overlay(p.line)
            if let notice = model.protectionNotice {
                ProtectionBanner(notice: notice, showSettings: showSettings)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.profiles.servers.isEmpty && overall == .idle {
                        onboarding
                    } else {
                        connection
                        if !activeServices.isEmpty {
                            allRoutesCard
                        }
                        if model.profiles.active != nil {
                            readings
                        }
                        diagnostics
                    }
                    if let error = model.error { message(error, color: p.red, symbol: "exclamationmark.circle") }
                    else if let activity = model.activity { message(activity + "…", color: p.blue, symbol: "ellipsis.circle") }
                }.padding(.horizontal, 18).padding(.vertical, 15)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: .infinity)
            Divider().overlay(p.line)
            footer.padding(.horizontal, 18).padding(.vertical, 13)
        }
        .frame(maxWidth: .infinity)
        .background(p.base)
        .foregroundStyle(p.ink)
        .tint(p.blue)
        .accessibilityIdentifier("relay-dashboard")
    }

    private var header: some View {
        HStack(spacing: 8) {
            BrandGlyph()
            VStack(alignment: .leading, spacing: 2) {
                Text("RelayDesk").font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text("Менеджер прокси").font(.system(size: 11, weight: .medium)).foregroundStyle(p.dim).lineLimit(1)
            }.fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 4)
            Button(action: showServers) {
                Label("Серверы", systemImage: "server.rack")
            }.buttonStyle(ActionStyle()).fixedSize()
            Button { model.powerOffAndQuit() } label: {
                Label("Выход", systemImage: "power")
            }.buttonStyle(ActionStyle()).fixedSize()
                .disabled(model.activity != nil)
                .accessibilityLabel("Выключить прокси и выйти")
                .help("Выключить прокси и выйти")
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(ActionStyle()).fixedSize()
                .accessibilityLabel("Закрыть панель")
                .help("Закрыть панель (Esc)")
        }
    }

    private var connection: some View {
        let primaryLatency = ProxyService.allCases.compactMap { model.snapshot(for: $0)?.probe.milliseconds }.first
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: overall.icon).font(.system(size: 18, weight: .medium)).foregroundStyle(p.tone(overall)).accessibilityHidden(true)
                Text(overall.title).font(.system(size: 23, weight: .semibold)).tracking(-0.6)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if let latency = primaryLatency, overall != .reconnecting {
                    Tag(title: "\(latency) мс", tone: p.tone(overall)).accessibilityLabel("Время запроса: \(latency) мс")
                }
            }
            Text(overall.explanation).font(.system(size: 12)).foregroundStyle(p.dim)
            if model.profiles.backupID != nil && model.profiles.activeID == model.profiles.backupID {
                Label("Для Claude выбран резервный VPS", systemImage: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(p.blue)
            }
            if model.profiles.active != nil {
                pathStrip
            }
        }.padding(13).surface(p)
    }

    private var pathStrip: some View {
        HStack(spacing: 10) {
            pathNode("MAC", "laptopcomputer", color: p.blue)
            routeLine(model.snapshot?.listener == true ? p.blue : p.line)
            pathNode("SSH", "lock.shield", color: model.snapshot?.agentRunning == true ? p.blue : p.quiet)
            routeLine(health == .connected ? p.green : p.line)
            pathNode("VPS", "server.rack", color: p.tone(health))
        }.padding(.horizontal, 9).padding(.vertical, 7)
            .background(p.well, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
    }
    private func pathNode(_ title: String, _ icon: String, color: Color) -> some View {
        Label(title, systemImage: icon).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(color)
    }
    private func routeLine(_ c: Color) -> some View {
        HStack(spacing: 0) {
            Rectangle().fill(c.opacity(0.7)).frame(height: 1)
            Image(systemName: "chevron.right").font(.system(size: 7, weight: .bold)).foregroundStyle(c)
        }
    }

    private var readings: some View {
        VStack(spacing: 0) {
            entry("Исходящий IP", value: health == .reconnecting ? "—" : model.snapshot?.probe.ip ?? "—",
                  color: health == .connected ? p.green : p.ink, mono: true)
            rowDivider
            entry("SSH-туннель", value: model.snapshot.map { $0.agentRunning && $0.listener ? "Работает" : "Не готов" } ?? "—",
                  color: model.snapshot.map { $0.agentRunning && $0.listener ? p.green : p.amber } ?? p.quiet)
            rowDivider
            entry("HTTP-прокси", value: model.snapshot.map { $0.probe.proxyResponded ? "CONNECT прошёл" : "Нет ответа" } ?? "—",
                  color: model.snapshot.map { $0.probe.proxyResponded ? p.green : p.amber } ?? p.quiet)
            rowDivider
            entry("Claude Code", value: route.map { $0.codeConfigured ? "Настроен прокси" : "Не настроен" } ?? "—",
                  color: route?.codeConfigured == true ? p.blue : p.quiet)
            rowDivider
            entry("Claude Desktop / браузер", value: "Не проверено", color: p.quiet)
                .help("RelayDesk измеряет исходящий IP туннеля. Фактический маршрут этих приложений нужно проверить отдельно.")
        }.padding(.horizontal, 12).surface(p)
    }
    private var rowDivider: some View { Rectangle().fill(p.line).frame(height: 1) }
    private func entry(_ title: String, value: String, color: Color, mono: Bool = false) -> some View {
        HStack {
            Text(title).foregroundStyle(p.dim)
            Spacer(minLength: 4)
            Text(value).font(.system(size: 12, weight: .medium, design: mono ? .monospaced : .default))
                .foregroundStyle(color).textSelection(.enabled)
        }.font(.system(size: 12)).padding(.vertical, 5)
            .accessibilityElement(children: .combine)
    }

    private var allRoutesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            MicroLabel(title: "Активные маршруты")
            ForEach(Array(activeServices.enumerated()), id: \.element) { idx, service in
                if idx > 0 { rowDivider }
                serviceRouteRow(for: service)
            }
        }.padding(12).surface(p)
    }

    private func serviceRouteRow(for service: ProxyService) -> some View {
        let server = model.profiles.active(for: service)
        let serviceHealth = model.health(for: service)
        let snap = model.snapshot(for: service)
        let accent = p.serviceTone(service)
        let ip = serviceHealth == .reconnecting ? nil : snap?.probe.ip
        return HStack(spacing: 10) {
            Image(systemName: service.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 24, height: 24)
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(service.title).font(.system(size: 12, weight: .semibold))
                    Text("· \(server?.name ?? "—")").font(.system(size: 12)).foregroundStyle(p.dim).lineLimit(1)
                }
                HStack(spacing: 6) {
                    StatusDot(color: p.tone(serviceHealth), size: 5.5)
                    Text(ip ?? serviceHealth.title)
                        .font(.system(size: 11, design: ip == nil ? .default : .monospaced))
                        .foregroundStyle(ip != nil ? p.green : p.dim)
                        .lineLimit(1)
                    if let region = server?.locale?.summary {
                        Text("· \(region)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(p.quiet)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 4)
            Button("Открыть") {
                switch service {
                case .claude: model.openClaude()
                case .antigravity: model.openAntigravity()
                case .bb: model.openBB()
                }
            }
            .buttonStyle(CompactActionStyle(tint: accent))
            .disabled(serviceHealth != .connected || model.suspended || model.activity != nil || model.blocked)
        }.padding(.vertical, 2)
    }

    private var diagnostics: some View {
        DisclosureGroup(isExpanded: $model.diagnosticsExpanded) {
            VStack(spacing: 0) {
                entry("Ожидаемый IP", value: model.profiles.active?.egressIP ?? "—", color: p.dim, mono: true)
                entry("Локальный Claude", value: "127.0.0.1:\(Ports.local)", color: p.dim, mono: true)
                if model.profiles.gemini != nil {
                    entry("Локальный Antigravity", value: "127.0.0.1:\(Ports.gemini)", color: p.dim, mono: true)
                }
                if model.profiles.bb != nil {
                    entry("Локальный BB", value: "127.0.0.1:\(Ports.bb)", color: p.dim, mono: true)
                }
                entry("PAC-сервер", value: route?.pacService == true ? "Отвечает" : "Не обнаружен", color: p.dim)
                entry("Служба PAC", value: route?.pacAgent == true ? "Работает" : "Не обнаружен", color: p.dim)
                entry("PAC для Wi-Fi", value: route?.wifiPAC == true ? "Настроен прокси" : "Не обнаружен", color: p.dim)
                entry("Системный PAC", value: route?.pacEffective == true ? "Виден в macOS" : "Не виден", color: p.dim)
                if let reach = model.snapshot?.sshReachable { entry("SSH-порт", value: reach ? "Доступен" : "Недоступен", color: p.dim) }
                if let detail = model.snapshot?.probe.detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(p.dim).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                }
                Button {
                    if model.copyDiagnostics() { copiedAt = Date() }
                } label: {
                    Label(copiedAt == nil ? "Скопировать диагностику" : "Диагностика скопирована",
                          systemImage: copiedAt == nil ? "doc.on.doc" : "checkmark")
                }.buttonStyle(ActionStyle()).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 9)
                    .help("Скопировать результаты проверок без ключей, паролей и внешних IP")
                    .task(id: copiedAt) {
                        guard copiedAt != nil else { return }
                        try? await Task.sleep(for: .seconds(2))
                        if !Task.isCancelled { copiedAt = nil }
                    }
            }.padding(8)
        } label: {
            HStack {
                Label("Диагностика", systemImage: "waveform.path").font(.system(size: 11, weight: .medium))
                Spacer()
                if let date = model.snapshot?.checkedAt {
                    Text(date, format: .dateTime.hour().minute().locale(Locale(identifier: "ru_RU"))).font(.system(size: 10, design: .monospaced)).foregroundStyle(p.quiet)
                        .accessibilityLabel("Последняя проверка: \(date.formatted(date: .omitted, time: .shortened))")
                }
            }
        }.foregroundStyle(p.dim)
    }

    private var onboarding: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Настройте первый VPS", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text("Подключите VPS, которым управляете. RelayDesk настроит HTTP-прокси через SSH и проверит исходящий IP.")
                .font(.system(size: 13)).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
            Button(action: addServer) { Label("Добавить сервер", systemImage: "plus") }.buttonStyle(ActionStyle(highlighted: true))
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).surface(p)
    }

    private func message(_ text: String, color: Color, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 11)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
    private var footer: some View {
        HStack(spacing: 8) {
            Button { model.refresh() } label: { Label("Обновить", systemImage: "arrow.clockwise") }
                .disabled(model.refreshing || model.activity != nil || model.blocked || model.suspended)
                .help("Проверить текущее подключение")
            Button { model.reconnect() } label: {
                Label(model.suspended ? "Включить прокси" : "Перезапуск", systemImage: model.suspended ? "power" : "bolt.horizontal")
            }
            .disabled((model.profiles.active == nil && model.profiles.gemini == nil && model.profiles.bb == nil && !model.suspended) || model.activity != nil || model.blocked)
            Spacer()
            Button(action: showSettings) { Label("Настройки", systemImage: "gearshape") }
        }.buttonStyle(ActionStyle())
    }
}
