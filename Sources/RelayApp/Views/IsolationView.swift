import AppKit
import SwiftUI
import RelayCore

@MainActor
struct IsolationView: View {
    @ObservedObject var manager: IsolationManager
    let profiles: Profiles
    let demo: Bool
    @State private var copied = false
    @Environment(\.colorScheme) private var scheme
    private var p: Palette { Palette(scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Запуск ИИ-агентов в изолированном Linux без доступа к файлам Mac. Если папка проекта не выбрана, контейнер полностью отрезан от диска хоста.")
                .font(.caption).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Picker("Агент", selection: $manager.selectedAgent) {
                    ForEach(IsolatedAgentKind.allCases) { Text($0.title).tag($0) }
                }
                Picker("Маршрут", selection: $manager.selectedService) {
                    ForEach(ProxyService.displayOrder) { Text($0.title).tag($0) }
                }
                Picker("Среда", selection: $manager.selectedRuntime) {
                    ForEach(IsolationRuntime.allCases) { Text($0.title).tag($0) }
                }
            }

            HStack(spacing: 10) {
                if let dir = manager.workspaceURL {
                    Label(dir.lastPathComponent, systemImage: "folder.fill")
                        .font(.caption).lineLimit(1).help(dir.path)
                    Picker("Доступ", selection: $manager.workspaceMode) {
                        ForEach(WorkspaceMountMode.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden().frame(width: 145)
                    Button("Убрать") { manager.workspaceURL = nil }.buttonStyle(CompactActionStyle())
                } else {
                    Label("Доступ к папкам Mac отключён", systemImage: "lock.shield")
                        .font(.caption).foregroundStyle(p.green)
                }
                Spacer()
                Button("Выбрать папку проекта…") { pickWorkspace() }
                    .buttonStyle(CompactActionStyle()).disabled(demo)
            }

            Toggle("Интернет для контейнера (живой рубильник)", isOn: $manager.networkEnabled)
                .disabled(demo)
            Text(manager.networkEnabled ? "Сеть разрешена только через выбранный маршрут RelayDesk." :
                 "Режим «Без сети»: все текущие соединения контейнера мгновенно закрыты.")
                .font(.caption).foregroundStyle(manager.networkEnabled ? p.dim : p.amber)

            if let err = manager.error {
                Text(err).font(.caption).foregroundStyle(p.red)
            }

            HStack {
                Button(copied ? "Команда скопирована" : "Скопировать команду") {
                    guard let exe = Bundle.main.executablePath,
                          let cmd = manager.commandString(executable: exe, profiles: profiles) else { return }
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(cmd, forType: .string)
                }.disabled(demo || (manager.networkEnabled && manager.gatewayPort == nil))

                Button("Открыть в Терминале ↗") {
                    guard let exe = Bundle.main.executablePath else { return }
                    manager.launchInTerminal(executable: exe, profiles: profiles)
                }.disabled(demo || (manager.networkEnabled && manager.gatewayPort == nil))
            }.buttonStyle(ActionStyle())
        }
    }

    private func pickWorkspace() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Выбрать папку"
        if panel.runModal() == .OK, let url = panel.url {
            manager.selectWorkspace(url)
        }
    }
}
