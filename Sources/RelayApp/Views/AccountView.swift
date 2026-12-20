import SwiftUI
import AppKit
import RelayCore

@MainActor
struct AccountView: View {
    @ObservedObject var model: Session
    @ObservedObject var account: AccountConnection
    var servers: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var signOut = false
    @State private var copied = false
    private var p: Palette { Palette(scheme) }
    private var managed: [Profile] { model.profiles.servers.filter { $0.account != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 21) {
                HStack(spacing: 15) {
                    BrandGlyph(size: 55)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title).font(.system(size: 22, weight: .bold)).lineLimit(1)
                        Text(subtitle).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if account.busy { ProgressView().controlSize(.small) }
                }
                if let pair = account.pairing {
                    HStack(spacing: 10) {
                        ForEach(Array(pair.code.enumerated()), id: \.offset) { index, digit in
                            Text(String(digit)).font(.system(size: 28, weight: .semibold, design: .rounded))
                                .frame(width: 44, height: 55).background(p.well, in: RoundedRectangle(cornerRadius: 13))
                                .padding(.leading, index == 3 ? 9 : 0)
                        }
                    }.accessibilityElement(children: .ignore).accessibilityLabel(pair.code)
                    HStack {
                        Button {
                            let board = NSPasteboard.general
                            board.clearContents()
                            copied = board.setString(pair.code, forType: .string)
                            let count = board.changeCount
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 300) {
                                if board.changeCount == count { board.clearContents() }
                            }
                        } label: {
                            Label(copied ? "Скопировано" : "Скопировать код", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .frame(minWidth: 144)
                        }.buttonStyle(PrimaryGlassButtonStyle())
                        Button("Открыть кабинет") { account.openCabinet() }.buttonStyle(ActionStyle())
                        Button("Отмена") { account.disconnect() }.buttonStyle(ActionStyle()).disabled(account.busy)
                    }
                } else if account.device != nil {
                    HStack {
                        Button("Личный кабинет") { account.openCabinet() }.buttonStyle(PrimaryGlassButtonStyle())
                        Button { account.refresh() } label: { Label("Обновить", systemImage: "arrow.clockwise") }
                            .buttonStyle(ActionStyle()).disabled(account.busy)
                        Spacer()
                        Button("Выйти") { signOut = true }.buttonStyle(ActionStyle()).disabled(account.busy)
                    }
                } else {
                    Button { account.connect() } label: { Label("Войти через кабинет", systemImage: "person.crop.circle") }
                        .buttonStyle(PrimaryGlassButtonStyle()).disabled(model.demo || model.blocked || account.busy || model.activity != nil)
                }
                if let message = account.message {
                    Label(message, systemImage: "info.circle").foregroundStyle(p.amber).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(22).frame(maxWidth: .infinity, alignment: .leading).surface(p)

            if account.device != nil {
                if account.login != "owner" {
                    HStack {
                        Text("Мои подключения").font(.title3.weight(.semibold))
                        Spacer()
                        if !managed.isEmpty { Button("Назначить маршруты", action: servers).buttonStyle(ActionStyle()) }
                    }
                    if managed.isEmpty && account.message == nil {
                        Text(account.lastSync == nil ? "Получаем подписки…" : "Активных подключений пока нет. После подтверждения оплаты сервер появится здесь.")
                            .foregroundStyle(p.dim).frame(maxWidth: .infinity, alignment: .leading).padding(19).surface(p)
                    }
                    ForEach(managed) { profile in
                        HStack(spacing: 14) {
                            ServerFlag(server: profile).frame(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(profile.name).font(.headline)
                                if let binding = profile.account {
                                    Text("До \(binding.expires.formatted(date: .abbreviated, time: .shortened))")
                                        .foregroundStyle(p.dim)
                                }
                            }
                            Spacer()
                            let count = model.assigned.filter { model.profiles.activeID(for: $0) == profile.id }.count
                            Text(count == 0 ? "Не назначен" : "Маршрутов · \(count)").foregroundStyle(p.dim)
                        }.padding(18).surface(p)
                    }
                }
                if let stamp = account.lastSync {
                    Label("Синхронизация в \(stamp.formatted(date: .omitted, time: .shortened)) · Каждую минуту", systemImage: "arrow.triangle.2.circlepath")
                        .font(.callout).foregroundStyle(p.dim)
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    hint("macbook", "Подтвердите этот Mac", "Войдите в браузере и введите шесть цифр из приложения. Код действует пять минут.")
                    Divider()
                    hint("arrow.triangle.2.circlepath", "Автоматическая замена", "Если сервер изменится, RelayDesk проверит новый адрес и обновит маршруты подписки. Ваши собственные серверы сохранятся.")
                }.padding(21).surface(p)
            }
        }.foregroundStyle(p.ink)
        .alert("Выйти на этом Mac?", isPresented: $signOut) {
            Button("Выйти", role: .destructive) { account.disconnect() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Профили из кабинета будут удалены с этого Mac, а их маршруты отключатся. Подписки и собственные серверы сохранятся.")
        }
    }

    private var title: String {
        if account.pairing != nil { return "Введите код в кабинете" }
        if let login = account.login { return model.screenShareMode ? "Аккаунт RelayDesk" : login }
        return account.device == nil ? "Подключите RelayDesk" : "Аккаунт RelayDesk"
    }

    private var subtitle: String {
        if let device = account.device {
            return (account.login == "owner" ? "Владелец · Управление в кабинете" : "Этот Mac") + " · " + device.label
        }
        if account.pairing != nil { return "Не передавайте код другим людям. После подтверждения вернитесь в приложение." }
        return "Подписки Plus и Private появятся на Mac без ручного импорта ссылок."
    }

    private func hint(_ icon: String, _ heading: String, _ note: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).foregroundStyle(p.blue).frame(width: 28)
            VStack(alignment: .leading, spacing: 5) {
                Text(heading).font(.headline)
                Text(note).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
