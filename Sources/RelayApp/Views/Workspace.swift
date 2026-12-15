import SwiftUI
import UserNotifications
import RelayCore

enum Page: Hashable {
    case overview, servers, protection, journal(ProxyService?), route(ProxyService), settings, about

    var title: String {
        switch self {
        case .overview: return "Обзор"
        case .servers: return "Серверы"
        case .protection: return "Защита"
        case .journal: return "Журнал"
        case .route: return "Маршрут"
        case .settings: return "Настройки"
        case .about: return "О приложении"
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .servers: return "server.rack"
        case .protection: return "checkmark.shield"
        case .journal: return "clock.arrow.circlepath"
        case .route: return "point.3.connected.trianglepath.dotted"
        case .settings: return "slider.horizontal.3"
        case .about: return "info.circle"
        }
    }
}

@MainActor
struct Workspace: View {
    @ObservedObject var model: Session
    @State var page: Page
    var setup: (Profile?) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var removing: Profile?
    @State private var deleteDialog = false
    @State private var configureDialog = false
    private var p: Palette { Palette(scheme) }
    @State private var prompt: RelayPrompt?
    @State private var preferences = Preferences.main
    private enum Preferences: String, CaseIterable {
        case main = "Основные", privacy = "Приватность", launch = "Приложения", about = "О приложении"
    }
    private var actions: RouteActions {
        RouteActions(navigate: { page = $0 }, addServer: { setup(nil) }, confirm: { prompt = $0 })
    }

    var body: some View {
        HStack(spacing: 0) {
            side.frame(width: 202).background(p.base)
            Rectangle().fill(p.line).frame(width: 1)
            VStack(spacing: 0) {
                header.padding(.horizontal, 27).frame(height: 68)
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        OperationNotice(model: model)
                        if let notice = model.protectionNotice, page != .overview,
                           page == .protection || page == .route(.claude) {
                            ProtectionBanner(notice: notice, showSettings: page == .protection ? nil : { page = .protection })
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        switch page {
                        case .overview: Overview(model: model, actions: actions)
                        case .servers: servers
                        case .protection: protection
                        case .journal(let service): journal(service)
                        case .route(let service): RouteDetail(model: model, service: service, actions: actions)
                        case .settings: settings
                        case .about: about
                        }
                    }.frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.horizontal, 27).padding(.bottom, 22)
                }.id(page)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(minWidth: 850, minHeight: 540)
            .background(p.panel).tint(p.blue).foregroundStyle(p.ink)
            .ignoresSafeArea(.container, edges: .top)
            .modifier(ConfirmAction(model: model, prompt: $prompt, actions: actions))
            .confirmationDialog("Удалить «\(removing?.name ?? "этот сервер")»?", isPresented: $deleteDialog, titleVisibility: .visible) {
                if let removing {
                    let activeServices = ProxyService.allCases.filter { model.profiles.activeID(for: $0) == removing.id }
                    if !activeServices.isEmpty {
                        ForEach(model.profiles.servers.filter { candidate in
                            candidate.id != removing.id && activeServices.contains(where: { candidate.supports($0) })
                        }) { next in
                            Button("Переключиться на \(next.name) и удалить") { model.remove(removing, replacement: next) }
                        }
                        Button("Отключить и удалить", role: .destructive) { model.remove(removing, replacement: nil) }
                    } else {
                        Button("Удалить профиль", role: .destructive) { model.remove(removing, replacement: nil) }
                    }
                }
            } message: {
                Text(removing.map { r in ProxyService.allCases.contains { model.profiles.activeID(for: $0) == r.id } } == true ?
                     "Можно переключиться на другой проверенный сервер или отключить туннель. Службы на VPS продолжат работать." :
                     "Профиль будет удалён с этого Mac. Службы на VPS продолжат работать.")
            }
            .confirmationDialog("Обновить настройки Claude Code?", isPresented: $configureDialog, titleVisibility: .visible) {
                Button("Сохранить настройки прокси") { model.configureCode() }
            } message: {
                Text("RelayDesk задаст HTTP_PROXY и HTTPS_PROXY и сохранит защищённую копию старого файла.")
            }
    }

    private var side: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                BrandGlyph(size: 35)
                Text("RelayDesk").font(.system(size: 21, weight: .bold)).tracking(-0.65)
            }.padding(.leading, 7).padding(.top, 56).padding(.bottom, 27)
            sidebarItem(.overview)
            sidebarItem(.servers)
            sidebarItem(.protection)
            sidebarItem(.journal(nil))
            Text("Маршруты").font(.system(size: 12, weight: .medium)).foregroundStyle(p.quiet)
                .padding(.leading, 11).padding(.top, 21).padding(.bottom, 5)
            ForEach(ProxyService.displayOrder) { sidebarItem(.route($0)) }
            Spacer(minLength: 12)
            Divider().padding(.bottom, 8)
            sidebarItem(.settings)
        }.padding(.horizontal, 13).padding(.bottom, 15)
    }

    private func sidebarItem(_ item: Page) -> some View {
        let selected = item == page || (item == .journal(nil) && item.title == page.title) ||
            (item == .settings && page == .about)
        return Button {
            if item == .settings { preferences = .main }
            page = item
        } label: {
            HStack(spacing: 11) {
                if case .route(let service) = item {
                    ServiceIcon(service: service, size: 20)
                    Text(service.title)
                    Spacer()
                    let state = model.profiles.active(for: service) == nil ? Health.idle : model.health(for: service)
                    Circle().fill(state == .connected ? Color(hex: 0x12AC79) : p.tone(state))
                        .frame(width: 7, height: 7).accessibilityLabel(state.title)
                } else {
                    Image(systemName: item.symbol).font(.system(size: 16)).frame(width: 20)
                    Text(item.title)
                    Spacer()
                    if item == .servers { Text("\(model.profiles.servers.count)").font(.caption) }
                    if item == .protection && model.protectionNotice != nil {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(p.amber)
                    }
                }
            }
            .font(.system(size: 14, weight: selected ? .semibold : .medium))
            .padding(.horizontal, 11).frame(height: 39)
            .foregroundStyle(selected ? p.blue : p.dim)
            .background(selected ? p.blue.opacity(p.dark ? 0.18 : 0.11) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var header: some View {
        HStack(spacing: 11) {
            if case .route = page {
                Button { page = .overview } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain).help("Вернуться к обзору")
            }
            Text(page.title).font(.system(size: 20, weight: .semibold)).tracking(-0.4)
            Spacer()
            switch page {
            case .overview:
                if !model.suspended && !model.assigned.isEmpty {
                    LastCheck(model: model).font(.system(size: 12))
                    Button(action: model.refresh) {
                        Image(systemName: "arrow.clockwise").frame(width: 22, height: 26).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Проверить все подключения").disabled(!model.available || model.refreshing)
                    Divider().frame(height: 18)
                }
                ProxySwitch(model: model, actions: actions)
            case .servers:
                Button { setup(nil) } label: { Label("Добавить сервер", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).disabled(!model.available)
            case .journal(let service):
                Button {
                    let lines = model.history.filtered(service).map {
                        $0.date.formatted(date: .numeric, time: .standard) + "  " + $0.title
                    }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                    model.detail = "Журнал скопирован."
                } label: { Label("Скопировать", systemImage: "doc.on.doc") }
                    .buttonStyle(ActionStyle()).disabled(model.history.filtered(service).isEmpty)
            default: EmptyView()
            }
        }
    }

    private func journal(_ service: ProxyService?) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Picker("Приложение", selection: Binding(get: { service }, set: { page = .journal($0) })) {
                Text("Все").tag(nil as ProxyService?)
                ForEach(ProxyService.displayOrder) { Text($0.title).tag(Optional($0)) }
            }.pickerStyle(.segmented).labelsHidden()
            Text("Текущий сеанс · последние 200 событий").font(.callout).foregroundStyle(p.dim)
            EventList(events: model.history.filtered(service))
        }
    }

    private var servers: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Выберите сервер для каждого приложения. Если сбой длится минуту, RelayDesk проверит резерв и переключит только нужный маршрут.")
                .foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
            if model.profiles.servers.isEmpty {
                Text("Добавьте первый сервер, чтобы настроить подключения.").padding(.vertical, 20)
            } else {
                VStack(spacing: 0) {
                    ForEach(model.profiles.servers) { server in
                        if server.id != model.profiles.servers.first?.id { Divider() }
                        serverRow(server)
                    }
                }.surface(p)
                Text("Резервные серверы").font(.system(size: 17, weight: .semibold)).padding(.top, 5)
                VStack(spacing: 0) {
                    ForEach(ProxyService.displayOrder) { service in
                        if service != .antigravity { Divider() }
                        ServerPicker(model: model, service: service, reserve: true, actions: actions) {
                            HStack(spacing: 10) {
                                ServiceIcon(service: service, size: 28)
                                Text(service.title)
                                Spacer()
                                let backup = model.profiles.backup(for: service)
                                if backup != nil && backup?.id == model.profiles.activeID(for: service) {
                                    Text("Сейчас активен").foregroundStyle(p.green)
                                }
                                Text(backup?.name ?? "Выбрать").foregroundStyle(p.dim).lineLimit(1)
                                Image(systemName: "chevron.down").font(.caption)
                            }.foregroundStyle(p.ink).padding(.horizontal, 15).frame(height: 49)
                        }
                    }
                }.surface(p)
            }
        }
    }

    private func serverRow(_ server: Profile) -> some View {
        let active = ProxyService.displayOrder.filter { model.profiles.activeID(for: $0) == server.id }
        let reserve = ProxyService.displayOrder.filter { model.reserve(for: $0)?.id == server.id }
        let usage = [active.map(\.title).joined(separator: ", "),
                     reserve.isEmpty ? "" : "Резерв для " + reserve.map(\.title).joined(separator: ", ")]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(spacing: 12) {
            ServerFlag(server: server)
            VStack(alignment: .leading, spacing: 3) {
                Text(server.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(server.egressIP ?? server.destination).monospaced().textSelection(.enabled)
                    if let region = server.locale?.summary { Text("· \(region)") }
                }.font(.system(size: 12)).foregroundStyle(p.dim).lineLimit(1).truncationMode(.middle)
                Text(usage.isEmpty ? "Не назначен" : usage).font(.system(size: 12)).foregroundStyle(p.dim)
                if let check = model.checks[server.id] {
                    Text(check).font(.caption).foregroundStyle(p.dim).textSelection(.enabled)
                }
            }.help(server.destination)
            Spacer(minLength: 5)
            if active.count > 1 {
                let ready = active.filter { model.health(for: $0) == .connected }.count
                Label("\(ready) из \(active.count)", systemImage: ready == active.count ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(ready == active.count ? p.green : p.amber).font(.caption).fixedSize()
                    .help(active.map { "\($0.title) · \(model.health(for: $0).title)" }.joined(separator: "\n"))
            } else if let service = active.first {
                let health = model.health(for: service)
                HStack(spacing: 5) {
                    Circle().fill(p.tone(health)).frame(width: 7, height: 7)
                    if health == .connected, let ms = model.snapshot(for: service)?.probe.milliseconds {
                        Text("\(ms) мс")
                    } else { Text(health.title) }
                }.foregroundStyle(p.dim).font(.caption)
            }
            Menu("Назначить") {
                ForEach(ProxyService.displayOrder.filter { server.supports($0) }) { service in
                    Button(service.title) {
                        if model.reserve(for: service)?.id == server.id { prompt = .reserve(service, server.id) }
                        else { model.select(server, for: service) }
                    }.disabled(active.contains(service))
                }
            }.fixedSize().disabled(!model.available)
            Menu {
                Button("Проверить доступность") { model.test(server) }.disabled(model.demo)
                Button("Редактировать профиль…") { setup(server) }
                if let ip = server.egressIP {
                    Button("Скопировать ожидаемый IP") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ip, forType: .string)
                    }
                }
                Divider()
                Button("Удалить профиль…", role: .destructive) { removing = server; deleteDialog = true }
            } label: { Image(systemName: "ellipsis").font(.system(size: 16)) }
                .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Действия для \(server.name)").disabled(!model.available)
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var protection: some View {
        VStack(alignment: .leading, spacing: 15) {
                settingsGroup("Защита Claude") {
                    ClientGuardControls(clients: model.claudeGuard.clients)
                    ClaudeGuardControls(guardModel: model.claudeGuard, setEnabled: model.setClaudeGuard)
                    if model.notificationAccess == .denied {
                        Text("Чтобы получать уведомления о блокировке, разрешите уведомления RelayDesk в macOS.")
                            .font(.caption).foregroundStyle(p.dim)
                    }
                }
        }.onAppear { model.refreshNotificationAccess() }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 15) {
            Picker("Настройки", selection: $preferences) {
                ForEach(Preferences.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            switch preferences {
            case .main:
                settingsGroup("Приложение") {
                    HStack(spacing: 12) {
                        Text("Оформление")
                        Picker("Оформление", selection: Binding(get: { model.theme }, set: { model.setTheme($0) })) {
                            ForEach(Theme.allCases) { Text($0.title).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 260)
                    }
                    Toggle("Открывать RelayDesk при входе", isOn: Binding(get: { model.loginStatus }, set: { model.setLogin($0) }))
                    Button("Выключить прокси и выйти") { prompt = .quit }
                        .buttonStyle(ActionStyle()).disabled(model.activity != nil)
                }
                settingsGroup("Уведомления") {
                    Toggle("Уведомлять о длительных сбоях", isOn: Binding(get: { model.notify }, set: { model.setNotifications($0) }))
                    Button("Открыть настройки уведомлений") { model.openNotificationSettings() }
                        .buttonStyle(ActionStyle())
                    if model.notificationAccess == .denied {
                        Text("В системных настройках выберите RelayDesk и включите «Допуск уведомлений».")
                            .font(.caption).foregroundStyle(p.dim)
                    }
                }
            case .privacy:
                settingsGroup("Окружение и приватность") {
                    Toggle("Отдавать часовой пояс, язык и локаль сервера", isOn: Binding(
                        get: { model.profiles.privacy.syncServerLocale },
                        set: { value in model.updatePrivacy { $0.syncServerLocale = value } }
                    ))
                    Text("Передаёт TZ, LANG, LC_ALL, --lang, -AppleLanguages и -AppleLocale активного VPS в запускаемые приложения и CLI.")
                        .font(.caption).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
                    Toggle("Защита WebRTC от утечки локального IP", isOn: Binding(
                        get: { model.profiles.privacy.protectWebRTC },
                        set: { value in model.updatePrivacy { $0.protectWebRTC = value } }
                    ))
                    Toggle("Отключать телеметрию Claude Code", isOn: Binding(
                        get: { model.profiles.privacy.disableClaudeTelemetry },
                        set: { value in model.updatePrivacy { $0.disableClaudeTelemetry = value } }
                    ))
                    Toggle("Переопределять User-Agent в Electron и Chrome", isOn: Binding(
                        get: { model.profiles.privacy.overrideUserAgent },
                        set: { value in model.updatePrivacy { $0.overrideUserAgent = value } }
                    ))
                    if model.profiles.privacy.overrideUserAgent {
                        HStack(spacing: 8) {
                            TextField(PrivacySettings.defaultUserAgent, text: Binding(
                                get: { model.profiles.privacy.customUserAgent ?? PrivacySettings.defaultUserAgent },
                                set: { value in
                                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                                    model.updatePrivacy {
                                        $0.customUserAgent = trimmed.isEmpty || trimmed == PrivacySettings.defaultUserAgent ? nil : trimmed
                                    }
                                }
                            )).textFieldStyle(.roundedBorder).font(.system(size: 11, design: .monospaced))
                            if model.profiles.privacy.customUserAgent != nil {
                                Button("Сбросить") {
                                    model.updatePrivacy { $0.customUserAgent = nil }
                                }.buttonStyle(CompactActionStyle())
                            }
                        }
                    }
                }
            case .launch:
                settingsGroup("Запуск приложений") {
                    serviceAppRow(for: .claude, action: model.openClaude)
                    Rectangle().fill(p.line).frame(height: 1)
                    serviceAppRow(for: .antigravity, action: model.openAntigravity)
                    Rectangle().fill(p.line).frame(height: 1)
                    serviceAppRow(for: .bb, action: model.openBB)
                    Text("RelayDesk проверяет исходящий IP выбранного VPS перед запуском, направляет трафик через локальный прокси и подставляет окружение сервера.")
                        .font(.caption).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
                    DisclosureGroup("Провайдер agy acp для BB (CLI)") {
                        VStack(alignment: .leading, spacing: 6) {
                            let agyPath = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/agy-relaydesk").path
                            Text(agyPath).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            Button("Скопировать путь к agy-relaydesk") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(agyPath, forType: .string)
                                model.detail = "Путь к agy-relaydesk скопирован."
                            }.buttonStyle(CompactActionStyle())
                        }.padding(.top, 6)
                    }.font(.caption).foregroundStyle(p.dim)
                }
                settingsGroup("Маршрутизация приложений") {
                    Text("Локальный HTTP / HTTPS-прокси")
                    Text(Ports.proxy).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    Text("Claude Code может использовать локальный прокси напрямую. Перезапустите его после настройки. RelayDesk не видит трафик запущенной сессии Claude Code или Claude Desktop.")
                        .font(.caption).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Настроить Claude Code…") { configureDialog = true }
                        Button("Проверить API Claude") { model.testAPI() }.disabled(model.health != .connected)
                    }.buttonStyle(ActionStyle()).disabled(model.activity != nil || model.blocked)
                    Divider()
                    Text("Браузер и VPN").fontWeight(.semibold)
                    Text("VPN может переопределять системный PAC. При включённой защите отдельный Chrome отправляет запросы к Claude через шлюз RelayDesk. Остальные сайты используют текущий сетевой маршрут Mac.")
                        .font(.caption).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
                    Button(model.claudeGuard.enabled ? "Открыть отдельный Chrome с защитой Claude" : "Открыть Chrome через прокси") {
                        model.openBrowser()
                    }.buttonStyle(ActionStyle())
                        .disabled((model.health != .connected && !model.claudeGuard.enabled) || model.activity != nil)
                }
            case .about: about
            }
        }.onAppear { model.refreshNotificationAccess() }
    }
    private var about: some View {
        settingsGroup("RelayDesk") {
            HStack(spacing: 11) {
                BrandGlyph(size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("RelayDesk").font(.headline)
                    Text("Версия \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.2.0")")
                        .foregroundStyle(p.dim)
                }
            }.padding(.bottom, 4)
            Text("Приватный HTTP-прокси через SSH для macOS. RelayDesk — независимое приложение, не связанное с Anthropic.")
                .foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
            Button("Выключить прокси и выйти") { prompt = .quit }
                .buttonStyle(ActionStyle()).disabled(model.activity != nil)
        }
    }
    private func serviceAppRow(for service: ProxyService, action: @escaping () -> Void) -> some View {
        let active = model.profiles.active(for: service)
        let health = active == nil ? Health.idle : model.health(for: service)
        let accent = p.serviceTone(service)
        return HStack(spacing: 10) {
            ServiceIcon(service: service, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(service.title).font(.system(size: 13, weight: .semibold))
                    StatusDot(color: p.tone(health), size: 6)
                    Text(active?.name ?? "Сервер не выбран")
                        .font(.system(size: 11)).foregroundStyle(p.dim)
                }
                HStack(spacing: 6) {
                    Text(service.proxyURL).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.dim).textSelection(.enabled)
                    if let region = active?.locale?.summary {
                        Text("· \(region)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(p.quiet)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 4)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(service.proxyURL, forType: .string)
                model.detail = "Адрес прокси \(service.title) скопирован."
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(CompactActionStyle())
                .help("Скопировать адрес прокси \(service.title)")
            Button("Открыть \(service.title)", action: action)
                .buttonStyle(CompactActionStyle(tint: accent))
                .disabled(health != .connected || model.suspended || model.activity != nil || model.blocked)
        }.padding(.vertical, 2)
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            MicroLabel(title: title)
            content().font(.callout)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).surface(p)
    }
}

@MainActor
private struct ClaudeGuardControls: View {
    @ObservedObject var guardModel: ClaudeGuard
    var setEnabled: (Bool) -> Void
    @State private var copied = false
    @Environment(\.colorScheme) private var scheme
    private var p: Palette { Palette(scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle("Защищённый запуск Claude Code в терминале", isOn: Binding(get: { guardModel.launchProtection }, set: { setEnabled($0) }))
            if guardModel.enabled {
                Label(guardModel.status.title, systemImage: guardModel.status == .allowed ? "checkmark.shield" : "shield.lefthalf.filled")
                    .foregroundStyle(guardModel.status == .allowed ? p.green : p.amber)
                if guardModel.launchProtection {
                    Button(copied ? "Команда скопирована" : "Скопировать команду для терминала") {
                        copied = guardModel.copyCommand()
                    }.buttonStyle(ActionStyle())
                }
            }
        }
    }
}

@MainActor
private struct ClientGuardControls: View {
    @ObservedObject var clients: ClientProtection

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if clients.requested {
                Toggle("Блокировать Claude без проверенного VPS", isOn: Binding(
                    get: { clients.requested }, set: { clients.setRequested($0) }
                )).disabled(clients.removing || clients.localCodeState == .legacyProfile)
                if clients.installed {
                    Label("Профиль защиты установлен", systemImage: "checkmark.circle.fill")
                    ForEach([("desktop", "Claude Desktop"), ("chrome", "Chrome"), ("safari", "Safari")], id: \.0) { id, name in
                        if let attempt = clients.attempts[id] {
                            switch attempt {
                            case .opening: Label("\(name) — открываем проверочную вкладку…", systemImage: "clock")
                            case .waiting: Label("\(name) — ждём ответ шлюза…", systemImage: "clock")
                            case .failed(let reason): Label("\(name) — \(reason)", systemImage: "exclamationmark.circle")
                            }
                        } else if let date = clients.confirmations?.dates[id] {
                            Label("\(name) — проверено \(date.formatted(date: .numeric, time: .shortened))", systemImage: "checkmark.circle")
                        } else {
                            Label(name + (id == "desktop" ? " — проверится при соединении с Claude" : " — проверится при открытии браузера"),
                                  systemImage: "clock")
                        }
                    }
                    Button(clients.checkingBrowsers ? "Идёт проверка…" : "Проверить Chrome и Safari") {
                        Task { await clients.verifyBrowsers() }
                    }.disabled(clients.checkingBrowsers)
                    if let summary = clients.checkSummary {
                        Text(summary).font(.caption).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Кнопка откроет проверочную вкладку в каждом установленном браузере, даже если он закрыт.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if clients.routingState == .needsProfile {
                    Text("Установите профиль защиты").fontWeight(.semibold)
                    Text("1. В сообщении «Профиль загружен» нажмите «ОК».")
                    Text("2. В разделе «\(ClientProtection.profilePaneName)» найдите список «Загружено». Дважды нажмите «RelayDesk — защита Claude».")
                    Text("3. Нажмите «Установить» и подтвердите действие. Вернитесь в RelayDesk — здесь появится отметка «Профиль защиты установлен».")
                    Button("Открыть «\(ClientProtection.profilePaneName)»") { clients.openProfileSettings() }
                    Text("Путь вручную — \(ClientProtection.profileSettingsPath). Если списка «Загружено» нет, загрузите профиль ещё раз.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Загрузить профиль") { clients.install() }
                } else if clients.routingState == .conflictingPolicy {
                    Button("Открыть «\(ClientProtection.profilePaneName)»") { clients.openProfileSettings() }
                }
            } else {
                Text("Защита блокирует выход Claude без проверенного VPS.")
                if clients.localCodeState == .available {
                    Button("Установить защиту и локальные команды") { clients.setRequested(true, includeLocalCode: true) }
                    Text("Локальные команды Claude Code получают права текущего пользователя Mac.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Button("Установить только защиту") { clients.setRequested(true) }
            }
            if clients.installed || clients.localCodeState == .legacyProfile {
                Divider()
                Text("Локальные команды Claude Code").fontWeight(.semibold)
                switch clients.localCodeState {
                case .available:
                    Text("Команды получат права текущего пользователя Mac. macOS обновит существующий профиль защиты.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Добавить локальные команды") { clients.install(includeLocalCode: true) }
                case .included:
                    Label("Локальные команды включены в профиль", systemImage: "checkmark.circle.fill")
                    Text("После изменения профиля перезапустите Claude Desktop.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Оставить только защиту") { clients.install(includeLocalCode: false) }
                case .legacyProfile:
                    Text("Для перехода на один профиль удалите «\(ClientRouting.legacyLocalCodeProfileName)» в macOS и добавьте локальные команды здесь.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Открыть «\(ClientProtection.profilePaneName)»") { clients.openProfileSettings() }
                case .managedElsewhere:
                    Text("Настройки Claude Code уже заданы другой политикой. Настроить доступ к командам может администратор этой политики.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error = clients.installerError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if !clients.message.isEmpty {
                Text(clients.message)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
