import AppKit
import SwiftUI
import RelayCore

@MainActor
enum Previews {
    static func render(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = Session(demo: true)
        for scheme: ColorScheme in [.dark, .light] {
            let name = scheme == .dark ? "dark" : "light"
            let view = Dashboard(model: session, showServers: {}, showSettings: {}, addServer: {}, dismiss: {})
                .frame(width: 414, height: 520)
            try export(view.environment(\.colorScheme, scheme), to: directory.appendingPathComponent("dashboard-\(name).png"))
        }
        try export(Workspace(model: session, page: .constant(.servers), setup: { _ in })
            .frame(width: 720, height: 490).environment(\.colorScheme, .dark),
            to: directory.appendingPathComponent("servers-dark.png"))
        try export(SetupView(model: Setup(session: session), close: {})
            .frame(width: 605, height: 625).environment(\.colorScheme, .light),
            to: directory.appendingPathComponent("setup-light.png"))
    }

    private static func export<V: View>(_ view: V, to file: URL) throws {
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let bounds = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw RelayError("Не удалось создать превью интерфейса.")
        }
        host.cacheDisplay(in: bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw RelayError("Не удалось сохранить превью интерфейса.")
        }
        try png.write(to: file)
        window.close()
    }
}
