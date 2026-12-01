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
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 18).padding(.vertical, 15)
            Divider().overlay(p.line)
            if let notice = model.protectionNotice {
                ProtectionBanner(notice: notice, showSettings: showSettings)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.profiles.servers.isEmpty && health == .idle {
                        onboarding
                    } else {
                        connection
                        readings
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
        HStack(spacing: 10) {
            BrandGlyph()
            VStack(alignment: .leading, spacing: 2) {
                Text("RelayDesk").font(.system(size: 16, weight: .semibold))
                Text("Менеджер прокси").font(.system(size: 11, weight: .medium)).foregroundStyle(p.dim)
            }
            Spacer()
            Button(action: showServers) {
                Label("Серверы", systemImage: "server.rack")
            }.buttonStyle(ActionStyle())
            Button { model.powerOffAndQuit() } label: {
                Label("Выход", systemImage: "power")
            }.buttonStyle(ActionStyle())
                .disabled(model.activity != nil)
                .accessibilityLabel("Выключить прокси и выйти")
                .help("Выключить прокси и выйти")
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(ActionStyle())
                .accessibilityLabel("Закрыть панель")
                .help("Закрыть панель (Esc)")
        }
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: health.icon).font(.system(size: 18, weight: .medium)).foregroundStyle(p.tone(health)).accessibilityHidden(true)
                Text(health.title).font(.system(size: 24, weight: .semibold)).tracking(-0.7)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if let latency = model.snapshot?.probe.milliseconds, health != .reconnecting {
                    Tag(title: "\(latency) мс", tone: p.tone(health)).accessibilityLabel("Время запроса: \(latency) мс")
                }
            }
            Text(health.explanation).font(.system(size: 12)).foregroundStyle(p.dim)
            if model.profiles.backupID != nil && model.profiles.activeID == model.profiles.backupID {
                Label("Выбран резервный VPS", systemImage: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(p.blue)
            }
            pathStrip
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    MicroLabel(title: "Активный VPS")
                    Text(model.profiles.active?.name ?? "—").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                Spacer(minLength: 10)
                Text(model.profiles.active?.endpoint ?? "—").font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(p.dim).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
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

    private var diagnostics: some View {
        DisclosureGroup(isExpanded: $model.diagnosticsExpanded) {
            VStack(spacing: 0) {
                entry("Ожидаемый IP", value: model.profiles.active?.egressIP ?? "—", color: p.dim, mono: true)
                entry("Локальный адрес", value: "127.0.0.1:18889", color: p.dim, mono: true)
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
            .disabled((model.profiles.active == nil && !model.suspended) || model.activity != nil || model.blocked)
            Spacer()
            Button(action: showSettings) { Label("Настройки", systemImage: "gearshape") }
        }.buttonStyle(ActionStyle())
    }
}
