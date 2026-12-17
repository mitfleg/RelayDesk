import SwiftUI
import AppKit
import RelayCore

struct Palette {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }
    var base: Color { dark ? Color(hex: 0x141519) : Color(hex: 0xF5F6F9) }
    var panel: Color { dark ? Color(hex: 0x23252B) : .white }
    var well: Color { dark ? .white.opacity(0.075) : Color(hex: 0x17284E).opacity(0.055) }
    var line: Color { dark ? .white.opacity(0.105) : Color(hex: 0x182744).opacity(0.11) }
    var ink: Color { dark ? Color(hex: 0xF7F8FC) : Color(hex: 0x151720) }
    var dim: Color { dark ? Color(hex: 0xBEC1CD) : Color(hex: 0x515867) }
    var quiet: Color { dark ? Color(hex: 0xA4A9B8) : Color(hex: 0x626979) }
    var blue: Color { dark ? Color(hex: 0x72BAFF) : Color(hex: 0x0061CF) }
    var green: Color { dark ? Color(hex: 0x55DFAB) : Color(hex: 0x007653) }
    var amber: Color { dark ? Color(hex: 0xFFC26B) : Color(hex: 0x934906) }
    var red: Color { dark ? Color(hex: 0xFF8F89) : Color(hex: 0xBE2B24) }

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
        case .claude: return dark ? Color(hex: 0xF7B267) : Color(hex: 0xB45309)
        case .antigravity: return blue
        case .bb: return dark ? Color(hex: 0x5EEAD4) : Color(hex: 0x0F766E)
        }
    }
    static func menuColor(_ health: Health, appearance: NSAppearance?) -> NSColor {
        let dark = appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let p = Palette(dark ? .dark : .light)
        return NSColor(p.tone(health))
    }
}

struct VisualEffectBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var emphasized: Bool = true

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = emphasized
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
        nsView.isEmphasized = emphasized
    }
}

// Keep the reading area quiet. The color under the floating sidebar extends
// past its edge, so the system material can sample it even in a small window.
struct LiquidWindowBackdrop: View {
    let dark: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let p = Palette(dark ? .dark : .light)
        ZStack {
            if !opaque { VisualEffectBackdrop(material: .underWindowBackground) }
            p.base.opacity(opaque ? 1 : 0.965)
            if !opaque {
                RadialGradient(colors: [Color(hex: 0x588CFF).opacity(dark ? 0.33 : 0.26), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 460)
                RadialGradient(colors: [Color(hex: 0x8B6CF6).opacity(dark ? 0.20 : 0.18), .clear],
                               center: .bottomLeading, startRadius: 0, endRadius: 380)
                RadialGradient(colors: [Color(hex: 0x79BFFF).opacity(dark ? 0.09 : 0.15), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 405)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Native refraction belongs to the navigation and command layer. The base
/// tint also keeps the controls legible before the window joins the compositor.
private struct NavigationGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceTransparency) var opaque
    @Environment(\.colorSchemeContrast) var contrast

    func body(content: Content) -> some View {
        let p = Palette(scheme)
        let rim = p.dark ? Color.white.opacity(0.15) : Color.white.opacity(0.88)
        content.background {
            if opaque {
                shape.fill(p.panel)
            } else if #available(macOS 26, *) {
                shape.fill(p.panel.opacity(p.dark ? 0.34 : 0.46))
                    .glassEffect(.regular.interactive(interactive), in: shape)
            } else {
                shape.fill(.regularMaterial).overlay { shape.fill(p.panel.opacity(0.32)) }
            }
        }
        .overlay {
            shape.strokeBorder(contrast == .increased ? p.dim : rim, lineWidth: 0.65)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    func navigationGlass<S: InsettableShape>(_ shape: S, interactive: Bool = false) -> some View {
        modifier(NavigationGlass(shape: shape, interactive: interactive))
    }

    /// Keep a solid backing for data, including under increased contrast.
    func surface(_ pal: Palette, radius: CGFloat = 17) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            shape.fill(pal.panel)
                .shadow(color: .black.opacity(pal.dark ? 0.10 : 0.035), radius: 5, y: 2)
        }
        .overlay { shape.strokeBorder(pal.line, lineWidth: 0.6).allowsHitTesting(false) }
    }
}

struct LiquidSegmentedPicker<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var segments

    var body: some View {
        let p = Palette(scheme)
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Button { selection = option } label: {
                    Text(title(option))
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.90)
                        .foregroundStyle(selected ? p.ink : p.dim)
                        .padding(.horizontal, 5).frame(maxWidth: .infinity, minHeight: 29)
                        .background {
                            if selected {
                                Capsule().fill(p.dark ? Color(hex: 0x50535D) : .white)
                                    .shadow(color: .black.opacity(0.12), radius: 2.5, y: 1)
                                    .matchedGeometryEffect(id: "selection", in: segments)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(p.well, in: Capsule())
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.89), value: selection)
    }
}

private struct FieldSurface: ViewModifier {
    let focused: Bool
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let p = Palette(scheme)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content
            .padding(.horizontal, 11).frame(minHeight: 33)
            .background(p.well, in: shape)
            .overlay {
                shape.strokeBorder(focused ? p.blue : p.line, lineWidth: focused ? 1.65 : 0.6)
                    .allowsHitTesting(false)
            }
    }
}

struct GlassTextFieldStyle: TextFieldStyle {
    @FocusState private var focused: Bool

    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.textFieldStyle(.plain).focused($focused)
            .font(.system(size: 13))
            .modifier(FieldSurface(focused: focused))
    }
}

struct GlassSecureInput: View {
    let placeholder: String
    @Binding var text: String
    var allowReveal: Bool = true
    var monospaced: Bool = false
    @State private var revealed = false
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette(scheme)
        HStack(spacing: 8) {
            Group {
                if revealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textFieldStyle(.plain)
            .focused($isFocused)
            .font(monospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 13))
            .foregroundStyle(p.ink)

            if allowReveal {
                Button {
                    revealed.toggle()
                    DispatchQueue.main.async { isFocused = true }
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(p.dim)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(revealed ? "Скрыть значение" : "Показать значение")
            }
        }
        .modifier(FieldSurface(focused: isFocused))
    }
}

struct ProtectionBanner: View {
    let notice: ProtectionNotice
    let showSettings: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette(scheme)
        let tone = notice == .checking || notice == .off ? p.amber : p.red
        HStack(spacing: 9) {
            Image(systemName: notice == .checking ? "clock" : "exclamationmark.shield.fill")
                .font(.system(size: 15)).foregroundStyle(tone)
            Text(notice.title)
                .font(.system(size: 12.5, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let showSettings {
                Button(action: showSettings) {
                    HStack(spacing: 5) {
                        ViewThatFits(in: .horizontal) {
                            Text(notice.buttonTitle).fixedSize()
                            Text(notice == .off || notice == .needsProfile ? "Настроить" : "Подробнее")
                        }
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    }.frame(minHeight: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(tone)
                .font(.system(size: 12, weight: .semibold))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(tone.opacity(p.dark ? 0.11 : 0.08), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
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
        Text(title).font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tone)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(tone.opacity(0.11), in: Capsule())
    }
}

struct MicroLabel: View {
    var title: String
    var body: some View {
        Text(title).font(.system(size: 15, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

/// A shared hover and press treatment for icon buttons, links and small actions.
private struct PressFeedback<S: Shape>: ViewModifier {
    let pressed: Bool
    let shape: S
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func body(content: Content) -> some View {
        content.contentShape(shape)
            .overlay {
                shape.fill(Color.primary.opacity(pressed ? 0.13 : hovered && enabled ? 0.065 : 0))
                    .allowsHitTesting(false)
            }
            .opacity(enabled ? 1 : 0.46)
            .scaleEffect(pressed && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
            .onHover { hovered = $0 }
    }
}

struct ToolbarIconStyle: ButtonStyle {
    var size: CGFloat = 32
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .frame(width: size, height: size)
            .modifier(PressFeedback(pressed: configuration.isPressed, shape: Circle()))
    }
}

struct PrimaryGlassButtonStyle: ButtonStyle {
    var tint: Color = Color(hex: 0x0067DE)
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, 17).frame(minHeight: 34)
            .background(tint.gradient, in: Capsule())
            .overlay {
                Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 0.7).allowsHitTesting(false)
            }
            .modifier(PressFeedback(pressed: configuration.isPressed, shape: Capsule()))
    }
}

struct ActionStyle: ButtonStyle {
    var highlighted = false
    @Environment(\.colorScheme) var scheme
    func makeBody(configuration: Configuration) -> some View {
        let p = Palette(scheme)
        return configuration.label.font(.system(size: 12.5, weight: .medium))
            .lineLimit(1).foregroundStyle(highlighted ? p.blue : p.ink)
            .padding(.horizontal, 13).frame(minHeight: 31)
            .background(highlighted ? p.blue.opacity(0.115) : p.well, in: Capsule())
            .modifier(PressFeedback(pressed: configuration.isPressed, shape: Capsule()))
    }
}

struct CompactActionStyle: ButtonStyle {
    var tint: Color?
    @Environment(\.colorScheme) var scheme
    func makeBody(configuration: Configuration) -> some View {
        let p = Palette(scheme)
        return configuration.label.font(.system(size: 12, weight: .medium))
            .lineLimit(1).foregroundStyle(tint ?? p.ink)
            .padding(.horizontal, 11).frame(minHeight: 27)
            .background(tint?.opacity(0.11) ?? p.well, in: Capsule())
            .modifier(PressFeedback(pressed: configuration.isPressed, shape: Capsule()))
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
        Circle().fill(color).frame(width: size, height: size)
            .background { Circle().fill(color.opacity(0.13)).padding(-3) }
        .accessibilityHidden(true)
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
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let tint = selected ? accent.opacity(p.dark ? 0.14 : 0.08) : p.well
        Button(action: action) {
            HStack(spacing: 8) {
                ServiceIcon(service: service, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.title).font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(p.ink).lineLimit(1)
                    Text(service.subtitle).font(.system(size: 11)).monospacedDigit().foregroundStyle(p.dim)
                }
                Spacer(minLength: 1)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? accent : p.quiet)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint, in: shape)
            .overlay {
                shape.strokeBorder(selected ? accent.opacity(0.65) : p.line, lineWidth: selected ? 1.25 : 0.5)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityValue(selected ? "Выбрано" : "Не выбрано")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct BrandGlyph: View {
    var size: CGFloat = 30
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        Canvas { ctx, bounds in
            let w = bounds.width
            let h = bounds.height
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * w, y: (1.0 - y) * h)
            }

            var shield = Path()
            shield.move(to: pt(0.50, 0.84))
            shield.addCurve(to: pt(0.78, 0.74), control1: pt(0.59, 0.835), control2: pt(0.70, 0.785))
            shield.addCurve(to: pt(0.76, 0.45), control1: pt(0.805, 0.72), control2: pt(0.79, 0.58))
            shield.addCurve(to: pt(0.50, 0.17), control1: pt(0.72, 0.31), control2: pt(0.59, 0.21))
            shield.addCurve(to: pt(0.24, 0.45), control1: pt(0.41, 0.21), control2: pt(0.28, 0.31))
            shield.addCurve(to: pt(0.22, 0.74), control1: pt(0.21, 0.58), control2: pt(0.195, 0.72))
            shield.addCurve(to: pt(0.50, 0.84), control1: pt(0.30, 0.785), control2: pt(0.41, 0.835))
            shield.closeSubpath()

            ctx.fill(
                shield,
                with: .linearGradient(
                    Gradient(colors: [
                        Color.white.opacity(0.34),
                        Color(hex: 0x60B6FF).opacity(0.18),
                        Color(hex: 0x1E40AF).opacity(0.28)
                    ]),
                    startPoint: pt(0.30, 0.84),
                    endPoint: pt(0.70, 0.18)
                )
            )
            ctx.stroke(
                shield,
                with: .linearGradient(
                    Gradient(colors: [Color.white.opacity(0.92), Color(hex: 0x62C2FF).opacity(0.56)]),
                    startPoint: pt(0.35, 0.84),
                    endPoint: pt(0.65, 0.18)
                ),
                lineWidth: max(1.0, w * 0.036)
            )

            let origin = pt(0.50, 0.31)
            let hub = pt(0.50, 0.465)
            let leftDest = pt(0.35, 0.63)
            let midDest = pt(0.50, 0.695)
            let rightDest = pt(0.65, 0.63)
            let stroke = StrokeStyle(lineWidth: max(1.3, w * 0.056), lineCap: .round, lineJoin: .round)

            var leftB = Path()
            leftB.move(to: hub)
            leftB.addCurve(to: leftDest, control1: pt(0.50, 0.545), control2: pt(0.365, 0.55))
            ctx.stroke(leftB, with: .color(Color(hex: 0xFDBA74)), style: stroke)

            var rightB = Path()
            rightB.move(to: hub)
            rightB.addCurve(to: rightDest, control1: pt(0.50, 0.545), control2: pt(0.635, 0.55))
            ctx.stroke(rightB, with: .color(Color(hex: 0x6EE7B7)), style: stroke)

            var centerB = Path()
            centerB.move(to: origin)
            centerB.addLine(to: midDest)
            ctx.stroke(centerB, with: .color(Color(hex: 0xE0F2FE)), style: stroke)

            let r = max(1.5, w * 0.056)
            for (p, col) in [
                (origin, Color(hex: 0xBAE6FD)),
                (leftDest, Color(hex: 0xFDBA74)),
                (midDest, Color(hex: 0xBAE6FD)),
                (rightDest, Color(hex: 0x6EE7B7)),
                (hub, Color.white)
            ] {
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(col))
            }
        }
        .frame(width: size, height: size)
        .background(
            LinearGradient(
                colors: [Color(hex: 0x254AA0), Color(hex: 0x0E1D45)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.60), Color(hex: 0x60A5FA).opacity(0.28)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1.0
            )
        }
        .shadow(color: Color(hex: 0x143669).opacity(0.19), radius: 3, y: 2)
        .accessibilityHidden(true)
    }
}
