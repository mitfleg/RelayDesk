import SwiftUI
import UniformTypeIdentifiers
import RelayCore

@MainActor
struct SetupView: View {
    @ObservedObject var model: Setup
    var close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focus: Setup.Field?
    @State private var showingPassword = false
    private var p: Palette { Palette(scheme) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                BrandGlyph(size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.original == nil ? "Добавление сервера" : "Редактирование сервера").font(.system(size: 22, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Подключите VPS, которым вы управляете.").font(.system(size: 12)).foregroundStyle(p.dim)
                }
                Spacer()
                Tag(title: "SSH", tone: p.blue)
            }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if let failure = model.failure {
                        Label(failure, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(p.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if model.complete { completed }
                    else if let key = model.hostKey { trust(key) }
                    else if model.existing != nil { existing }
                    else if let profile = model.pendingEgress { egress(profile) }
                    else if !model.waiting { form }
                    if let stage = model.stage { progress(stage) }
                }.padding(20)
            }.defaultFocus($focus, .name)
            Divider()
            buttons.padding(16)
        }
        .frame(minWidth: 565, idealWidth: 610, minHeight: 605, idealHeight: 650)
        .background(p.base).foregroundStyle(p.ink).tint(p.blue)
        .task { if model.editable { focus = .name } }
        .onChange(of: model.fieldErrors) { new in
            let order: [Setup.Field] = [.name, .host, .port, .user, .password, .key, .sudo, .egress, .countryCode, .timezone, .language, .posixLocale]
            if let first = order.first(where: { new[$0] != nil }) { focus = first }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 13) {
            MicroLabel(title: "Сервер")
            field("Имя сервера", "Франкфурт", text: $model.name, id: .name)
            HStack(alignment: .top, spacing: 12) {
                field("IP-адрес или имя хоста", "vps.example.com", text: $model.host, id: .host)
                field("SSH-порт", "22", text: $model.port, id: .port).frame(width: 110)
            }
            field("Имя пользователя", "root", text: $model.user, id: .user)
            VStack(alignment: .leading, spacing: 8) {
                Text("Для чего использовать этот сервер").font(.system(size: 12, weight: .medium))
                HStack(spacing: 10) {
                    ForEach(ProxyService.displayOrder) { service in
                        ServiceToggleCard(service: service, selected: model.services.contains(service)) {
                            if model.services.contains(service) {
                                model.services.remove(service)
                            } else {
                                model.services.insert(service)
                            }
                        }
                    }
                }
                fieldError(.services)
                Text("Один сервер может обслуживать несколько сервисов, либо для каждого можно выбрать отдельный VPS.")
                    .font(.caption).foregroundStyle(p.dim)
            }
            Divider().padding(.vertical, 2)
            MicroLabel(title: "Аутентификация")
            if model.original != nil {
                Toggle("Заново настроить SSH и Tinyproxy", isOn: $model.reprovision)
                    .help("Нужно для смены способа входа или создания нового ключа туннеля")
            }
            if model.original == nil || model.reprovision || connectionChanged {
                Picker("Аутентификация", selection: $model.method) {
                    ForEach(Setup.Method.allCases) { method in Text(method.rawValue).tag(method) }
                }.pickerStyle(.segmented).labelsHidden()
                if model.method == .password {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Пароль SSH").font(.system(size: 12, weight: .medium))
                        HStack(spacing: 8) {
                            Group {
                                if showingPassword {
                                    TextField("Пароль", text: $model.password).focused($focus, equals: .password)
                                } else {
                                    SecureField("Пароль", text: $model.password).focused($focus, equals: .password)
                                }
                            }.accessibilityLabel("Пароль SSH").accessibilityIdentifier("ssh-password")
                            Button {
                                showingPassword.toggle()
                                DispatchQueue.main.async { focus = .password }
                            } label: { Image(systemName: showingPassword ? "eye.slash" : "eye") }
                                .accessibilityLabel(showingPassword ? "Скрыть пароль" : "Показать пароль")
                        }
                        fieldError(.password)
                    }
                } else {
                    HStack(alignment: .bottom, spacing: 8) {
                        field("Файл закрытого ключа", "~/.ssh/id_ed25519", text: $model.key, id: .key)
                        Button("Выбрать…", action: chooseKey)
                    }
                }
                if model.user != "root" {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Пароль sudo · необязательно").font(.system(size: 12, weight: .medium))
                        SecureField(model.method == .password ? "По умолчанию используется пароль SSH" : "Оставьте пустым для sudo без пароля",
                                    text: $model.sudo)
                            .accessibilityLabel("Пароль sudo").focused($focus, equals: .sudo)
                        fieldError(.sudo)
                    }
                }
            }
            field("Ожидаемый исходящий IP · необязательно", "Если не знаете, подтвердите IP после проверки", text: $model.egress, id: .egress)
            Divider().padding(.vertical, 2)
            HStack {
                MicroLabel(title: "Регион и локаль сервера · необязательно")
                Spacer()
                if model.original != nil {
                    Button("Определить с сервера") { model.detectLocaleFromServer() }
                        .buttonStyle(CompactActionStyle())
                        .disabled(model.waiting || model.session.activity != nil || model.session.demo)
                }
            }
            HStack(alignment: .top, spacing: 12) {
                field("Страна", "DE", text: $model.countryCode, id: .countryCode).frame(width: 90)
                field("Часовой пояс (TZ)", "Europe/Berlin", text: $model.timezone, id: .timezone)
            }
            HStack(alignment: .top, spacing: 12) {
                field("Язык (BCP-47)", "de-DE", text: $model.language, id: .language)
                field("Локаль (POSIX)", "de_DE.UTF-8", text: $model.posixLocale, id: .posixLocale)
            }
            Text("Если оставить пустым, RelayDesk определит часовой пояс, язык и локаль по исходящему IP сервера.")
                .font(.caption).foregroundStyle(p.dim)
        }.textFieldStyle(.roundedBorder)
    }

    private var connectionChanged: Bool {
        guard let original = model.original else { return true }
        return InputRules.normalizedHost(model.host) != original.host || model.user != original.username || Int(model.port) != original.sshPort
    }

    private func field(_ label: String, _ hint: String, text: Binding<String>, id: Setup.Field) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 12, weight: .medium))
            TextField(hint, text: text).accessibilityLabel(label).focused($focus, equals: id)
                .accessibilityIdentifier("server-\(id)")
            fieldError(id)
        }
    }
    @ViewBuilder private func fieldError(_ field: Setup.Field) -> some View {
        if let text = model.fieldErrors[field] {
            Text(text).font(.system(size: 11)).foregroundStyle(p.red)
        }
    }

    private func trust(_ key: HostKey) -> some View {
        card("Сверьте отпечаток SSH", "lock.shield",
             "Сверьте отпечаток SHA256 с данными в панели хостинга или консоли VPS. Продолжайте, только если они совпадают.") {
            Text("\(model.host):\(model.port)").font(.system(size: 12, design: .monospaced)).foregroundStyle(p.dim)
            Text(key.fingerprint).font(.system(size: 12, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
        }
    }
    private var existing: some View {
        card("Tinyproxy уже установлен", "server.rack",
             "Можно использовать работающий прокси на 127.0.0.1:8888 или сохранить копию конфигурации и заменить её. При замене Tinyproxy перезапустится.") {
            Button("Сохранить копию и заменить конфигурацию…") { showReplacePrompt = true }.foregroundStyle(p.amber)
                .confirmationDialog("Заменить конфигурацию Tinyproxy на VPS?", isPresented: $showReplacePrompt) {
                    Button("Сохранить копию и заменить", role: .destructive) { model.continueWithExisting(replace: true) }
                } message: { Text("У клиентов, которые используют старую конфигурацию, может пропасть доступ.") }
        }
    }
    @State private var showReplacePrompt = false

    private func egress(_ profile: Profile) -> some View {
        card("Подтвердите исходящий IP", "arrow.triangle.branch",
             "Исходящий IP отличается от SSH-адреса. Подтвердите, если ожидаете такой маршрут.") {
            LabeledContent("Адрес SSH", value: profile.endpoint)
            LabeledContent("Проверенный исходящий IP", value: profile.egressIP ?? "—")
        }
    }
    private var completed: some View {
        card("Сервер сохранён", "checkmark.circle.fill",
             "Исходящий IP проверен. Подключиться к серверу или проверить его можно на экране «Серверы».") { EmptyView() }
    }
    private func card<Content: View>(_ title: String, _ icon: String, _ hint: String,
                                    @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(p.blue)
            Text(hint).font(.callout).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
            content()
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).surface(p)
    }

    private func progress(_ stage: SetupStage) -> some View {
        let stages = SetupStage.allCases
        let index = stages.firstIndex(of: stage) ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            MicroLabel(title: "Ход настройки")
            ForEach(stages.indices, id: \.self) { i in
                HStack(spacing: 9) {
                    if i == index && model.waiting { ProgressView().controlSize(.small).frame(width: 15, height: 15) }
                    else { Image(systemName: i < index || model.complete ? "checkmark.circle.fill" : "circle").frame(width: 15) }
                    Text(stages[i].rawValue).font(.system(size: 12, weight: i == index ? .semibold : .regular))
                }.foregroundStyle(i < index || model.complete ? p.green : i == index ? p.ink : p.quiet)
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).surface(p)
    }

    private var buttons: some View {
        HStack {
            Button(model.complete ? "Готово" : model.waiting ? "Отмена" : model.editable ? "Отмена" : "Назад") {
                if model.complete || model.editable { close() } else { model.goBack(); focus = .name }
            }.disabled(model.waiting).keyboardShortcut(.cancelAction)
            Spacer()
            if !model.complete {
                Button(primaryTitle) {
                    focus = nil
                    if model.hostKey != nil { model.trust() }
                    else if model.existing != nil { model.continueWithExisting(replace: false) }
                    else if model.pendingEgress != nil { model.acceptEgress() }
                    else { model.submit() }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(model.waiting || model.session.activity != nil)
            }
        }
    }
    private var primaryTitle: String {
        if model.waiting { return "Выполняется…" }
        if model.hostKey != nil { return "Доверять ключу" }
        if model.existing != nil { return "Проверить и использовать" }
        if model.pendingEgress != nil { return "Подтвердить IP" }
        if model.original != nil && !model.reprovision && !connectionChanged { return "Сохранить изменения" }
        return "Продолжить"
    }

    private func chooseKey() {
        let chooser = NSOpenPanel()
        chooser.title = "Выберите закрытый ключ SSH"
        chooser.canChooseFiles = true; chooser.canChooseDirectories = false; chooser.allowsMultipleSelection = false
        chooser.showsHiddenFiles = true
        chooser.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if let window = NSApp.keyWindow {
            chooser.beginSheetModal(for: window) { result in
                if result == .OK, let file = chooser.url { model.key = file.path; focus = .key }
            }
        }
    }
}
