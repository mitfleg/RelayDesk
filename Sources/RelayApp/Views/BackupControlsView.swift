import AppKit
import SwiftUI
import UniformTypeIdentifiers
import RelayCore

private final class BackupCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

@MainActor
struct BackupControlsView: View {
    private static let workerQueue = DispatchQueue(label: "app.relaydesk.backup.worker", qos: .utility)

    @ObservedObject var model: Session
    @State private var statusText: String?
    @State private var errorText: String?
    @State private var progress: BackupProgress?
    @State private var busy = false
    @State private var cancelFlag: BackupCancelFlag?
    @Environment(\.colorScheme) private var scheme
    private var p: Palette { Palette(scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Локальное сохранение инструкций, правил, скиллов, плагинов и настроек Claude Code, Codex CLI, Gemini / Antigravity, Agents и Cursor в ~/RelayDesk Backup без облака. Ключи и токены очищаются автоматически.")
                .font(.caption).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
            Toggle("Автоматически обновлять копию настроек и скиллов раз в сутки", isOn: $model.autoBackupEnabled)
                .disabled(model.demo || busy)
            Toggle("Включать недавние переписки в Markdown (за 30 дней, без сырых логов)", isOn: $model.backupIncludeConversations)
                .disabled(model.demo || busy)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { backupActions }.fixedSize()
                VStack(alignment: .leading, spacing: 8) { backupActions }
            }.buttonStyle(ActionStyle())

            if busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    if let progress {
                        Text("\(progress.section) · \(progress.item) · обработано: \(progress.processedFiles)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(p.blue)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("Сканируем каталоги ИИ…")
                            .font(.caption)
                            .foregroundStyle(p.blue)
                    }
                }
                .padding(.vertical, 3)
            }

            if let summary = model.lastBackupSummary {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Последняя копия: \(summary.finishedAt.formatted(date: .numeric, time: .shortened)) · обновлено: \(summary.filesCopied), без изменений: \(summary.filesSkipped), диалогов в MD: \(summary.transcriptsConverted)")
                        .font(.caption).foregroundStyle(p.green)
                    if !summary.sectionsBackedUp.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(summary.sectionsBackedUp, id: \.self) { section in
                                Tag(title: section, tone: p.blue)
                            }
                        }
                    }
                }
            }
            if let statusText {
                Text(statusText).font(.caption).foregroundStyle(p.green)
            }
            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(p.red)
            }
        }
    }

    @ViewBuilder private var backupActions: some View {
        Button(busy ? "Сохраняем…" : "Создать копию") {
            runBackup()
        }.disabled(busy || model.demo)
        if busy {
            Button("Остановить") {
                cancelFlag?.cancel()
            }
        }
        Button("Импорт чатов Claude / ChatGPT…") {
            importWebChats()
        }.disabled(busy || model.demo)
        Button("Открыть папку ↗") {
            let url = AIBackupManager.defaultDestination()
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            NSWorkspace.shared.open(url)
        }
    }

    private func runBackup() {
        let flag = BackupCancelFlag()
        cancelFlag = flag
        busy = true
        errorText = nil
        statusText = nil
        progress = nil

        let options: BackupOptions = model.backupIncludeConversations
            ? .appWithConversations
            : .configsAndSkillsOnly

        // Execute strictly at Utility QoS without @MainActor priority donation onto P-cores.
        let work = DispatchWorkItem(qos: .utility, flags: .enforceQoS) {
            let result = Result {
                try AIBackupManager.runBackup(
                    options: options,
                    shouldCancel: { flag.isCancelled },
                    onProgress: { update in
                        DispatchQueue.main.async {
                            self.progress = update
                        }
                    }
                )
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let summary):
                    model.recordBackupSummary(summary)
                    let sections = summary.sectionsBackedUp.isEmpty ? "" : " (\(summary.sectionsBackedUp.joined(separator: ", ")))"
                    statusText = "Копия готова\(sections): \(summary.filesCopied) обновлено, \(summary.filesSkipped) без изменений."
                case .failure(let error):
                    errorText = error.localizedDescription
                }
                progress = nil
                cancelFlag = nil
                busy = false
            }
        }
        Self.workerQueue.async(execute: work)
    }

    private func importWebChats() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .zip]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Импортировать"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        errorText = nil
        statusText = nil
        let work = DispatchWorkItem(qos: .utility, flags: .enforceQoS) {
            let result = Result {
                try AIBackupManager.importWebExport(from: url)
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let count):
                    statusText = "Импортировано диалогов в Markdown: \(count)."
                case .failure(let error):
                    errorText = error.localizedDescription
                }
                busy = false
            }
        }
        Self.workerQueue.async(execute: work)
    }
}
