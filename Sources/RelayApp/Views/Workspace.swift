import SwiftUI
import UserNotifications
import RelayCore

enum Page: String, CaseIterable, Identifiable {
    case servers = "Серверы", settings = "Настройки", about = "О приложении"
    var id: Self { self }
    var symbol: String {
        switch self { case .servers: return "server.rack"; case .settings: return "slider.horizontal.3"; case .about: return "info.circle" }
    }
}

@MainActor
struct Workspace: View {
    @ObservedObject var model: Session
    @Binding var page: Page
    var setup: (Profile?) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var removing: Profile?
    @State private var deleteDialog = false
    @State private var configureDialog = false
    private var p: Palette { Palette(scheme) }
    var body: some View {
        HStack(spacing: 0) {
            side.frame(width: 165)
            Rectangle().fill(p.line).frame(width: 1)
            VStack(spacing: 0) {
                header
                Rectangle().fill(p.line).frame(height: 1)
                if let notice = model.protectionNotice {
                    ProtectionBanner(notice: notice, showSettings: page == .settings ? nil : { page = .settings })
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        if let error = model.error {
                            Label(error, systemImage: "exclamationmark.circle.fill").foregroundStyle(p.red).font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12).surface(p)
                        } else if let detail = model.detail {
                            Label(detail, systemImage: "info.circle").foregroundStyle(p.dim).font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12).surface(p)
                        }
                        switch page {
                        case .servers: servers
                        case .settings: settings
                        case .about: about
                        }
                    }.frame(maxWidth: .infinity, alignment: .topLeading).padding(20)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(minWidth: 690, minHeight: 480)
            .background(p.base).tint(p.blue).foregroundStyle(p.ink)
            .confirmationDialog("Удалить «\(removing?.name ?? "этот сервер")»?", isPresented: $deleteDialog, titleVisibility: .visible) {
                if let removing {
                    if removing.id == model.profiles.activeID || removing.id == model.profiles.geminiID {
                        ForEach(model.profiles.servers.filter { $0.id != removing.id }) { next in
                            Button("Переключиться на \(next.name) и удалить") { model.remove(removing, replacement: next) }
                        }
                        Button("Отключить и удалить", role: .destructive) { model.remove(removing, replacement: nil) }
                    } else {
                        Button("Удалить профиль", role: .destructive) { model.remove(removing, replacement: nil) }
                    }
                }
            } message: {
                Text(removing?.id == model.profiles.activeID || removing?.id == model.profiles.geminiID ?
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
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                BrandGlyph(size: 27)
                Text("RelayDesk").font(.system(size: 15, weight: .semibold))
            }.padding(.bottom, 17).padding(.horizontal, 6)
            ForEach(Page.allCases) { item in
                Button { page = item } label: {
                    Label(item.rawValue, systemImage: item.symbol).font(.system(size: 13, weight: page == item ? .semibold : .regular))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).padding(.vertical, 8)
                        .background(page == item ? p.blue.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(page == item ? p.blue : p.dim)
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(page == item ? .isSelected : [])
            }
            Spacer()
            Label(model.health.title, systemImage: model.health.icon)
                .font(.system(size: 11, weight: .medium)).foregroundStyle(p.tone(model.health))
                .padding(.horizontal, 6)
        }.padding(14).background(p.well)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(page.rawValue).font(.system(size: 25, weight: .semibold)).tracking(-0.6).accessibilityAddTraits(.isHeader)
                Text(page == .servers ? "Выберите сервер для подключения." :
                        page == .settings ? "Настройте RelayDesk и приложения, которые используют прокси." : "Менеджер прокси для macOS")
                    .font(.system(size: 12)).foregroundStyle(p.dim)
            }
            Spacer()
            if page == .servers {
                Button { setup(nil) } label: { Label("Добавить сервер", systemImage: "plus") }
                    .buttonStyle(ActionStyle(highlighted: true)).keyboardShortcut("n", modifiers: .command)
                    .disabled(model.activity != nil || model.blocked || model.suspended)
            }
        }.padding(20)
    }

    private var servers: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let activity = model.activity {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(activity + "…").font(.system(size: 12)).foregroundStyle(p.dim)
                }.padding(.bottom, 4)
            }
            MicroLabel(title: "Профилей: \(model.profiles.servers.count)")
            if !model.profiles.servers.isEmpty { backupSettings }
            if model.profiles.servers.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Добавьте первый VPS").font(.headline)
                    Text("Можно настроить Tinyproxy или использовать уже работающий локальный прокси на VPS.").foregroundStyle(p.dim)
                    Button("Добавить сервер") { setup(nil) }.buttonStyle(ActionStyle(highlighted: true))
                        .disabled(model.activity != nil || model.blocked || model.suspended)
                }.font(.callout).padding(15).frame(maxWidth: .infinity, alignment: .leading).surface(p)
            }
            ForEach(model.profiles.servers) { server in
                serverRow(server)
            }
        }
    }

    private var backupSettings: some View {
        settingsGroup("Резервное подключение") {
            Picker("Резерв Claude", selection: Binding(get: { model.profiles.backupID }, set: { model.setBackup($0) })) {
                Text("Выключено").tag(nil as String?)
                ForEach(model.profiles.availableBackups) { server in
                    Text(server.name).tag(Optional(server.id))
                }
            }.disabled(model.activity != nil || model.suspended || model.blocked)
            if model.profiles.backupID != nil && model.profiles.backupID == model.profiles.activeID {
                Text("Сейчас работает резервный VPS. На другой сервер можно вернуться вручную.")
                    .font(.caption).foregroundStyle(p.dim)
            } else if model.profiles.availableBackups.isEmpty {
                Text("Для резерва нужен отдельный VPS с сохранённым исходящим IP.")
                    .font(.caption).foregroundStyle(p.dim)
            } else {
                Text("При длительном сбое RelayDesk проверит резерв и переключится на него, если исходящий IP совпадёт с ожидаемым.")
                    .font(.caption).foregroundStyle(p.dim)
            }
            if model.profiles.servers.contains(where: { $0.use.supportsGemini }) {
                Picker("Резерв Gemini", selection: Binding(get: { model.profiles.geminiBackupID }, set: { model.setGeminiBackup($0) })) {
                    Text("Выключено").tag(nil as String?)
                    ForEach(model.profiles.availableGeminiBackups) { server in
                        Text(server.name).tag(Optional(server.id))
                    }
                }.disabled(model.activity != nil || model.suspended || model.blocked)
            }
        }
    }
    private func serverRow(_ server: Profile) -> some View {
        let claudeActive = server.id == model.profiles.activeID
        let geminiActive = server.id == model.profiles.geminiID
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Image(systemName: "server.rack").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(claudeActive || geminiActive ? p.blue : p.quiet).frame(width: 32, height: 33)
                    .background(p.well, in: RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(server.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(server.destination).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.dim)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                if claudeActive { Tag(title: "CLAUDE", tone: p.blue) }
                if geminiActive { Tag(title: "GEMINI", tone: p.blue) }
                Spacer(minLength: 4)
                if server.use.supportsClaude && !claudeActive {
                    Button("Для Claude") { model.select(server, for: .claude) }.buttonStyle(ActionStyle())
                        .help("Подключить \(server.name) для Claude после проверки исходящего IP")
                        .disabled(model.activity != nil || model.suspended)
                }
                if server.use.supportsGemini && !geminiActive {
                    Button("Для Gemini") { model.select(server, for: .gemini) }.buttonStyle(ActionStyle())
                        .help("Подключить \(server.name) для Gemini после проверки исходящего IP")
                        .disabled(model.activity != nil || model.suspended)
                }
                if claudeActive {
                    Image(systemName: model.health.icon).foregroundStyle(p.tone(model.health))
                        .accessibilityLabel("Claude: \(model.health.title)")
                }
                if geminiActive {
                    Image(systemName: model.geminiHealth.icon).foregroundStyle(p.tone(model.geminiHealth))
                        .accessibilityLabel("Gemini: \(model.geminiHealth.title)")
                }
                Menu {
                    Button("Проверить доступность") { model.test(server) }
                    Button("Редактировать профиль…") { setup(server) }
                    if let ip = server.egressIP {
                        Button("Скопировать ожидаемый IP") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(ip, forType: .string)
                        }
                    }
                    Divider()
                    Button("Удалить профиль…", role: .destructive) { removing = server; deleteDialog = true }
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 15)) }
                    .menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Действия для \(server.name)").disabled(model.activity != nil || model.suspended)
            }
            if let check = model.checks[server.id] {
                Text(check).font(.system(size: 11)).foregroundStyle(p.dim).textSelection(.enabled)
            }
        }.padding(12).surface(p, radius: 9)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 15) {
            settingsGroup("Защита Claude") {
                ClientGuardControls(clients: model.claudeGuard.clients)
                ClaudeGuardControls(guardModel: model.claudeGuard, setEnabled: model.setClaudeGuard)
                if model.notificationAccess == .denied {
                    Text("Чтобы получать уведомления о блокировке, разрешите уведомления RelayDesk в macOS.")
                        .font(.caption).foregroundStyle(p.dim)
                }
            }
            settingsGroup("Приложение") {
                Picker("Оформление", selection: Binding(get: { model.theme }, set: { model.setTheme($0) })) {
                    ForEach(Theme.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).frame(maxWidth: 290)
                Toggle("Открывать RelayDesk при входе", isOn: Binding(get: { model.loginStatus }, set: { model.setLogin($0) }))
                Button("Выключить прокси и выйти") { model.powerOffAndQuit() }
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
        }.onAppear { model.refreshNotificationAccess() }
    }
    private var about: some View {
        settingsGroup("RelayDesk") {
            HStack(spacing: 11) {
                BrandGlyph(size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("RelayDesk").font(.headline)
                    Text("Версия \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.1.6")")
                        .foregroundStyle(p.dim)
                }
            }.padding(.bottom, 4)
            Text("Приватный HTTP-прокси через SSH для macOS. RelayDesk — независимое приложение, не связанное с Anthropic.")
                .foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
            Button("Выключить прокси и выйти") { model.powerOffAndQuit() }
                .buttonStyle(ActionStyle()).disabled(model.activity != nil)
        }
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
