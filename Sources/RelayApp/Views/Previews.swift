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
            let view = Dashboard(model: session, show: { _ in }, addServer: {}, dismiss: {})
                .frame(width: 452, height: 576)
            try export(view.environment(\.colorScheme, scheme), to: directory.appendingPathComponent("dashboard-\(name).png"))
            try export(Workspace(model: session, page: .overview, setup: { _ in })
                .frame(width: 1040, height: 730).environment(\.colorScheme, scheme),
                to: directory.appendingPathComponent("overview-\(name).png"))
        }
        try export(Workspace(model: session, page: .overview, setup: { _ in })
            .frame(width: 850, height: 540).environment(\.colorScheme, .light),
            to: directory.appendingPathComponent("overview-small.png"))
        try export(Workspace(model: session, page: .overview, setup: { _ in })
            .modifier(ConfirmAction(model: session, prompt: .constant(.choose(.antigravity, false)),
                                    actions: RouteActions(navigate: { _ in }, addServer: {}, confirm: { _ in })))
            .frame(width: 1040, height: 730).environment(\.colorScheme, .light),
            to: directory.appendingPathComponent("select-server.png"))
        try export(Workspace(model: session, page: .servers, setup: { _ in })
            .frame(width: 1040, height: 730).environment(\.colorScheme, .dark),
            to: directory.appendingPathComponent("servers-dark.png"))
        try export(Workspace(model: session, page: .settings, setup: { _ in })
            .frame(width: 1040, height: 730).environment(\.colorScheme, .dark),
            to: directory.appendingPathComponent("settings-dark.png"))
        try export(SetupView(model: Setup(session: session), close: {})
            .frame(width: 610, height: 650).environment(\.colorScheme, .light),
            to: directory.appendingPathComponent("setup-light.png"))
        session.geminiSnapshot?.listener = false
        session.geminiSnapshot?.probe = Probe(proxyResponded: false, ip: nil, milliseconds: nil)
        session.geminiSnapshot?.health = .reconnecting
        for (page, file) in [(Page.route(.antigravity), "route"), (.overview, "recovery"),
                             (.journal(nil), "journal"), (.protection, "protection")] {
            try export(Workspace(model: session, page: page, setup: { _ in })
                .frame(width: 1040, height: 730).environment(\.colorScheme, .light),
                to: directory.appendingPathComponent("\(file)-light.png"))
        }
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
