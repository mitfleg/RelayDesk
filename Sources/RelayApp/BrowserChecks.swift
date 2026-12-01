import AppKit
import RelayCore

@MainActor
protocol BrowserRouteService: AnyObject {
    var publicKey: Data { get }
    var token: String { get }
    var checked: [String: String] { get }
    var isRunning: Bool { get }
}

extension MihomoProcess: BrowserRouteService {}

@MainActor
struct BrowserWorkspace {
    struct Target {
        let url: URL
        let pid: pid_t?
    }

    var target: (_ bundle: String, _ manual: Bool) -> Target?
    var open: (_ url: URL, _ app: URL, _ activate: Bool) async throws -> (String?, pid_t)

    static let system = BrowserWorkspace(target: { bundle, manual in
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            .first { $0.isFinishedLaunching && !$0.isTerminated }
        if !manual {
            guard let app, !app.isHidden, hasBrowserWindow(pid: app.processIdentifier) else { return nil }
        }
        guard let url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        return Target(url: url, pid: app?.processIdentifier)
    }, open: { url, app, activate in
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        let recipient = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config)
        return (recipient.bundleIdentifier, recipient.processIdentifier)
    })

    private static func hasBrowserWindow(pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return windows?.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return (bounds["Width"] ?? 0) > 100 && (bounds["Height"] ?? 0) > 100
        } == true
    }
}
