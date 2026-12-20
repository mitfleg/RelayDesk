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
            let view = Dashboard(model: session, show: { _ in }, addServer: { _ in }, dismiss: {})
                .frame(width: 452, height: 576)
            try export(view.environment(\.colorScheme, scheme), to: directory.appendingPathComponent("dashboard-\(name).png"))
            try export(Workspace(model: session, page: .account, setup: { _, _ in })
                .frame(width: 1000, height: 680).environment(\.colorScheme, scheme),
                to: directory.appendingPathComponent("account-\(name).png"))
            try export(Workspace(model: session, page: .overview, setup: { _, _ in })
                .frame(width: 1040, height: 730).environment(\.colorScheme, scheme),
                to: directory.appendingPathComponent("overview-\(name).png"))
        }
        try export(Workspace(model: session, page: .overview, setup: { _, _ in })
            .frame(width: 850, height: 540).environment(\.colorScheme, .light),
            to: directory.appendingPathComponent("overview-small.png"))
        try export(Workspace(model: session, page: .overview, setup: { _, _ in })
            .modifier(ConfirmAction(model: session, prompt: .constant(.choose(.antigravity, false)),
                                    actions: RouteActions(navigate: { _ in }, addServer: { _ in }, confirm: { _ in })))
            .frame(width: 1040, height: 730).environment(\.colorScheme, .light),
            to: directory.appendingPathComponent("select-server.png"))
        try export(Workspace(model: session, page: .servers, setup: { _, _ in })
            .frame(width: 1040, height: 730).environment(\.colorScheme, .dark),
            to: directory.appendingPathComponent("servers-dark.png"))
        try export(Workspace(model: session, page: .settings, setup: { _, _ in })
            .frame(width: 1040, height: 730).environment(\.colorScheme, .dark),
            to: directory.appendingPathComponent("settings-dark.png"))
        try export(Workspace(model: session, page: .protection(.rules), setup: { _, _ in })
            .frame(width: 900, height: 795).environment(\.colorScheme, .dark),
            to: directory.appendingPathComponent("protection-dark.png"))
        try export(SetupView(model: Setup(session: session), close: {})
            .frame(width: 630, height: 690).environment(\.colorScheme, .light),
            to: directory.appendingPathComponent("setup-light.png"))
        let vlessSetup = Setup(session: session)
        vlessSetup.selectMode(.external)
        vlessSetup.upstreamURI = "vless://00000000-0000-4000-8000-000000000001@relay.example.org:443?encryption=none&type=xhttp&path=%2Fv1%2Fhealth&mode=stream-one&security=reality&sni=edge.example.org&fp=firefox&pbk=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&sid=0123456789abcdef#Test"
        vlessSetup.applyUpstreamURI()
        try export(SetupView(model: vlessSetup, close: {})
            .frame(width: 630, height: 760).environment(\.colorScheme, .dark),
            to: directory.appendingPathComponent("setup-vless-dark.png"))
        if let interface = UpstreamRunner.availableInterfaces().first {
            vlessSetup.upstreamURI = "vless://00000000-0000-4000-8000-000000000002@relay.example.org:10443?type=tcp&security=reality&flow=xtls-rprx-vision&sni=edge.example.org&fp=firefox&pbk=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&sid=0123456789abcdef#NL"
            vlessSetup.name = "Нидерланды"
            vlessSetup.applyUpstreamURI()
            vlessSetup.directInterface = interface
            try export(SetupView(model: vlessSetup, close: {})
                .frame(width: 590, height: 810).environment(\.colorScheme, .light),
                to: directory.appendingPathComponent("setup-vless-direct.png"))
        }
        for section in ProtectionSection.allCases where section != .rules {
            try export(Workspace(model: session, page: .protection(section), setup: { _, _ in })
                .frame(width: 860, height: 620).environment(\.colorScheme, .light),
                to: directory.appendingPathComponent("protection-\(section)-light.png"))
        }
        try export(Workspace(model: session, page: .route(.claude), setup: { _, _ in })
            .frame(width: 1060, height: 720).environment(\.colorScheme, .dark),
            to: directory.appendingPathComponent("route-dark.png"))
        let many = Session(demo: true)
        many.screenShareMode = true
        many.profiles.servers.append(Profile(id: "example", name: "Дополнительный сервер · Амстердам",
                                             host: "server.example.org", username: "relay", services: [.antigravity]))
        try export(Workspace(model: many, page: .servers, setup: { _, _ in })
            .frame(width: 860, height: 680).environment(\.colorScheme, .light),
            to: directory.appendingPathComponent("servers-private.png"))
        let fresh = Session(demo: true)
        fresh.profiles = Profiles()
        fresh.snapshot = nil
        fresh.geminiSnapshot = nil
        fresh.bbSnapshot = nil
        try export(Dashboard(model: fresh, show: { _ in }, addServer: { _ in }, dismiss: {})
            .frame(width: 452, height: 576).environment(\.colorScheme, .dark),
            to: directory.appendingPathComponent("dashboard-onboarding.png"))
        try export(Workspace(model: fresh, page: .overview, setup: { _, _ in })
            .frame(width: 860, height: 550).environment(\.colorScheme, .light),
            to: directory.appendingPathComponent("onboarding-light.png"))
        try export(Workspace(model: session, page: .overview, setup: { _, _ in })
            .frame(width: 1380, height: 880).environment(\.colorScheme, .dark),
            to: directory.appendingPathComponent("overview-wide.png"))
        session.geminiSnapshot?.listener = false
        session.geminiSnapshot?.probe = Probe(proxyResponded: false, ip: nil, milliseconds: nil)
        session.geminiSnapshot?.health = .reconnecting
        try export(Dashboard(model: session, show: { _ in }, addServer: { _ in }, dismiss: {})
            .frame(width: 452, height: 576).environment(\.colorScheme, .dark),
            to: directory.appendingPathComponent("dashboard-recovery.png"))
        for (page, file) in [(Page.route(.antigravity), "route"), (.overview, "recovery"),
                             (.journal(nil), "journal"), (.protection(.rules), "protection")] {
            try export(Workspace(model: session, page: page, setup: { _, _ in })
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
