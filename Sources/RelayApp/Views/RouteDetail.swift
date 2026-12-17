import SwiftUI
import RelayCore

@MainActor
struct RouteDetail: View {
    @ObservedObject var model: Session
    let service: ProxyService
    let actions: RouteActions
    var compact = false
    @Environment(\.colorScheme) private var scheme
    @State private var copied = false
    private var p: Palette { Palette(scheme) }
    private var server: Profile? { model.profiles.active(for: service) }
    private var health: Health { server == nil ? .idle : model.health(for: service) }
    private var sample: Snapshot? { model.suspended || server == nil ? nil : model.snapshot(for: service) }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                ServiceIcon(service: service, size: compact ? 38 : 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(service.title).font(.system(size: compact ? 17 : 21, weight: .semibold))
                    Text(health.title).font(.system(size: 12)).foregroundStyle(p.tone(health))
                }
                Spacer(minLength: 0)
                if model.suspended {
                    Button("Включить прокси") { model.setPower(true) }.disabled(model.activity != nil)
                } else if server != nil {
                    Button(action: model.refresh) { Label("Проверить", systemImage: "arrow.clockwise") }
                        .buttonStyle(ActionStyle()).disabled(!model.available || model.refreshing)
                    if health == .connected {
                        Button("Открыть") { model.open(service) }.buttonStyle(PrimaryGlassButtonStyle()).disabled(!model.available)
                    }
                }
            }
            if let issue = model.issue(for: service) {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(p.amber)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(issue.title).fontWeight(.semibold)
                        Text(issue.hint(service)).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }.padding(13).background(p.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            }
            HStack {
                Text("Серверы").font(.system(size: 17, weight: .semibold))
                Spacer()
                if let backup = model.reserve(for: service), server != nil {
                    Button("Перейти на резерв") { actions.confirm(.reserve(service, backup.id)) }
                        .buttonStyle(.plain).foregroundStyle(p.blue).disabled(!model.available)
                }
            }
            if compact {
                VStack(spacing: 0) { picker(false); Divider(); picker(true) }.surface(p)
            } else {
                HStack(spacing: 0) { picker(false); Divider(); picker(true) }.fixedSize(horizontal: false, vertical: true).surface(p)
            }
            if server != nil {
                HStack {
                    Text("Диагностика").font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Button { copied = model.copyDiagnostics() } label: {
                        Label(copied ? "Скопировано" : "Скопировать", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }.buttonStyle(.plain).foregroundStyle(p.blue)
                        .help("Скопировать диагностику всех маршрутов без внешних IP, ключей и паролей")
                        .task(id: copied) {
                            if copied {
                                try? await Task.sleep(for: .seconds(2))
                                if !Task.isCancelled { copied = false }
                            }
                        }
                }
                VStack(spacing: 0) {
                    indicator("SSH-туннель", sample?.agentRunning, "Работает", "Не запущен")
                    Divider()
                    indicator("Порт \(service.port)", sample?.listener, "Открыт", "Закрыт")
                    Divider()
                    indicator("HTTPS CONNECT", sample?.listener == true ? sample?.probe.proxyResponded : nil,
                              "Прокси отвечает", "Не прошёл")
                    Divider()
                    let ipDisplay = PrivacyRedactor.displayIP(sample?.probe.ip, hidden: model.screenShareMode)
                    indicator("Исходящий IP", ipMatch, ipDisplay, sample?.probe.ip != nil ? ipDisplay : "Не подтверждён")
                    if let reach = sample?.sshReachable {
                        Divider()
                        indicator("SSH-порт VPS", reach, "Доступен", "Недоступен")
                    }
                }.surface(p)
                if let sample {
                    HStack {
                        Text(sample.checkedAt, style: .time)
                        if let ms = sample.probe.milliseconds { Text("· \(ms) мс") }
                        Text(PrivacyRedactor.redactFreeText(sample.probe.detail, profiles: model.profiles, hidden: model.screenShareMode)).lineLimit(2)
                    }.font(.caption).foregroundStyle(p.dim)
                }
                Text("Проверка маршрута не отправляет запросов к модели.").font(.caption).foregroundStyle(p.dim)
                HStack {
                    Button { actions.navigate(.journal(service)) } label: { Label("Журнал", systemImage: "clock.arrow.circlepath") }
                    Button("Перезапустить SSH…") { actions.confirm(.restart(service)) }
                        .disabled(!model.available || model.demo)
                }.buttonStyle(ActionStyle())
                if service == .claude, let routes = sample?.routes {
                    DisclosureGroup("Claude Code и системный PAC") {
                        VStack(spacing: 0) {
                            indicator("Claude Code", routes.codeConfigured, "Прокси настроен", "Не настроен")
                            indicator("PAC-сервер", routes.pacService, "Отвечает", "Не обнаружен")
                            indicator("Служба PAC", routes.pacAgent, "Работает", "Не обнаружена")
                            indicator("PAC для Wi-Fi", routes.wifiPAC, "Настроен", "Не обнаружен")
                            indicator("Системный PAC", routes.pacEffective, "Виден в macOS", "Не виден")
                            Button("Проверить защиту клиентов") { actions.navigate(.protection(.profile)) }
                        }
                    }
                }
            }
        }
    }

    private var ipMatch: Bool? {
        guard let probe = sample?.probe, probe.proxyResponded, let expected = server?.egressIP else { return nil }
        return probe.ip.map { InputRules.sameIP($0, expected) } ?? false
    }

    private func picker(_ reserve: Bool) -> some View {
        let target = reserve ? model.profiles.backup(for: service) : server
        return ServerPicker(model: model, service: service, reserve: reserve, actions: actions) {
            HStack(spacing: 10) {
                ServerFlag(server: target)
                VStack(alignment: .leading, spacing: 3) {
                    Text(target?.name ?? "Выбрать сервер").fontWeight(.semibold).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(reserve ? "Резервный" : "Основной")
                        if let ip = target?.egressIP {
                            Text("· " + PrivacyRedactor.displayIP(ip, hidden: model.screenShareMode))
                                .monospaced().lineLimit(1).truncationMode(.middle)
                        }
                    }.font(.caption).foregroundStyle(p.dim)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(p.quiet)
            }.foregroundStyle(p.ink).padding(compact ? 11 : 16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func indicator(_ name: String, _ ok: Bool?, _ yes: String, _ no: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: ok.map { $0 ? "checkmark.circle" : "exclamationmark.triangle" } ?? "minus.circle")
                .foregroundStyle(ok.map { $0 ? p.green : p.amber } ?? p.quiet)
            Text(name).layoutPriority(1)
            Spacer(minLength: 6)
            Text(ok.map { $0 ? yes : no } ?? "Нет данных").textSelection(.enabled)
                .foregroundStyle(ok == false ? p.red : p.dim).multilineTextAlignment(.trailing)
        }.font(.system(size: 13)).padding(.horizontal, 15).frame(minHeight: 40)
    }
}

struct EventList: View {
    let events: [RouteEvent]
    @Environment(\.colorScheme) private var scheme

    private func style(_ kind: RouteEvent.Kind) -> (String, Color) {
        let p = Palette(scheme)
        switch kind {
        case .connected: return ("checkmark.circle", p.green)
        case .warning: return ("exclamationmark.triangle", p.amber)
        case .protection: return ("checkmark.shield", p.green)
        case .change: return ("arrow.left.arrow.right", p.blue)
        case .power: return ("power", p.blue)
        case .checking: return ("arrow.clockwise", p.blue)
        case .launch: return ("arrow.up.right", p.blue)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(events) { event in
                let (symbol, tint) = style(event.kind)
                if event.id != events.first?.id { Divider().padding(.leading, 48) }
                HStack(spacing: 11) {
                    Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(tint)
                        .frame(width: 27, height: 27).background(tint.opacity(0.10), in: Circle())
                    Text(event.title).font(.system(size: 13))
                    Spacer()
                    Text(event.date, format: .dateTime.hour().minute().second().locale(Locale(identifier: "ru_RU")))
                        .monospacedDigit().foregroundStyle(.secondary).font(.system(size: 12))
                }.padding(.horizontal, 15).frame(minHeight: 41)
            }
            if events.isEmpty {
                Text("За этот сеанс событий пока нет.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 30)
            }
        }.surface(Palette(scheme))
    }
}
