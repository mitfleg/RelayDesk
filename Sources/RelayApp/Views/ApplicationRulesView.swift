import AppKit
import SwiftUI
import UniformTypeIdentifiers
import RelayCore

@MainActor
struct ApplicationRulesView: View {
    @ObservedObject var protection: ApplicationProtection
    @ObservedObject var pause: PauseSupervisor
    let profiles: Profiles
    let demo: Bool
    var screenShareMode = false
    @State private var edited: ProtectionRule?
    @State private var showingPresets = false
    @State private var showingCustomCLI = false
    @State private var copied: String?
    @Environment(\.colorScheme) private var scheme
    private var p: Palette { Palette(scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Text("При потере маршрута приложение встанет на паузу. После подтверждения IP работа продолжится.")
                    .foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Menu {
                    Button("Выбрать приложение .app…", action: choose)
                    Button("Из каталога пресетов…") { showingPresets = true }
                    Button("Добавить CLI-процесс…") { showingCustomCLI = true }
                } label: {
                    Label("Добавить", systemImage: "plus")
                }
                .menuStyle(.borderedButton)
                .fixedSize()
                .disabled(demo)
            }
            ForEach(protection.rules) { rule in
                Divider()
                row(rule)
            }
            if pause.failed {
                Label("Не удалось приостановить все процессы.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(p.red)
            } else if pause.holding {
                Label(pause.count == 0 ? "Ожидаем запуск приложений с ограниченным доступом" :
                      "Процессов на паузе — \(pause.count)", systemImage: "pause.circle")
                    .foregroundStyle(p.amber)
            }
            if let error = protection.error {
                HStack {
                    Text(error).foregroundStyle(p.red).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Закрыть") { protection.error = nil }
                }
            }
            Divider()
            Text("Кнопка запуска передаёт прокси приложению, если оно поддерживает такие настройки. При обычном запуске правило управляет только паузой. Штатный выход из RelayDesk снимает паузу.")
                .font(.caption).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
        }
        .sheet(item: $edited) { rule in
            RuleEditor(rule: rule, profiles: profiles, existing: protection.rules.contains { $0.id == rule.id },
                       screenShareMode: screenShareMode,
                       save: { protection.save($0) }, remove: { protection.remove(rule) })
        }
        .sheet(isPresented: $showingPresets) {
            PresetPickerSheet(existingIDs: Set(protection.rules.map(\.id)), profiles: profiles) { preset in
                let route = profiles.active(for: preset.defaultService) != nil ? preset.defaultService :
                    (ProxyService.displayOrder.first { profiles.active(for: $0) != nil } ?? preset.defaultService)
                edited = ProtectionRule(target: preset.target, service: route, enabled: true)
            }
        }
        .sheet(isPresented: $showingCustomCLI) {
            CustomCLISheet(profiles: profiles) { rule in
                protection.save(rule)
            }
        }
    }

    private func row(_ rule: ProtectionRule) -> some View {
        let state = protection.states[rule.id] ?? .disabled
        let countdown = protection.quitCountdowns[rule.id]
        return HStack(spacing: 10) {
            Image(systemName: rule.target.isCLI ? "terminal" : "macwindow")
                .font(.system(size: 17)).frame(width: 30, height: 30).foregroundStyle(p.blue)
                .background(p.well, in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 3) {
                Text(rule.target.name).fontWeight(.medium).lineLimit(1).help(rule.id)
                HStack(spacing: 6) {
                    Text(state.rawValue).font(.caption)
                        .foregroundStyle(state == .disabled ? p.dim : state == .allowed ? p.green : p.amber)
                    if let countdown {
                        Text("· закрытие через \(countdown) с").font(.caption).foregroundStyle(p.red).monospacedDigit()
                    }
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text(rule.service.title).fontWeight(.medium)
                Text(ruleSummary(rule))
                    .foregroundStyle(p.dim).font(.caption)
            }
            if let argument = rule.target.launchArgument {
                Button {
                    guard let executable = Bundle.main.executablePath else { return }
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString("\(Run.quote(executable)) \(Run.quote(argument))", forType: .string) {
                        copied = rule.id
                    }
                } label: { Image(systemName: copied == rule.id ? "checkmark" : "doc.on.doc").frame(width: 15) }
                .help("Скопировать команду для запуска через выбранный маршрут")
                .disabled(state != .allowed || protection.ports[rule.id] == nil || demo)
            } else if rule.target.isCLI, let bin = rule.target.cliBinary {
                Button {
                    guard let executable = Bundle.main.executablePath else { return }
                    let cmd = "\(Run.quote(executable)) --run --service \(rule.service.rawValue) --rule \(Run.quote(rule.id)) -- \(Run.quote(bin))"
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(cmd, forType: .string) {
                        copied = rule.id
                    }
                } label: { Image(systemName: copied == rule.id ? "checkmark" : "doc.on.doc").frame(width: 15) }
                .help("Скопировать защищённую команду запуска \(bin)")
                .disabled(demo)
            } else {
                Button {
                    Task { await protection.open(rule, profiles: profiles) }
                } label: { Image(systemName: "play.fill").frame(width: 15) }
                .help("Запустить через прокси выбранного маршрута")
                .disabled(state != .allowed || protection.ports[rule.id] == nil || demo)
            }
            Button { edited = rule } label: { Image(systemName: "slider.horizontal.3") }
                .help("Изменить правило").disabled(demo)
            Toggle("Автопауза для \(rule.target.name)", isOn: Binding(get: { rule.enabled }, set: {
                var copy = rule
                copy.enabled = $0
                protection.save(copy)
            })).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(demo)
        }.padding(.vertical, 1)
    }

    private func ruleSummary(_ rule: ProtectionRule) -> String {
        var parts: [String] = []
        if !rule.pins.isEmpty { parts.append("IP/CIDR: \(rule.pins.count)") }
        if !rule.allowedCountries.isEmpty { parts.append(rule.allowedCountries.joined(separator: ",")) }
        if parts.isEmpty { return "IP выбранного VPS" }
        return parts.joined(separator: " · ")
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Выбрать"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await edit(url) }
    }

    private func edit(_ url: URL) async {
        do {
            let target = try await Task.detached(priority: .userInitiated) { try AppTarget.selected(url) }.value
            if let existing = protection.rules.first(where: { $0.id == target.id }) {
                guard existing.target.team == nil || existing.target.team == target.team else {
                    throw RelayError("Уже есть правило с другой подписью. Проверьте приложение.")
                }
                edited = ProtectionRule(target: target, service: existing.service, enabled: existing.enabled,
                                        includeChildren: existing.includeChildren, pins: existing.pins,
                                        allowedCountries: existing.allowedCountries, holdOnCrash: existing.holdOnCrash,
                                        outageAction: existing.outageAction)
            } else {
                let route = ProxyService.displayOrder.first { profiles.active(for: $0) != nil } ?? .claude
                edited = ProtectionRule(target: target, service: route, enabled: true)
            }
        } catch { protection.error = error.localizedDescription }
    }
}

@MainActor
private struct PresetPickerSheet: View {
    let existingIDs: Set<String>
    let profiles: Profiles
    let onSelect: (AppPreset) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let categories = Array(NSOrderedSet(array: AppPresetCatalog.all.map(\.category))) as? [String] ?? []
        VStack(alignment: .leading, spacing: 14) {
            Text("Каталог пресетов").font(.title2.bold())
            Text("Выберите ИИ-клиент, редактор, CLI-агент или браузер для защиты от утечки IP.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(categories, id: \.self) { category in
                        Text(category.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(AppPresetCatalog.all.filter { $0.category == category }) { preset in
                            let added = existingIDs.contains(preset.id)
                            HStack {
                                Image(systemName: preset.target.isCLI ? "terminal" : "macwindow")
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.name).fontWeight(.medium)
                                    Text(preset.hint).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(added ? "Добавлено" : "Добавить") {
                                    dismiss()
                                    onSelect(preset)
                                }
                                .disabled(added)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }.frame(height: 340)
            HStack {
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(width: 480)
    }
}

@MainActor
private struct CustomCLISheet: View {
    let profiles: Profiles
    let onAdd: (ProtectionRule) -> Void
    @State private var name = ""
    @State private var binaryName = ""
    @State private var executablePath = ""
    @State private var argumentSubstring = ""
    @State private var service: ProxyService = .claude
    @State private var validation: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Новое CLI-правило").font(.title2.bold())
            TextField("Название (например, Codex CLI)", text: $name).textFieldStyle(GlassTextFieldStyle())
            TextField("Имя процесса (например, codex или node)", text: $binaryName).textFieldStyle(GlassTextFieldStyle())
            TextField("Полный путь (необязательно)", text: $executablePath).textFieldStyle(GlassTextFieldStyle())
            TextField("Подстрока аргументов (например, @openai/codex)", text: $argumentSubstring).textFieldStyle(GlassTextFieldStyle())
            Picker("Маршрут", selection: $service) {
                ForEach(ProxyService.displayOrder) { item in
                    Text("\(item.title) · \(profiles.active(for: item)?.name ?? "нет сервера")").tag(item)
                }
            }
            if let validation { Text(validation).foregroundStyle(.red).font(.caption) }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.buttonStyle(ActionStyle()).keyboardShortcut(.cancelAction)
                Button("Добавить") {
                    do {
                        let target = try AppTarget.customCLI(name: name, binaryName: binaryName,
                                                               executablePath: executablePath, argumentSubstring: argumentSubstring)
                        onAdd(ProtectionRule(target: target, service: service, enabled: true))
                        dismiss()
                    } catch {
                        validation = error.localizedDescription
                    }
                }.buttonStyle(PrimaryGlassButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 480)
    }
}

@MainActor
private struct RuleEditor: View {
    @State var rule: ProtectionRule
    let profiles: Profiles
    let existing: Bool
    var screenShareMode = false
    let save: (ProtectionRule) -> Void
    let remove: () -> Void
    @State private var addresses = ""
    @State private var countries = ""
    @State private var outageMode = 0
    @State private var validation: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(rule.target.name).font(.title2.bold())
            Text(rule.id).foregroundStyle(.secondary).textSelection(.enabled)
            Picker("Маршрут", selection: $rule.service) {
                ForEach(ProxyService.displayOrder) { service in
                    Text("\(service.title) · \(profiles.active(for: service)?.name ?? "нет сервера")").tag(service)
                }
            }
            if let ip = profiles.active(for: rule.service)?.egressIP {
                Text("IP выбранного сервера — \(PrivacyRedactor.displayIP(ip, hidden: screenShareMode))")
                    .textSelection(.enabled)
            } else {
                Text("Маршрут не настроен. При включении правила приложение встанет на паузу.").foregroundStyle(.orange)
            }
            if screenShareMode && !rule.pins.isEmpty {
                LabeledContent("Разрешённые IP или CIDR", value: "Скрыты в режиме созвона (правил: \(rule.pins.count))")
                    .foregroundStyle(.secondary)
            } else {
                TextField("Разрешённые IP или CIDR (например, 203.0.113.0/24)", text: $addresses)
                    .textFieldStyle(GlassTextFieldStyle())
            }
            TextField("Разрешённые страны ISO (например, DE, NL, FI)", text: $countries)
                .textFieldStyle(GlassTextFieldStyle())
            Text("Пустые поля разрешают подтверждённый IP активного VPS, включая резервный. Заполненные списки дополнительно проверяют подсеть и страну.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Ставить приложение на паузу при сбое", isOn: $rule.enabled)
            Toggle("Включая дочерние процессы", isOn: $rule.includeChildren)
            Toggle("Оставлять на паузе при аварийном сбое RelayDesk", isOn: $rule.holdOnCrash)
            Picker("При долгом обрыве", selection: $outageMode) {
                Text("Держать на паузе бессрочно").tag(0)
                Text("Закрыть приложение через 20 с").tag(20)
                Text("Закрыть приложение через 60 с").tag(60)
            }
            if let validation { Text(validation).foregroundStyle(.red) }
            HStack {
                if existing && !rule.target.isCLI { Button("Удалить правило", role: .destructive) { remove(); dismiss() } }
                else if existing && rule.target.launchArgument == nil {
                    Button("Удалить правило", role: .destructive) { remove(); dismiss() }
                }
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    do {
                        if !(screenShareMode && !rule.pins.isEmpty) {
                            rule.pins = try ProtectionRule.parsePins(addresses)
                        }
                        rule.allowedCountries = try ProtectionRule.parseCountries(countries)
                        rule.outageAction = outageMode > 0 ? .quitAfter(seconds: outageMode) : .holdIndefinitely
                        save(rule)
                        dismiss()
                    } catch { validation = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 520)
            .onAppear {
                addresses = rule.pins.joined(separator: ", ")
                countries = rule.allowedCountries.joined(separator: ", ")
                outageMode = rule.outageAction.quitSeconds ?? 0
            }
    }
}
