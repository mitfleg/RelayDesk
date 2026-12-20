import AppKit
import SwiftUI
import UniformTypeIdentifiers
import RelayCore
import SystemConfiguration

@MainActor
struct SetupView: View {
    @ObservedObject var model: Setup
    var close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focus: Setup.Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showReplacePrompt = false
    @State private var showLocaleSection = false
    @State private var interfaces: [String] = []
    private var p: Palette { Palette(scheme) }

    private static let xhttpModes = ["auto", "stream-one", "packet-up", "stream-up"]

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let failure = model.failure {
                        errorBanner(failure)
                    }
                    if model.complete { completed }
                    else if let key = model.hostKey { trust(key) }
                    else if model.existing != nil { existing }
                    else if let profile = model.pendingEgress { egress(profile) }
                    else if !model.waiting { form }
                    if let stage = model.stage { progress(stage) }
                }
                .padding(.horizontal, 22)
                .padding(.top, 6)
                .padding(.bottom, 18)
            }
            .defaultFocus($focus, .name)
            footerBar
        }
        .frame(minWidth: 575, idealWidth: 630, minHeight: 560, idealHeight: 720)
        .background { LiquidWindowBackdrop(dark: p.dark) }
        .ignoresSafeArea(.container, edges: .top)
        .foregroundStyle(p.ink)
        .tint(p.blue)
        .textFieldStyle(GlassTextFieldStyle())
        .task {
            interfaces = UpstreamRunner.availableInterfaces()
            if !model.countryCode.isEmpty || !model.timezone.isEmpty || !model.egress.isEmpty {
                showLocaleSection = true
            }
            if model.editable { focus = .name }
        }
        .onChange(of: model.fieldErrors) { new in
            let order: [Setup.Field] = [.name, .host, .port, .user, .password, .key, .sudo, .egress, .countryCode, .timezone, .language, .posixLocale]
            if [.egress, .countryCode, .timezone, .language, .posixLocale].contains(where: { new[$0] != nil }) {
                showLocaleSection = true
            }
            if let first = order.first(where: { new[$0] != nil }) { focus = first }
        }
    }

    private var header: some View {
        HStack(spacing: 13) {
            BrandGlyph(size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.original == nil ? "Добавление сервера" : "Редактирование сервера")
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.4)
                    .accessibilityAddTraits(.isHeader)
                Text(model.mode == .ssh ? "Укажите адрес VPS и способ входа по SSH." :
                         "Вставьте ссылку для импорта или заполните параметры вручную.")
                    .font(.system(size: 12))
                    .foregroundStyle(p.dim)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Tag(title: model.mode == .ssh ? "SSH" : model.upstreamProto.rawValue.uppercased(), tone: p.blue)
        }
        .padding(.horizontal, 22)
        .padding(.top, 37)
        .padding(.bottom, 10)
    }

    private func errorBanner(_ raw: String) -> some View {
        let redacted = PrivacyRedactor.redactFreeText(raw, profiles: model.session.profiles, hidden: model.session.screenShareMode)
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return HStack(spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(p.red)
            Text(redacted)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(p.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(p.red.opacity(p.dark ? 0.14 : 0.09), in: shape)
        .overlay {
            shape.strokeBorder(p.red.opacity(0.42), lineWidth: 1)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.original == nil {
                LiquidSegmentedPicker(
                    options: Setup.Mode.allCases,
                    selection: Binding(get: { model.mode }, set: { model.selectMode($0) }),
                    title: \.rawValue
                )
            }
            servicesCard
            if model.mode == .external {
                externalForm
            } else {
                sshForm
            }
        }
    }

    private var externalForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Импорт по ссылке", systemImage: "link.badge.plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(p.blue)
                    Spacer()
                    Button {
                        if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !clip.isEmpty {
                            model.upstreamURI = clip
                            model.applyUpstreamURI()
                        }
                    } label: {
                        Label("Вставить из буфера", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(CompactActionStyle(tint: p.blue))
                }

                HStack(spacing: 8) {
                    GlassSecureInput(placeholder: "Ссылка или IP:порт:логин:пароль", text: $model.upstreamURI, monospaced: true)
                        .onChange(of: model.upstreamURI) { next in
                            let clean = next.trimmingCharacters(in: .whitespacesAndNewlines)
                            if clean.contains("://") || (clean.first?.isNumber == true && clean.contains(":")) {
                                model.applyUpstreamURI(silentOnIncomplete: true)
                            }
                        }
                        .onSubmit { model.applyUpstreamURI() }
                    Button("Разобрать") { model.applyUpstreamURI() }
                        .buttonStyle(ActionStyle(highlighted: true))
                }

                if !model.host.isEmpty && !model.upstreamURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.failure == nil {
                    let transportBadge = (UpstreamConfig.canonicalNetwork(model.upstreamNetwork) ?? "tcp").uppercased()
                    let securityBadge = model.certificateSHA256 != nil && model.upstreamProto == .vless
                        ? "TLS · SHA-256"
                        : (!model.upstreamPublicKey.isEmpty ? "REALITY" : (model.upstreamTLS ? "TLS" : "RAW"))
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(p.green)
                        let address = PrivacyRedactor.displayEndpoint("\(model.host):\(model.port)", hidden: model.session.screenShareMode)
                        Text("\(model.upstreamProto.rawValue.uppercased()) · \(transportBadge) · \(securityBadge) · \(address)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(p.green)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                if model.upstreamProto == .vless {
                    Divider()
                    interfacePicker
                }
            }
            .padding(15)
            .surface(p, radius: 16)

            VStack(alignment: .leading, spacing: 12) {
                MicroLabel(title: "Параметры прокси")
                field("Имя сервера", "Амстердам VLESS", text: $model.name, id: .name)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Протокол").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                    protocolPillRow
                }

                if model.session.screenShareMode && model.original != nil {
                    LabeledContent("Сервер", value: PrivacyRedactor.displayEndpoint(model.host, hidden: true))
                    LabeledContent("Ожидаемый исходящий IP", value: PrivacyRedactor.displayIP(model.egress.isEmpty ? nil : model.egress, hidden: true))
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        field("Сервер", "proxy.example.com", text: $model.host, id: .host)
                        field("Порт", "443", text: $model.port, id: .port).frame(width: 112)
                    }
                }

                if model.upstreamProto == .socks5 || model.upstreamProto == .http {
                    HStack(alignment: .top, spacing: 12) {
                        field("Логин · необязательно", "user", text: $model.user, id: .user)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Пароль · необязательно").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                            GlassSecureInput(placeholder: "Пароль", text: $model.upstreamSecret)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.upstreamProto == .vless ? "UUID пользователя" : "Пароль / Ключ")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(p.dim)
                        GlassSecureInput(
                            placeholder: model.upstreamProto == .vless ? "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx" : "Пароль",
                            text: $model.upstreamSecret,
                            monospaced: model.upstreamProto == .vless
                        )
                    }
                }

                if model.upstreamProto == .shadowsocks {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Метод шифрования").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                        TextField("aes-256-gcm, 2022-blake3-aes-128-gcm", text: $model.upstreamCipher)
                    }
                }
                if model.upstreamProto == .http {
                    Toggle("HTTPS (TLS для прокси)", isOn: $model.upstreamTLS)
                }
            }
            .padding(16)
            .surface(p, radius: 16)

            if model.upstreamProto == .vless || model.upstreamProto == .trojan {
                transportAndRealityCard
            }

            optionalLocaleCard(isSSH: false)
        }
    }

    private var protocolPillRow: some View {
        LiquidSegmentedPicker(options: UpstreamProtocol.allCases, selection: Binding(
            get: { model.upstreamProto },
            set: { proto in
                model.upstreamProto = proto
                switch proto {
                case .socks5, .http, .shadowsocks: model.upstreamTLS = false
                case .vless, .trojan: model.upstreamTLS = true
                }
            }
        )) { proto in
            switch proto {
            case .vless: return "VLESS"
            case .trojan: return "Trojan"
            case .socks5: return "SOCKS5"
            case .shadowsocks: return "Shadowsocks"
            case .http: return "HTTP(S)"
            }
        }
    }

    private var interfacePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Подключение к серверу", systemImage: "network")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Picker("Подключение к серверу", selection: $model.directInterface) {
                    Text("Как в macOS").tag(String?.none)
                    ForEach(interfaces, id: \.self) { name in
                        Text("Напрямую · \(interfaceLabel(name))").tag(Optional(name))
                    }
                    if let name = model.directInterface, !interfaces.contains(name) {
                        Text("\(name) · недоступно").tag(Optional(name))
                    }
                }.labelsHidden().fixedSize().accessibilityIdentifier("vless-interface")
            }
            if model.directInterface != nil {
                Text("Только соединение с VLESS-сервером пойдёт в обход VPN. Сервер увидит внешний IP вашей сети.")
                    .font(.caption).foregroundStyle(p.amber).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "info.circle.fill").foregroundStyle(p.blue).accessibilityHidden(true)
                    Text(interfaces.isEmpty
                         ? "Для первой проверки VLESS лучше выключить VPN. Для прямого подключения нужен Wi‑Fi или Ethernet."
                         : "Для первой проверки VLESS лучше выключить VPN. Если с включённым VPN нет связи, попробуйте «Напрямую».")
                        .foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12))
                .accessibilityIdentifier("vless-vpn-note")
            }
        }
        .onChange(of: model.directInterface) { _ in model.failure = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            interfaces = UpstreamRunner.availableInterfaces()
        }
    }

    private func interfaceLabel(_ name: String) -> String {
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        guard let nic = all.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == name }),
              let label = SCNetworkInterfaceGetLocalizedDisplayName(nic) as String? else { return name }
        return "\(String(label.prefix(18))) (\(name))"
    }

    private var transportAndRealityCard: some View {
        let activeNet = UpstreamConfig.canonicalNetwork(model.upstreamNetwork) ?? "tcp"
        return VStack(alignment: .leading, spacing: 12) {
            MicroLabel(title: "Транспорт и TLS / Reality")

            if model.session.screenShareMode && model.original != nil {
                LabeledContent("SNI", value: PrivacyRedactor.displayEndpoint(model.upstreamSNI.isEmpty ? "—" : model.upstreamSNI, hidden: true))
                LabeledContent("Транспорт", value: activeNet.uppercased())
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Транспорт").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                    LiquidSegmentedPicker(options: UpstreamConfig.supportedNetworks, selection: Binding(
                        get: { activeNet }, set: { model.upstreamNetwork = $0 }
                    )) { $0 == "httpupgrade" ? "UPGRADE" : $0.uppercased() }
                }

                if ["xhttp", "ws", "httpupgrade", "h2"].contains(activeNet) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Путь").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                            TextField(activeNet == "xhttp" ? "/v1/health" : "/ws", text: $model.upstreamWSPath)
                                .font(.system(size: 12.5, design: .monospaced))
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Host / Authority · необязательно").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                            TextField("cdn.example.com", text: $model.upstreamWSHost)
                        }
                    }
                }

                if activeNet == "xhttp" {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Режим XHTTP").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                        LiquidSegmentedPicker(options: Self.xhttpModes, selection: Binding(
                            get: { model.upstreamXHTTPMode.lowercased() }, set: { model.upstreamXHTTPMode = $0 }
                        ), title: { $0 })
                    }
                }

                if activeNet == "grpc" {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("gRPC Service Name").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                        TextField("gun", text: $model.upstreamGRPCServiceName)
                            .font(.system(size: 12.5, design: .monospaced))
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("SNI (Server Name Indication)").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                    TextField("Например, edge.example.org", text: $model.upstreamSNI)
                }
            }

            if model.upstreamProto == .vless {
                if let pin = model.certificateSHA256 {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("Отпечаток сертификата TLS · SHA-256", systemImage: "lock.shield")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                        Text(pin).textSelection(.enabled)
                            .font(.system(size: 11, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Reality Public Key (pbk)").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                            TextField("Публичный ключ Reality", text: $model.upstreamPublicKey)
                                .font(.system(size: 12, design: .monospaced))
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Short ID (sid)").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                            TextField("a1b2c3d4", text: $model.upstreamShortID)
                                .font(.system(size: 12, design: .monospaced))
                        }
                        .frame(width: 145)
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Flow · необязательно").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                        TextField("xtls-rprx-vision (для TCP)", text: $model.upstreamFlow)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("uTLS Fingerprint").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                        TextField("firefox / chrome", text: $model.upstreamFingerprint)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    .frame(width: 145)
                }
            }
        }
        .padding(16)
        .surface(p, radius: 16)
    }

    private var sshForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                MicroLabel(title: "Сервер SSH")
                HStack(alignment: .top, spacing: 12) {
                    field("Имя сервера", "Франкфурт", text: $model.name, id: .name)
                    field("Имя пользователя", "root", text: $model.user, id: .user).frame(maxWidth: 175)
                }
                if model.session.screenShareMode && model.original != nil {
                    LabeledContent("Адрес сервера", value: PrivacyRedactor.displayEndpoint(model.host, hidden: true))
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        field("IP-адрес или имя хоста", "vps.example.com", text: $model.host, id: .host)
                        field("SSH-порт", "22", text: $model.port, id: .port).frame(width: 112)
                    }
                }
            }
            .padding(16)
            .surface(p, radius: 16)

            authCard
            optionalLocaleCard(isSSH: true)
        }
    }

    private var servicesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                MicroLabel(title: "Приложения")
                Spacer()
                Text("Можно выбрать несколько").font(.system(size: 12)).foregroundStyle(p.dim)
            }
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
        }
        .padding(16)
        .surface(p, radius: 16)
    }

    private var authCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            MicroLabel(title: "Аутентификация SSH")
            if model.original != nil {
                Toggle("Заново настроить SSH и Tinyproxy", isOn: $model.reprovision)
                    .help("Нужно для смены способа входа или создания нового ключа туннеля")
            }
            if model.original == nil || model.reprovision || connectionChanged {
                LiquidSegmentedPicker(
                    options: Setup.Method.allCases,
                    selection: $model.method,
                    title: \.rawValue
                )
                if model.method == .password {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Пароль SSH").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                        GlassSecureInput(placeholder: "Пароль", text: $model.password)
                            .accessibilityIdentifier("ssh-password")
                        fieldError(.password)
                    }
                } else {
                    HStack(alignment: .bottom, spacing: 8) {
                        field("Файл закрытого ключа", "~/.ssh/id_ed25519", text: $model.key, id: .key)
                        Button("Выбрать…", action: chooseKey)
                            .buttonStyle(ActionStyle())
                    }
                }
                if model.user != "root" {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Пароль sudo · необязательно").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim)
                        GlassSecureInput(
                            placeholder: model.method == .password ? "По умолчанию используется пароль SSH" : "Оставьте пустым для sudo без пароля",
                            text: $model.sudo
                        )
                        fieldError(.sudo)
                    }
                }
            }
        }
        .padding(16)
        .surface(p, radius: 16)
    }

    private func optionalLocaleCard(isSSH: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.82)) {
                    showLocaleSection.toggle()
                }
            } label: {
                HStack {
                    MicroLabel(title: "Исходящий IP и регион сервера · необязательно")
                    Spacer()
                    Image(systemName: showLocaleSection ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(p.dim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showLocaleSection {
                if !(model.session.screenShareMode && model.original != nil) {
                    field(
                        "Ожидаемый исходящий IP · необязательно",
                        isSSH ? "Если не знаете, подтвердите IP после проверки" : "Определится автоматически при проверке",
                        text: $model.egress,
                        id: .egress
                    )
                }
                if model.original != nil {
                    HStack {
                        Spacer()
                        Button("Определить регион с сервера") { model.detectLocaleFromServer() }
                            .buttonStyle(CompactActionStyle(tint: p.blue))
                            .disabled(model.waiting || model.session.activity != nil || model.session.demo)
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    field("Страна", "NL", text: $model.countryCode, id: .countryCode).frame(width: 96)
                    field("Часовой пояс (TZ)", "Europe/Amsterdam", text: $model.timezone, id: .timezone)
                }
                HStack(alignment: .top, spacing: 12) {
                    field("Язык (BCP-47)", "en-US", text: $model.language, id: .language)
                    field("Локаль (POSIX)", "en_US.UTF-8", text: $model.posixLocale, id: .posixLocale)
                }
                Text("Если оставить пустым, RelayDesk автоматически определит страну, часовой пояс и локаль по исходящему IP сервера.")
                    .font(.caption)
                    .foregroundStyle(p.dim)
            }
        }
        .padding(16)
        .surface(p, radius: 16)
    }

    private var connectionChanged: Bool {
        guard let original = model.original else { return true }
        return InputRules.normalizedHost(model.host) != original.host || model.user != original.username || Int(model.port) != original.sshPort
    }

    private func field(_ label: String, _ hint: String, text: Binding<String>, id: Setup.Field) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(p.dim)
            TextField(hint, text: text)
                .accessibilityLabel(label)
                .focused($focus, equals: id)
                .accessibilityIdentifier("server-\(id)")
            fieldError(id)
        }
    }

    @ViewBuilder private func fieldError(_ field: Setup.Field) -> some View {
        if let text = model.fieldErrors[field] {
            Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(p.red)
        }
    }

    private func trust(_ key: HostKey) -> some View {
        card("Сверьте отпечаток SSH", "lock.shield",
             "Сверьте отпечаток SHA256 с данными в панели хостинга или консоли VPS. Продолжайте, только если они совпадают.") {
            let endpointLabel = model.session.screenShareMode
                ? PrivacyRedactor.displayEndpoint(model.host, hidden: true)
                : "\(model.host):\(model.port)"
            Text(endpointLabel).font(.system(size: 12, design: .monospaced)).foregroundStyle(p.dim)
            Text(key.fingerprint).font(.system(size: 12, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
        }
    }

    private var existing: some View {
        card("Tinyproxy уже установлен", "server.rack",
             "Можно использовать работающий прокси на 127.0.0.1:8888 или сохранить копию конфигурации и заменить её. При замене Tinyproxy перезапустится.") {
            Button("Сохранить копию и заменить конфигурацию…") { showReplacePrompt = true }
                .buttonStyle(ActionStyle())
                .foregroundStyle(p.amber)
                .confirmationDialog("Заменить конфигурацию Tinyproxy на VPS?", isPresented: $showReplacePrompt) {
                    Button("Сохранить копию и заменить", role: .destructive) { model.continueWithExisting(replace: true) }
                } message: { Text("У клиентов, которые используют старую конфигурацию, может пропасть доступ.") }
        }
    }

    private func egress(_ profile: Profile) -> some View {
        card("Подтвердите исходящий IP", "arrow.triangle.branch",
             "Исходящий IP отличается от SSH-адреса. Подтвердите, если ожидаете такой маршрут.") {
            LabeledContent("Адрес SSH", value: PrivacyRedactor.displayEndpoint(profile.endpoint, hidden: model.session.screenShareMode))
            LabeledContent("Проверенный исходящий IP", value: PrivacyRedactor.displayIP(profile.egressIP, hidden: model.session.screenShareMode))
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
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).surface(p, radius: 18)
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
                    Text(stages[i].rawValue).font(.system(size: 12.5, weight: i == index ? .semibold : .regular))
                }.foregroundStyle(i < index || model.complete ? p.green : i == index ? p.ink : p.quiet)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).surface(p, radius: 16)
    }

    private var footerBar: some View {
        HStack {
            Button(model.complete ? "Готово" : model.waiting ? "Отмена" : model.editable ? "Отмена" : "Назад") {
                if model.complete || model.editable { close() } else { model.goBack(); focus = .name }
            }
            .buttonStyle(ActionStyle())
            .disabled(model.waiting)
            .keyboardShortcut(.cancelAction)

            Spacer()

            if !model.complete {
                Button(primaryTitle) {
                    focus = nil
                    if model.hostKey != nil { model.trust() }
                    else if model.existing != nil { model.continueWithExisting(replace: false) }
                    else if model.pendingEgress != nil { model.acceptEgress() }
                    else { model.submit() }
                }
                .buttonStyle(PrimaryGlassButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(model.waiting || model.session.activity != nil)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(p.line).frame(height: 1)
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
