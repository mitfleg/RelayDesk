import SwiftUI
import AppKit
import RelayCore

struct Palette {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }
    var base: Color { dark ? Color(hex: 0x17191D) : Color(hex: 0xF4F5F7) }
    var panel: Color { dark ? Color(hex: 0x202328) : Color(hex: 0xFFFFFF) }
    var well: Color { dark ? Color(hex: 0x191C21) : Color(hex: 0xEBEEF3) }
    var line: Color { dark ? Color(hex: 0x363B44) : Color(hex: 0xD7DDE5) }
    var ink: Color { dark ? Color(hex: 0xF4F5F7) : Color(hex: 0x171B25) }
    var dim: Color { dark ? Color(hex: 0xADB7C6) : Color(hex: 0x495569) }
    var quiet: Color { dark ? Color(hex: 0x929EAE) : Color(hex: 0x5A6677) }
    var blue: Color { dark ? Color(hex: 0xA4BEEC) : Color(hex: 0x244D91) }
    var green: Color { dark ? Color(hex: 0x80DCB2) : Color(hex: 0x146147) }
    var amber: Color { dark ? Color(hex: 0xF3C281) : Color(hex: 0x8B4A11) }
    var red: Color { dark ? Color(hex: 0xF49994) : Color(hex: 0xA52D2D) }
    func tone(_ health: Health) -> Color {
        switch health {
        case .connected: return green
        case .reconnecting, .degraded: return amber
        case .disconnected: return red
        case .checking, .idle, .paused: return quiet
        }
    }
    func serviceTone(_ service: ProxyService) -> Color {
        switch service {
        case .claude: return dark ? Color(hex: 0xF0B27A) : Color(hex: 0xB45309)
        case .antigravity: return blue
        case .bb: return dark ? Color(hex: 0x6EE7B7) : Color(hex: 0x0F766E)
        }
    }
    static func menuColor(_ health: Health, appearance: NSAppearance?) -> NSColor {
        let dark = appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let p = Palette(dark ? .dark : .light)
        return NSColor(p.tone(health))
    }
}
struct ProtectionBanner: View {
    let notice: ProtectionNotice
    let showSettings: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        let tone = notice == .checking ? palette.amber : palette.red
        HStack(spacing: 9) {
            Label(notice.title, systemImage: "exclamationmark.shield.fill")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(tone)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let showSettings {
                Button(notice.buttonTitle, action: showSettings).buttonStyle(ActionStyle())
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(tone.opacity(0.1))
    }
}
extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}
extension Health {
    var icon: String {
        switch self {
        case .connected: return "checkmark.circle.fill"
        case .reconnecting: return "arrow.triangle.2.circlepath.circle.fill"
        case .degraded: return "exclamationmark.circle.fill"
        case .disconnected: return "xmark.circle.fill"
        case .checking, .idle: return "circle.dotted"
        case .paused: return "power.circle"
        }
    }
    var title: String {
        switch self {
        case .connected: return "Подключено"
        case .reconnecting: return "Переподключение"
        case .degraded: return "Сбой подключения"
        case .disconnected: return "Нет подключения"
        case .checking: return "Проверка"
        case .idle: return "Нет активного сервера"
        case .paused: return "Прокси выключен"
        }
    }
    var explanation: String {
        switch self {
        case .connected: return "Исходящий IP проверен через прокси."
        case .reconnecting: return "Ждём запуска SSH-туннеля."
        case .degraded: return "Проверка прокси или исходящего IP не прошла."
        case .disconnected: return "Этот Mac не может подключиться к VPS по SSH."
        case .checking: return "Проверяем локальный прокси и VPS."
        case .idle: return "Добавьте или выберите VPS для запуска прокси."
        case .paused: return "Нажмите «Включить прокси», чтобы восстановить подключение."
        }
    }
}

struct Tag: View {
    var title: String
    var tone: Color
    var body: some View {
        Text(title).font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(tone)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(tone.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
    }
}

struct MicroLabel: View {
    var title: String
    var body: some View { Text(title.uppercased()).font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1.1).foregroundStyle(.secondary) }
}

struct ActionStyle: ButtonStyle {
    var highlighted = false
    @Environment(\.colorScheme) var scheme
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        let p = Palette(scheme)
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(highlighted ? p.blue : p.ink)
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(highlighted ? p.blue.opacity(scheme == .dark ? 0.13 : 0.09) : p.panel,
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(highlighted ? p.blue.opacity(0.38) : p.line, lineWidth: 1) }
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

struct CompactActionStyle: ButtonStyle {
    var tint: Color?
    @Environment(\.colorScheme) var scheme
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        let p = Palette(scheme)
        let accent = tint ?? p.blue
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(tint != nil ? accent : p.ink)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(tint != nil ? accent.opacity(scheme == .dark ? 0.12 : 0.08) : p.well,
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(tint != nil ? accent.opacity(0.32) : p.line, lineWidth: 1)
            }
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

extension ProxyService {
    var symbol: String {
        switch self {
        case .claude: return "sparkles"
        case .antigravity: return "paperplane.fill"
        case .bb: return "terminal.fill"
        }
    }

    var subtitle: String {
        "Порт \(port)"
    }
}

struct StatusDot: View {
    let color: Color
    var size: CGFloat = 7
    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.22)).frame(width: size + 5, height: size + 5)
            Circle().fill(color).frame(width: size, height: size)
        }
        .accessibilityHidden(true)
    }
}

struct ServiceBadge: View {
    let service: ProxyService
    var active: Bool = true
    var statusColor: Color?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette(scheme)
        let accent = active ? p.serviceTone(service) : p.quiet
        HStack(spacing: 5) {
            Image(systemName: service.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(accent)
            Text(service.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? p.ink : p.dim)
            if let statusColor {
                StatusDot(color: statusColor, size: 5.5)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(accent.opacity(active ? (scheme == .dark ? 0.16 : 0.11) : 0.06),
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(accent.opacity(active ? 0.4 : 0.18), lineWidth: 1)
        }
    }
}

struct ServiceToggleCard: View {
    let service: ProxyService
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette(scheme)
        let accent = p.serviceTone(service)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: service.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(selected ? accent : p.quiet)
                    Spacer(minLength: 4)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(selected ? accent : p.line)
                }
                Text(service.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(p.ink)
                    .lineLimit(1)
                Text(service.subtitle)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(p.dim)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? accent.opacity(scheme == .dark ? 0.13 : 0.08) : p.panel,
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(selected ? accent.opacity(0.55) : p.line, lineWidth: selected ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityValue(selected ? "Выбрано" : "Не выбрано")
    }
}

extension View {
    func surface(_ pal: Palette, radius: CGFloat = 12) -> some View {
        self.background(pal.panel, in: RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(pal.line, lineWidth: 1).allowsHitTesting(false) }
    }
}

struct BrandGlyph: View {
    var size: CGFloat = 30
    var body: some View {
        Canvas { ctx, bounds in
            let c = bounds.width
            var track = Path()
            track.move(to: CGPoint(x: c * 0.25, y: c * 0.66))
            track.addLine(to: CGPoint(x: c * 0.40, y: c * 0.66))
            track.addLine(to: CGPoint(x: c * 0.59, y: c * 0.34))
            track.addLine(to: CGPoint(x: c * 0.75, y: c * 0.34))
            ctx.stroke(track, with: .color(Color(hex: 0xB7D0FF)), style: StrokeStyle(lineWidth: c * 0.05, lineCap: .round, lineJoin: .round))
            for center in [CGPoint(x: c * 0.25, y: c * 0.66), CGPoint(x: c * 0.75, y: c * 0.34)] {
                ctx.fill(Path(ellipseIn: CGRect(x: center.x - c * 0.085, y: center.y - c * 0.085, width: c * 0.17, height: c * 0.17)),
                         with: .color(Color(hex: 0xB7D0FF)))
            }
        }.frame(width: size, height: size)
            .background(Color(hex: 0x283A57), in: RoundedRectangle(cornerRadius: size * 0.26))
            .accessibilityHidden(true)
    }
}
