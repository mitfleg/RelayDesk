import AppKit
import Sparkle
import SwiftUI

@MainActor
final class Updates: NSObject, ObservableObject, SPUStandardUserDriverDelegate, SPUUpdaterDelegate {
    static let shared = Updates()
    @Published private(set) var pending: String?
    @Published private(set) var automatic = false
    @Published private(set) var canCheck = false
    private var controller: SPUStandardUpdaterController?
    private var observer: NSKeyValueObservation?
    private weak var session: Session?

    func start(_ session: Session) {
        guard !session.demo, controller == nil,
              Bundle.main.bundleIdentifier == "app.relaydesk.mac",
              Bundle.main.bundleURL.pathExtension == "app" else { return }
        self.session = session
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        controller.startUpdater()
        automatic = controller.updater.automaticallyChecksForUpdates
        observer = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            Task { @MainActor in self?.canCheck = updater.canCheckForUpdates }
        }
    }

    var enabled: Bool { controller != nil }
    func configure(_ value: Bool) {
        guard let updater = controller?.updater else { return }
        updater.automaticallyChecksForUpdates = value
        automatic = updater.automaticallyChecksForUpdates
    }

    @objc func check() {
        guard let controller, controller.updater.canCheckForUpdates else { return }
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    // Menu-bar apps do not have a Dock icon for Sparkle's background reminders.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }
    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        let version = update.displayVersionString
        Task { @MainActor in pending = version }
    }
    nonisolated func standardUserDriverWillFinishUpdateSession() {
        Task { @MainActor in pending = nil }
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard session?.activity != nil else { return false }
        Task { @MainActor [weak self] in
            while self?.session?.activity != nil {
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
            }
            installHandler()
        }
        return true
    }
}

@MainActor
struct UpdateControls: View {
    @ObservedObject var updates = Updates.shared
    var body: some View {
        if updates.enabled {
            HStack(spacing: 10) {
                Toggle("Проверять обновления раз в сутки",
                       isOn: Binding(get: { updates.automatic }, set: { updates.configure($0) }))
                Spacer()
                Button("Проверить сейчас", action: updates.check)
                    .buttonStyle(ActionStyle()).disabled(!updates.canCheck)
            }
            Text("Перед установкой RelayDesk покажет изменения и попросит подтверждение.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

@MainActor
struct UpdateReminder: View {
    @ObservedObject var updates = Updates.shared
    var body: some View {
        if let version = updates.pending {
            Button { updates.check() } label: {
                HStack {
                    Label("Доступна версия " + version, systemImage: "arrow.down.circle.fill")
                    Spacer()
                    Text("Подробнее")
                }
            }.buttonStyle(ActionStyle(highlighted: true)).disabled(!updates.canCheck)
        }
    }
}
