import SwiftUI
import RelayCore

enum RelayPrompt: Equatable {
    case stop, restart(ProxyService), reserve(ProxyService, String), quit
    case choose(ProxyService, Bool)

    var title: String {
        switch self {
        case .stop: return "Выключить прокси?"
        case .choose(let service, let reserve): return "\(reserve ? "Резерв" : "Сервер") для \(service.title)"
        case .restart(let service): return "Перезапустить SSH для \(service.title)?"
        case .reserve: return "Перейти на резерв?"
        case .quit: return "Выключить прокси и выйти?"
        }
    }

    var action: String {
        switch self {
        case .stop: return "Выключить все"
        case .choose: return "Выбрать"
        case .restart: return "Перезапустить"
        case .reserve: return "Переключить"
        case .quit: return "Выключить и выйти"
        }
    }
}

struct RouteActions {
    let navigate: (Page) -> Void
    let addServer: (ProxyService?) -> Void
    let confirm: (RelayPrompt) -> Void
}

@MainActor
struct ConfirmAction: ViewModifier {
    @ObservedObject var model: Session
    @Binding var prompt: RelayPrompt?
    let actions: RouteActions

    func body(content: Content) -> some View {
        content.disabled(prompt != nil).accessibilityHidden(prompt != nil)
            .overlay {
                if let question = prompt {
                    ZStack {
                        Color.black.opacity(0.24).ignoresSafeArea().onTapGesture { prompt = nil }
                        if case let .choose(service, reserve) = question {
                            ServerList(model: model, service: service, reserve: reserve, actions: actions, prompt: $prompt)
                        } else {
                            VStack(alignment: .leading, spacing: 13) {
                                Text(question.title).font(.headline)
                                Text(message(question)).font(.callout).fixedSize(horizontal: false, vertical: true)
                                HStack {
                                    Spacer()
                                    Button("Отмена") { prompt = nil }.buttonStyle(ActionStyle()).keyboardShortcut(.cancelAction)
                                    Button(question.action) { prompt = nil; accept(question) }
                                        .buttonStyle(PrimaryGlassButtonStyle()).disabled(model.activity != nil)
                                }
                            }.padding(20).frame(maxWidth: 350)
                                .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
                                .shadow(color: .black.opacity(0.28), radius: 22, y: 10)
                        }
                    }
                }
            }
    }

    private func message(_ prompt: RelayPrompt) -> String {
        switch prompt {
        case .choose: return prompt.title
        case .stop, .quit: return "Остановятся все SSH-туннели. Текущие запросы могут прерваться. Серверы и настройки сохранятся."
        case .restart(let service): return "Активные запросы \(service.title) могут прерваться. Другие маршруты продолжат работать."
        case .reserve(let service, _):
            let target = model.reserve(for: service)?.name ?? "—"
            return "После проверки IP переключим \(service.title) на «\(target)». Другие маршруты сохранятся."
        }
    }

    private func accept(_ question: RelayPrompt) {
        switch question {
        case .choose: return
        case .stop: model.setPower(false)
        case .quit: model.powerOffAndQuit()
        case .restart(let service): model.restartRoute(service)
        case .reserve(let service, let id):
            guard let backup = model.reserve(for: service), backup.id == id else {
                model.error = "Резерв изменился. Проверьте выбранный сервер."
                return
            }
            model.select(backup, for: service)
        }
    }
}

@MainActor
struct PrivacyButton: View {
    @ObservedObject var model: Session
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette(scheme)
        let title = model.screenShareMode ? "Показать IP и адреса серверов" : "Скрыть IP и адреса серверов"
        Button { model.screenShareMode.toggle() } label: {
            Image(systemName: model.screenShareMode ? "eye.slash.fill" : "eye")
                .foregroundStyle(model.screenShareMode ? p.blue : p.ink)
        }
        .help(title).accessibilityLabel(title)
        .accessibilityValue(model.screenShareMode ? "Адреса скрыты" : "Адреса видны")
    }
}

@MainActor
struct ProxySwitch: View {
    @ObservedObject var model: Session
    let actions: RouteActions
    var compact = false

    var body: some View {
        let on = !model.suspended && !model.assigned.isEmpty
        HStack(spacing: 9) {
            if !compact { Text("Прокси").font(.system(size: 13, weight: .medium)) }
            Toggle("Прокси", isOn: Binding(get: { on }, set: { enabled in
                guard on != enabled else { return }
                if enabled { model.setPower(true) } else { actions.confirm(.stop) }
            }))
            .labelsHidden().toggleStyle(.switch).tint(.green)
            .disabled(model.demo || model.blocked || model.activity != nil || (!model.suspended && model.assigned.isEmpty))
            .help(on ? "Выключить все маршруты" : "Включить прокси")
        }
    }
}

@MainActor
struct OperationNotice: View {
    @ObservedObject var model: Session
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let p = Palette(scheme)
        if let rawMessage = model.error ?? model.activity ?? model.detail {
            let message = PrivacyRedactor.redactFreeText(rawMessage, profiles: model.profiles, hidden: model.screenShareMode)
            let tone = model.error != nil ? p.red : p.blue
            HStack(spacing: 9) {
                if model.activity != nil { ProgressView().controlSize(.small) }
                else { Image(systemName: model.error == nil ? "info.circle" : "exclamationmark.triangle") }
                Text(message).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if model.activity == nil && !model.blocked {
                    Button { model.error = nil; model.detail = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Закрыть сообщение")
                }
            }
            .foregroundStyle(tone)
            .padding(11)
            .background(tone.opacity(0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tone.opacity(0.32), lineWidth: 1)
            }
        }
    }
}

@MainActor
struct Dashboard: View {
    @ObservedObject var model: Session
    let show: (Page) -> Void
    let addServer: (ProxyService?) -> Void
    let dismiss: () -> Void
    @State private var route: ProxyService?
    @State private var prompt: RelayPrompt?
    @Environment(\.colorScheme) private var scheme
    private var p: Palette { Palette(scheme) }
    private var actions: RouteActions {
        RouteActions(navigate: { page in
            if case .route(let service) = page { route = service }
            else { show(page) }
        }, addServer: addServer, confirm: { prompt = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if route != nil {
                    Button { route = nil } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Назад")
                } else { BrandGlyph(size: 27).padding(.trailing, 3) }
                Text(route == nil ? "RelayDesk" : "Маршрут").font(.system(size: 17, weight: .bold))
                Spacer()
                ProxySwitch(model: model, actions: actions, compact: true).padding(.trailing, 7)
                PrivacyButton(model: model)
                Button { show(.account) } label: { Image(systemName: "person.crop.circle") }
                    .help("Аккаунт").accessibilityLabel("Аккаунт")
                Button { show(.settings) } label: { Image(systemName: "gearshape") }
                    .help("Настройки").accessibilityLabel("Настройки")
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .help("Скрыть панель").accessibilityLabel("Скрыть панель")
            }.buttonStyle(ToolbarIconStyle(size: 29)).padding(.horizontal, 18).frame(height: 58)
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    UpdateReminder()
                    OperationNotice(model: model)
                    if let route {
                        RouteDetail(model: model, service: route, actions: actions, compact: true)
                    } else {
                        Overview(model: model, actions: actions, compact: true)
                    }
                }.padding(.horizontal, 15).padding(.bottom, 9)
            }.id(route)
            HStack(spacing: 18) {
                Button { show(.servers) } label: { Label("Серверы", systemImage: "server.rack") }
                Button { show(.journal(nil)) } label: { Label("Журнал", systemImage: "clock.arrow.circlepath") }
                Spacer(minLength: 0)
                Button { show(route.map(Page.route) ?? .overview) } label: {
                    Label("Развернуть", systemImage: "macwindow").foregroundStyle(p.blue)
                }
            }
            .buttonStyle(.plain).font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 17).frame(height: 42)
            .navigationGlass(Capsule())
            .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 13)
        }
        .background { LiquidWindowBackdrop(dark: p.dark) }
        .foregroundStyle(p.ink).tint(p.blue)
        .modifier(ConfirmAction(model: model, prompt: $prompt, actions: actions))
        .onReceive(NotificationCenter.default.publisher(for: StatusPanel.didDismiss)) { _ in
            prompt = nil
            route = nil
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(p.dark ? 0.19 : 0.68), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("relay-dashboard")
    }
}

@MainActor
struct Overview: View {
    @ObservedObject var model: Session
    let actions: RouteActions
    var compact = false
    @Environment(\.colorScheme) private var scheme
    private var p: Palette { Palette(scheme) }

    private var firstRoute: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Выберите приложение").font(.system(size: compact ? 16 : 18, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(ProxyService.displayOrder) { service in
                    if service != ProxyService.displayOrder.first { Divider().padding(.leading, 64) }
                    Button { actions.addServer(service) } label: {
                        HStack(spacing: 12) {
                            ServiceIcon(service: service, size: compact ? 32 : 37)
                            Text(service.title).font(.system(size: 14, weight: .medium))
                            Spacer()
                            Text(service.subtitle).font(.system(size: 12)).monospacedDigit()
                                .foregroundStyle(p.dim)
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .medium))
                                .foregroundStyle(p.quiet)
                        }.padding(.horizontal, 16).frame(height: compact ? 58 : 65).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityLabel("Добавить сервер для \(service.title)")
                    .accessibilityValue(service.subtitle)
                }
            }.surface(p)
            Text("Один сервер можно использовать для нескольких приложений.")
                .font(.system(size: 12)).foregroundStyle(p.dim)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 11 : 16) {
            SummaryPanel(model: model, actions: actions, compact: compact)
            if let notice = model.protectionNotice, model.profiles.active != nil {
                ProtectionBanner(notice: notice, showSettings: { actions.navigate(.protection(.profile)) })
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            if model.profiles.servers.isEmpty && !model.blocked && !model.suspended && model.activity == nil {
                firstRoute
            } else if !model.profiles.servers.isEmpty {
                VStack(spacing: compact ? 8 : 11) {
                    HStack {
                        Text("Приложения").font(.system(size: compact ? 16 : 18, weight: .semibold))
                            .foregroundStyle(p.ink).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if compact {
                            Button(action: model.refresh) { Label("Проверить", systemImage: "arrow.clockwise") }
                                .disabled(!model.available || model.refreshing)
                        } else {
                            Button { actions.navigate(.servers) } label: { Text("Все серверы"); Image(systemName: "chevron.right") }
                        }
                    }.buttonStyle(.plain).foregroundStyle(p.blue)
                    VStack(spacing: 0) {
                        ForEach(ProxyService.displayOrder) { service in
                            if service != ProxyService.displayOrder.first { Divider().padding(.leading, compact ? 58 : 68) }
                            AppRouteRow(model: model, service: service, actions: actions, compact: compact)
                        }
                    }
                    .surface(p, radius: compact ? 17 : 20)
                }
            }
            if compact && !model.profiles.servers.isEmpty {
                HStack {
                    if model.protectionNotice == nil && model.profiles.active != nil {
                        Button { actions.navigate(.protection(.profile)) } label: {
                            Label("Защита Claude включена", systemImage: "checkmark.shield").foregroundStyle(p.green)
                        }.buttonStyle(.plain)
                    }
                    Spacer()
                    LastCheck(model: model)
                }.font(.system(size: 12))
            } else if !compact && !model.history.events.isEmpty && !model.profiles.servers.isEmpty {
                VStack(spacing: 9) {
                    HStack {
                        Text("Последние события").font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { actions.navigate(.journal(nil)) } label: {
                            Text("Весь журнал"); Image(systemName: "chevron.right")
                        }.buttonStyle(.plain).foregroundStyle(p.blue)
                    }
                    EventList(events: Array(model.history.filtered(nil).prefix(3)))
                }
            }
        }
    }
}

@MainActor
struct LastCheck: View {
    @ObservedObject var model: Session
    var body: some View {
        if !model.suspended, let date = model.assigned.compactMap({ model.snapshot(for: $0)?.checkedAt }).max() {
            HStack(spacing: 4) {
                Text("Проверено")
                Text(date, format: .dateTime.hour().minute().second().locale(Locale(identifier: "ru_RU")))
                    .monospacedDigit()
            }.foregroundStyle(.secondary).accessibilityElement(children: .combine)
        }
    }
}

@MainActor
private struct SummaryPanel: View {
    @ObservedObject var model: Session
    let actions: RouteActions
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    private var p: Palette { Palette(scheme) }
    private var healthy: Bool { model.overallHealth == .connected && model.assigned.count == ProxyService.displayOrder.count }
    private var problem: ProxyService? { model.blocked || model.suspended ? nil : model.attention }
    private var title: String {
        if model.blocked { return "Профили недоступны" }
        if model.suspended { return "Прокси выключен" }
        if model.profiles.servers.isEmpty && model.activity == nil { return "Первое подключение" }
        if let service = problem {
            if model.changing.contains(service) { return "\(service.title) · переподключение" }
            switch model.issue(for: service) {
            case .unverified: return "\(service.title) · IP не подтверждён"
            case .mismatch: return "\(service.title) · IP не совпадает"
            default: return "\(service.title) без связи"
            }
        }
        if healthy { return "Все маршруты работают" }
        if model.overallHealth == .checking { return "Проверяем соединение" }
        if model.assigned.isEmpty { return "Назначьте сервер" }
        return model.assigned.count == 1 ? "Маршрут работает" : "Маршруты работают"
    }
    private var hint: String {
        if model.blocked { return "Проверьте сообщение об ошибке." }
        if model.suspended { return "Профили и настройки сохранены." }
        if model.profiles.servers.isEmpty { return "Подключите VPS по SSH или импортируйте ссылку на прокси." }
        if let service = problem {
            return model.issue(for: service)?.hint(service) ?? "Дождитесь проверки сервера."
        }
        if model.overallHealth == .checking { return "Проверяем SSH и исходящий IP." }
        if model.assigned.isEmpty { return "Выберите сервер для приложения в списке ниже." }
        if !healthy { return "Выберите сервер для остальных приложений." }
        return "Исходящий IP проверен у всех приложений."
    }
    var body: some View {
        let count = model.assigned.filter { model.health(for: $0) == .connected }.count
        let total = ProxyService.displayOrder.count
        let state = model.assigned.isEmpty && !model.blocked && !model.suspended ? Health.idle : model.overallHealth
        let tone = p.tone(state)
        VStack(alignment: .leading, spacing: compact ? 7 : 8) {
            HStack(spacing: 7) {
                Image(systemName: state.icon).font(.system(size: compact ? 13 : 15, weight: .semibold))
                Text("Подключено \(count) из \(total)").font(.system(size: compact ? 12 : 13, weight: .semibold))
                    .monospacedDigit()
            }
            .foregroundStyle(tone)
            Text(title).font(.system(size: compact ? 19 : 27, weight: .bold)).tracking(-0.5)
                .fixedSize(horizontal: false, vertical: true)
            if !compact || !healthy {
                Text(hint).font(.system(size: compact ? 12 : 13)).foregroundStyle(p.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.blocked {
                if model.suspended {
                    Button("Включить прокси") { model.setPower(true) }
                        .buttonStyle(PrimaryGlassButtonStyle()).disabled(model.activity != nil || model.demo)
                } else if model.profiles.servers.isEmpty {
                    HStack {
                        Button("Аккаунт") { actions.navigate(.account) }.buttonStyle(PrimaryGlassButtonStyle())
                        Button { actions.addServer(nil) } label: { Label("Добавить сервер", systemImage: "plus") }
                            .buttonStyle(ActionStyle()).disabled(model.activity != nil)
                    }
                } else if let problem {
                    HStack {
                        Button(action: model.refresh) { Label("Проверить снова", systemImage: "arrow.clockwise") }
                            .buttonStyle(PrimaryGlassButtonStyle()).disabled(model.refreshing)
                        if let backup = model.reserve(for: problem) {
                            Button("На резерв") { actions.confirm(.reserve(problem, backup.id)) }.buttonStyle(ActionStyle())
                        }
                    }.padding(.top, 3).disabled(!model.available)
                }
            }
        }
        .padding(.trailing, compact || !healthy ? 0 : 120)
        .padding(.horizontal, compact ? 17 : 24)
        .padding(.vertical, compact ? 15 : 19)
        .frame(maxWidth: .infinity, minHeight: compact ? 102 : 155, alignment: .leading)
        .background {
            RouteArtwork(dark: p.dark, compact: compact, active: healthy)
                .equatable()
        }
        .clipShape(RoundedRectangle(cornerRadius: compact ? 20 : 24, style: .continuous))
    }
}

@MainActor
struct ServerPicker<Content: View>: View {
    @ObservedObject var model: Session
    let service: ProxyService
    var reserve = false
    let actions: RouteActions
    @ViewBuilder let label: () -> Content

    var body: some View {
        Button { actions.confirm(.choose(service, reserve)) } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(!model.available)
            .help(reserve ? "Назначить резерв для \(service.title)" : "Изменить сервер для \(service.title)")
    }
}

struct ServerSearch: View {
    @Binding var query: String
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    // Never use hidden addresses or login details as a search index.
    static func matches(_ options: [Profile], query: String) -> [Profile] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return options }
        return options.filter {
            $0.name.localizedStandardContains(value) || $0.locale?.summary?.localizedStandardContains(value) == true
        }
    }

    static var empty: some View {
        Text("Серверы не найдены").foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).padding(.vertical, 20)
    }

    var body: some View {
        let p = Palette(scheme)
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(p.quiet)
            TextField("Поиск по названию или региону", text: $query)
                .textFieldStyle(.plain).focused($focused)
            if !query.isEmpty {
                Button { query = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(p.quiet).accessibilityLabel("Очистить поиск")
            }
        }.padding(.horizontal, 12).frame(height: 35).background(p.well, in: Capsule())
            .overlay { Capsule().strokeBorder(focused ? p.blue : p.line, lineWidth: focused ? 1.5 : 0.5).allowsHitTesting(false) }
    }
}

@MainActor
private struct ServerList: View {
    @ObservedObject var model: Session
    let service: ProxyService
    let reserve: Bool
    let actions: RouteActions
    @Binding var prompt: RelayPrompt?
    @State private var query = ""
    @Environment(\.colorScheme) private var scheme
    private var p: Palette { Palette(scheme) }

    var body: some View {
        let options = reserve ? model.profiles.availableBackups(for: service) :
            model.profiles.servers.filter { $0.supports(service) }
        let selected = reserve ? model.profiles.backupID(for: service) : model.profiles.activeID(for: service)
        let canSearch = options.count > 4
        let results = canSearch ? ServerSearch.matches(options, query: query) : options
        VStack(alignment: .leading, spacing: 12) {
            Text(prompt?.title ?? "").font(.system(size: 18, weight: .semibold))
            Text(reserve ? "После минуты сбоя проверим резерв и переключим только этот маршрут." :
                    "Перед переключением проверим соединение и исходящий IP.")
                .foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
            if canSearch { ServerSearch(query: $query) }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(results) { server in
                        Button {
                            prompt = nil
                            if reserve { model.setBackup(server.id, for: service) }
                            else if model.reserve(for: service)?.id == server.id { actions.confirm(.reserve(service, server.id)) }
                            else { model.select(server, for: service) }
                        } label: {
                            HStack(spacing: 11) {
                                ServerFlag(server: server)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(server.name).fontWeight(.semibold).lineLimit(1)
                                    Text(PrivacyRedactor.displayIP(server.egressIP, hidden: model.screenShareMode))
                                        .monospaced().foregroundStyle(p.dim).font(.caption)
                                }
                                Spacer()
                                if selected == server.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(p.blue).accessibilityLabel("Выбран") }
                                else if !reserve && model.reserve(for: service)?.id == server.id {
                                    Text("Резерв").foregroundStyle(p.dim)
                                }
                            }.padding(.horizontal, 12).frame(height: 53)
                                .background(selected == server.id ? p.blue.opacity(0.10) : .clear)
                                .contentShape(Rectangle())
                        }
                        if server.id != results.last?.id || reserve { Divider() }
                    }
                    if !options.isEmpty && results.isEmpty { ServerSearch.empty }
                    if reserve {
                        Button {
                            prompt = nil
                            model.setBackup(nil, for: service)
                        } label: {
                            HStack {
                                Text("Без резерва")
                                Spacer()
                                if selected == nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(p.blue).accessibilityLabel("Выбран") }
                            }.padding(12).contentShape(Rectangle())
                        }
                    } else if options.isEmpty {
                        Text("Для этого приложения ещё нет серверов.").padding(12)
                    }
                }.buttonStyle(.plain).disabled(!model.available)
            }.frame(height: CGFloat(min(canSearch ? 225 : 275, max(52, 54 * options.count + (reserve ? 44 : 0)))))
                .background(p.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack {
                Button {
                    prompt = nil
                    actions.addServer(service)
                } label: { Label("Добавить сервер", systemImage: "plus") }
                    .buttonStyle(.plain).foregroundStyle(p.blue).disabled(!model.available)
                Spacer()
                Button("Отмена") { prompt = nil }.buttonStyle(ActionStyle()).keyboardShortcut(.cancelAction)
            }
        }.padding(21).frame(maxWidth: 402)
            .background(p.panel, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
            .foregroundStyle(p.ink)
            .shadow(color: .black.opacity(0.24), radius: 22, y: 10)
    }
}

@MainActor
private struct AppRouteRow: View {
    @ObservedObject var model: Session
    let service: ProxyService
    let actions: RouteActions
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    private var p: Palette { Palette(scheme) }
    private var server: Profile? { model.profiles.active(for: service) }
    private var state: Health { server == nil ? .idle : model.health(for: service) }
    private var ready: Bool { state == .connected }
    private var ms: Int? { ready ? model.snapshot(for: service)?.probe.milliseconds : nil }
    private var caption: String {
        if compact && ready { return "В сети" }
        if compact && model.suspended { return "Выключен" }
        if server == nil { return compact ? "Нет сервера" : "Не настроено" }
        if let issue = model.issue(for: service) {
            switch issue {
            case .unverified, .mismatch: return issue.title
            default: return "Нет связи"
            }
        }
        return state.title
    }

    private var identity: some View {
        Button { actions.navigate(.route(service)) } label: {
            HStack(spacing: 11) {
                ServiceIcon(service: service, size: compact ? 34 : 39)
                VStack(alignment: .leading, spacing: 4) {
                    Text(service.title).font(.system(size: compact ? 14 : 15, weight: .semibold))
                    HStack(spacing: 5) {
                        Circle().fill(ready ? Color(hex: 0x12AC79) : p.tone(state)).frame(width: 6, height: 6)
                        Text(caption).font(.system(size: 12)).foregroundStyle(p.tone(state))
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }.lineLimit(1)
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help("\(service.title) · \(caption)")
    }

    private var chooseServer: some View {
        ServerPicker(model: model, service: service, actions: actions) {
            HStack(spacing: 6) {
                ServerFlag(server: server)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(server?.name ?? "Выбрать").lineLimit(1)
                            .font(.system(size: compact ? 12 : 13, weight: .medium))
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium)).foregroundStyle(p.quiet)
                    }
                    if compact, let ms {
                        Text("\(ms) мс").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(p.dim)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 36)
            .foregroundStyle(p.ink)
        }
        .accessibilityLabel("Сервер для \(service.title)")
        .accessibilityValue(server?.name ?? "Не выбран")
        .help(server?.name ?? "Выбрать сервер")
    }

    var body: some View {
        HStack(spacing: compact ? 8 : 13) {
            identity.frame(minWidth: compact ? 133 : 154, maxWidth: .infinity, alignment: .leading)
            chooseServer.frame(minWidth: compact ? 92 : 133, maxWidth: .infinity, alignment: .leading)
            if !compact {
                HStack(spacing: 9) {
                    if let ms {
                        let samples = model.history.latency[service] ?? []
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 9) {
                                if samples.count > 1 { ResponseGraph(samples: samples) }
                                Text("\(ms) мс")
                            }.fixedSize()
                            Text("\(ms) мс")
                        }
                    } else { Text("—") }
                    Spacer(minLength: 0)
                }.font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(p.dim)
                    .frame(minWidth: 60, maxWidth: .infinity)
            }
            Button {
                if ready { model.open(service) }
                else if model.suspended { model.setPower(true) }
                else { actions.navigate(.route(service)) }
            } label: {
                HStack(spacing: 6) {
                    Text(ready ? "Открыть" : model.suspended ? "Включить" : server == nil ? "Настроить" : "Подробнее")
                    if ready && !compact { Image(systemName: "arrow.up.right").font(.system(size: 12)) }
                }.frame(minWidth: compact ? 52 : 78).foregroundStyle(p.blue)
            }.buttonStyle(ActionStyle(highlighted: true)).fixedSize().disabled(model.activity != nil || model.blocked)
            Button { actions.navigate(.route(service)) } label: {
                Image(systemName: "chevron.right").foregroundStyle(p.quiet).frame(width: 18, height: 30).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Маршрут \(service.title)")
        }
        .padding(.horizontal, compact ? 12 : 18).padding(.vertical, compact ? 13 : 14)
        .background(model.issue(for: service) == nil ? .clear : p.amber.opacity(0.07), in: RoundedRectangle(cornerRadius: 15))
    }
}
