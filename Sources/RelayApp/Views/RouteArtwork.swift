import SwiftUI
import RelayCore

struct ServiceIcon: View {
    let service: ProxyService
    var size: CGFloat = 38

    var body: some View {
        Canvas { context, bounds in
            context.scaleBy(x: bounds.width / 44, y: bounds.height / 44)
            var path = Path()
            let round = StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round)
            switch service {
            case .antigravity:
                path.move(to: CGPoint(x: 6, y: 32))
                path.addCurve(to: CGPoint(x: 22, y: 11), control1: CGPoint(x: 15, y: 31), control2: CGPoint(x: 16, y: 11))
                path.addCurve(to: CGPoint(x: 38, y: 32), control1: CGPoint(x: 28, y: 11), control2: CGPoint(x: 29, y: 31))
                let gradient = Gradient(colors: [Color(hex: 0xF8AE22), Color(hex: 0xE94237),
                    Color(hex: 0x4184F5), Color(hex: 0x4F78F0), Color(hex: 0x16BC7A)])
                context.stroke(path, with: .linearGradient(gradient, startPoint: CGPoint(x: 6, y: 28),
                    endPoint: CGPoint(x: 38, y: 24)), style: StrokeStyle(lineWidth: 5.6, lineCap: .round))
            case .claude:
                context.translateBy(x: 22, y: 22)
                for angle in [0, 26, 52, 80, 109, 137, 166, 193, 221, 248, 281, 307, 331] {
                    var ray = context
                    ray.rotate(by: .degrees(Double(angle)))
                    ray.fill(Path(CGRect(x: -1.6, y: -16, width: 3.2, height: 17)), with: .color(.white))
                }
            case .bb:
                path.move(to: CGPoint(x: 11, y: 14))
                path.addLine(to: CGPoint(x: 19, y: 22))
                path.addLine(to: CGPoint(x: 11, y: 30))
                path.move(to: CGPoint(x: 23, y: 30))
                path.addLine(to: CGPoint(x: 33, y: 30))
                context.stroke(path, with: .color(.white), style: round)
            }
        }
        .frame(width: size, height: size)
        .background(fill, in: RoundedRectangle(cornerRadius: size * 0.26))
        .overlay(RoundedRectangle(cornerRadius: size * 0.26).strokeBorder(.black.opacity(0.09)))
        .shadow(color: .black.opacity(0.07), radius: 1.5, y: 1)
        .accessibilityHidden(true)
    }

    private var fill: LinearGradient {
        let colors: [Color]
        switch service {
        case .antigravity: colors = [.white, .white]
        case .claude: colors = [Color(hex: 0xEB9670), Color(hex: 0xCF6245)]
        case .bb: colors = [Color(hex: 0x359E9F), Color(hex: 0x136967)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct ServerFlag: View {
    let server: Profile?
    var body: some View {
        if let code = server?.locale?.countryCode?.uppercased(), InputRules.countryCode(code) {
            let pair = code.unicodeScalars.compactMap { UnicodeScalar($0.value + 127397) }
            Text(String(String.UnicodeScalarView(pair))).font(.system(size: 19)).accessibilityLabel(code)
        } else {
            Image(systemName: "server.rack").foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

struct ResponseGraph: View {
    let samples: [Int]
    private var summary: String {
        guard let low = samples.min(), let high = samples.max() else { return "Нет измерений" }
        return "Время отклика за последние \(samples.count) проверок от \(low) до \(high) мс"
    }
    var body: some View {
        Canvas { context, size in
            guard samples.count > 1, let low = samples.min(), let high = samples.max() else { return }
            let height = CGFloat(max(12, high - low))
            let midpoint = CGFloat(high + low) / 2
            var path = Path()
            var previous = CGPoint.zero
            let step = (size.width - 3) / CGFloat(samples.count - 1)
            for (i, sample) in samples.enumerated() {
                let x = 1 + CGFloat(i) * step
                let y = size.height * (0.5 - (CGFloat(sample) - midpoint) / height * 0.8)
                let point = CGPoint(x: x, y: y)
                if i == 0 { path.move(to: point) }
                else {
                    path.addCurve(to: point, control1: CGPoint(x: previous.x + step * 0.38, y: previous.y),
                                  control2: CGPoint(x: x - step * 0.38, y: y))
                }
                previous = point
            }
            let color = Color(hex: 0x14AF80)
            var area = path
            area.addLine(to: CGPoint(x: previous.x, y: size.height))
            area.addLine(to: CGPoint(x: 1, y: size.height))
            context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.22), color.opacity(0)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            context.fill(Path(ellipseIn: CGRect(x: previous.x - 1.8, y: previous.y - 1.8, width: 3.6, height: 3.6)),
                         with: .color(color))
        }.frame(width: 64, height: 21)
        .help(summary)
        .accessibilityLabel(summary)
    }
}

/// Three refracting curves. Draw at the actual window resolution and leave
/// the leading area quiet for the live route summary.
struct RouteArtwork: View, Equatable {
    let dark: Bool
    let compact: Bool
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.dark == rhs.dark && lhs.compact == rhs.compact && lhs.active == rhs.active
    }

    var body: some View {
        let base = Color(hex: dark ? 0x1B2B46 : 0xE0EEFF)
        ZStack {
            base
            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }
                context.scaleBy(x: size.width / 500, y: size.height / 180)
                Self.paint(&context, dark: dark)
            }
            .mask(LinearGradient(stops: [
                .init(color: .clear, location: active ? 0.24 : 0.40),
                .init(color: .black.opacity(0.14), location: compact || !active ? 0.63 : 0.52),
                .init(color: .black, location: compact ? 0.85 : 0.75)
            ], startPoint: .leading, endPoint: .trailing))
            .saturation(active ? 1 : 0.53)
            .opacity(active ? 1 : (compact ? 0.22 : 0.42))
            if active {
                GeometryReader { proxy in
                    let size = proxy.size
                    let diameter = min(size.height * (compact ? 0.68 : 0.79), size.width * 0.17)
                    let center = CGPoint(x: size.width * (compact ? 0.82 : 0.80), y: size.height * 0.50)
                    Canvas { ctx, _ in
                        Self.orb(&ctx, center: center, diameter: diameter, size: size, dark: dark)
                    }
                    .offset(y: hovered && !reduceMotion ? -3 : 0)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.42), value: hovered)
                }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: compact ? 20 : 24, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.17 : 0.9), .clear, .white.opacity(0.38)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        }
        .onHover { hovered = $0 }
        .accessibilityHidden(true)
    }

    private static func orb(_ ctx: inout GraphicsContext, center: CGPoint, diameter: CGFloat,
                            size: CGSize, dark: Bool) {
        guard diameter > 0 else { return }
        let r = diameter / 2
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: center.x + x * r, y: center.y + y * r)
        }
        func disc(_ center: CGPoint, _ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                    width: radius * 2, height: radius * 2))
        }
        let globe = disc(center, r)
        let navy = Color(hex: 0x071458)
        let ice = Color(hex: 0xBAFFFF)
        let rim = Gradient(colors: [.white, ice.opacity(0.32), .white.opacity(0.42), .white])
        let axis = GraphicsContext.Shading.linearGradient(rim, startPoint: pt(-0.6, -0.8), endPoint: pt(0.55, 0.82))
        // The far half of the orbit is occluded by the glass lens.
        var arc = Path()
        arc.move(to: pt(-1.56, 0.63))
        arc.addCurve(to: pt(1.56, -0.63), control1: pt(-1.85, -0.02), control2: pt(1.33, -1.38))
        ctx.stroke(arc, with: .color(.white.opacity(0.52)), lineWidth: 1)
        ctx.drawLayer { shadow in
            shadow.addFilter(.shadow(color: navy.opacity(0.45), radius: 12, x: 0, y: 7))
            shadow.fill(globe, with: .color(navy.opacity(0.8)))
        }
        var lens = ctx
        lens.clip(to: globe)
        lens.translateBy(x: center.x, y: center.y)
        lens.scaleBy(x: 1.32, y: 1.18)
        lens.translateBy(x: -center.x, y: -center.y + 0.22 * r)
        lens.scaleBy(x: size.width / 500, y: size.height / 180)
        paint(&lens, dark: dark)
        ctx.fill(globe, with: .linearGradient(Gradient(colors: [ice.opacity(0.14), .white.opacity(0.28), .clear]),
                                              startPoint: pt(0, -1), endPoint: pt(0.45, 0.42)))
        ctx.fill(globe, with: .radialGradient(Gradient(stops: [
            .init(color: .white.opacity(0.07), location: 0),
            .init(color: .clear, location: 0.58),
            .init(color: navy.opacity(0.24), location: 0.84),
            .init(color: ice.opacity(0.42), location: 0.966),
            .init(color: .white.opacity(0.76), location: 1)
        ]), center: center, startRadius: 0, endRadius: r))
        ctx.fill(globe, with: .radialGradient(Gradient(colors: [.white.opacity(0.98), .white.opacity(0.21), .clear]),
                                              center: pt(-0.43, -0.75), startRadius: 0, endRadius: r * 0.74))
        ctx.stroke(globe, with: axis, lineWidth: 1.1)
        var reflection = Path()
        reflection.addArc(center: center, radius: r * 0.92, startAngle: .degrees(215), endAngle: .degrees(282), clockwise: false)
        ctx.stroke(reflection, with: .linearGradient(Gradient(colors: [.clear, .white, .clear]),
                                                    startPoint: pt(-0.8, -0.6), endPoint: pt(0.20, -0.6)), lineWidth: 2)
        var near = Path()
        near.move(to: pt(-1.56, 0.63))
        near.addCurve(to: pt(1.56, -0.63), control1: pt(-1.31, 1.36), control2: pt(1.83, 0.04))
        ctx.stroke(near, with: .color(.white.opacity(0.85)), lineWidth: 1.3)
        for (x, y, scale) in [(-1.36, 0.80, 0.075), (0.59, 0.32, 0.095), (1.15, -0.81, 0.055)] {
            let point = pt(x, y)
            let bead = disc(point, r * scale)
            ctx.fill(disc(point, r * scale * 2.6), with: .radialGradient(Gradient(colors: [.white, .white.opacity(0)]),
                                                                       center: point, startRadius: 0, endRadius: r * scale * 2.6))
            ctx.fill(bead, with: .linearGradient(Gradient(colors: [.white, ice, Color(hex: 0x6192FF)]),
                                                startPoint: pt(x, y - scale), endPoint: pt(x, y + scale)))
            ctx.stroke(bead, with: .color(.white), lineWidth: 0.8)
        }
    }

    private static func paint(_ ctx: inout GraphicsContext, dark: Bool) {
        typealias Point = CGPoint
        let extent = Path(CGRect(x: 0, y: 0, width: 500, height: 180))
        let colors: [UInt32] = dark ? [0x181F50, 0x424DD7, 0x619BE9, 0x9DEDFF] :
                                     [0xAED0FF, 0x8CA2FF, 0x87DAFF, 0xD7F8FF]
        ctx.fill(extent, with: .linearGradient(Gradient(colors: colors.map { Color(hex: $0) }),
                                                startPoint: Point(x: 300, y: 165), endPoint: Point(x: 490, y: -18)))
        let violet = Color(hex: dark ? 0x9F79FC : 0xD0ACFF)
        ctx.fill(extent, with: .radialGradient(Gradient(colors: [violet, violet.opacity(0)]),
                                                center: Point(x: 315, y: -25), startRadius: 0, endRadius: 138))

        // A narrow white edge, then a band of reflected light on the inside of each fold.
        func fold(_ path: Path, _ colors: [UInt32], from start: Point, to end: Point, glow: Color) {
            var fill = path
            fill.addLine(to: Point(x: 530, y: 260))
            fill.addLine(to: Point(x: 0, y: 260))
            fill.closeSubpath()
            var inner = ctx
            inner.clip(to: fill)
            inner.fill(extent, with: .linearGradient(Gradient(colors: colors.map { Color(hex: $0) }),
                                                     startPoint: start, endPoint: end))
            inner.drawLayer { light in
                light.addFilter(.blur(radius: 8))
                light.stroke(path, with: .color(glow.opacity(0.82)), lineWidth: 22)
            }
            inner.stroke(path, with: .color(glow.opacity(0.20)), lineWidth: 7)
            ctx.stroke(path, with: .linearGradient(Gradient(colors: [.white.opacity(0.08), .white, .white.opacity(0.24), .white]),
                                                  startPoint: Point(x: 240, y: 0), endPoint: Point(x: 510, y: 0)),
                       lineWidth: 1.4)
        }

        var ridge = Path()
        ridge.move(to: Point(x: 0, y: 185))
        ridge.addCurve(to: Point(x: 310, y: 63), control1: Point(x: 191, y: 221), control2: Point(x: 211, y: 29))
        ridge.addCurve(to: Point(x: 530, y: -73), control1: Point(x: 425, y: 102), control2: Point(x: 388, y: 11))
        fold(ridge, [0x346AF6, 0x5240D5, 0x6783FF, 0x53DFEB], from: Point(x: 289, y: 88),
             to: Point(x: 443, y: 1), glow: Color(hex: 0xBAF8FF))

        var swell = Path()
        swell.move(to: Point(x: 0, y: 195))
        swell.addCurve(to: Point(x: 340, y: 102), control1: Point(x: 190, y: 135), control2: Point(x: 233, y: 218))
        swell.addCurve(to: Point(x: 530, y: 4), control1: Point(x: 420, y: 13), control2: Point(x: 474, y: 50))
        fold(swell, [0x75DCFF, 0x368BFB, 0x0F45D9, 0x191D95, 0xAA87FD], from: Point(x: 382, y: 48),
             to: Point(x: 492, y: 170), glow: Color(hex: 0x93FCFF))

        var lip = Path()
        lip.move(to: Point(x: 0, y: 215))
        lip.addCurve(to: Point(x: 342, y: 147), control1: Point(x: 217, y: 233), control2: Point(x: 208, y: 91))
        lip.addCurve(to: Point(x: 530, y: 72), control1: Point(x: 450, y: 192), control2: Point(x: 427, y: 87))
        fold(lip, [0x0B53D5, 0x6355E8, 0xB5A5FF, 0x68BFFC, 0x253DB6], from: Point(x: 264, y: 114),
             to: Point(x: 504, y: 187), glow: Color(hex: 0xEDDCFF))
    }
}
