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
    var body: some View {
        Canvas { context, size in
            guard samples.count > 1, let low = samples.min(), let high = samples.max() else { return }
            let height = CGFloat(max(12, high - low))
            let midpoint = CGFloat(high + low) / 2
            var path = Path()
            for (i, sample) in samples.enumerated() {
                let x = CGFloat(i) / CGFloat(samples.count - 1) * size.width
                let y = size.height * (0.5 - (CGFloat(sample) - midpoint) / height * 0.8)
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            let color = Color(hex: 0x14AF80)
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.addLine(to: CGPoint(x: 0, y: size.height))
            context.fill(path, with: .linearGradient(Gradient(colors: [color.opacity(0.2), .clear]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        }.frame(width: 64, height: 21)
        .help("Время отклика прокси за последние \(samples.count) проверок")
        .accessibilityHidden(true)
    }
}

struct RouteGlobe: View, Equatable {
    let dark: Bool
    var body: some View {
        Canvas { ctx, size in
            let r = size.height * 1.37
            let center = CGPoint(x: size.width - 0.8 * r, y: r + size.height * 0.15)
            ctx.translateBy(x: center.x, y: center.y)
            let orb = Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
            let colors = dark ? [Color(hex: 0x5084CB), Color(hex: 0x183E73)] :
                                [Color(hex: 0xF8FBFF), Color(hex: 0x91BEFE)]
            ctx.fill(orb, with: .radialGradient(Gradient(colors: colors), center: CGPoint(x: -0.3*r, y: -r),
                                                startRadius: 0, endRadius: 1.45*r))
            ctx.stroke(orb, with: .color(.white.opacity(0.45)), lineWidth: 1)
            var texture = ctx
            texture.clip(to: orb)
            var dots = Path()
            for y in stride(from: -r + 2, to: size.height - center.y, by: 3.9) {
                let radius = sqrt(max(0, r*r - y*y))
                let count = max(1, Int(radius * .pi / 4))
                for i in 0..<count {
                    let lon = (CGFloat(i) / CGFloat(count) - 0.5) * .pi
                    let v = 100 + asin(y / r) * 61
                    let u = 51 + lon * 33
                    let point = CGPoint(x: u + sin(v * 0.62) * 1.3, y: v + sin(u * 0.75))
                    guard Self.land.contains(point) else { continue }
                    let d = 0.85 + 0.5*cos(lon)
                    dots.addEllipse(in: CGRect(x: radius*sin(lon)-d, y: y-d, width: 2*d, height: 2*d))
                }
            }
            texture.fill(dots, with: .color(Color(hex: dark ? 0x74AEFF : 0x387CE0).opacity(0.65)))
            var grid = Path()
            for i in -4...4 {
                let x = CGFloat(i) * r * 0.326
                grid.move(to: CGPoint(x: 0, y: -r))
                grid.addCurve(to: CGPoint(x: 0, y: r), control1: CGPoint(x: x, y: -r*0.67), control2: CGPoint(x: x, y: r*0.67))
            }
            for i in 1...4 {
                let y = -r + CGFloat(i)*r*0.18
                grid.addEllipse(in: CGRect(x: -r, y: y-18, width: r*2, height: 36))
            }
            texture.stroke(grid, with: .color(.white.opacity(dark ? 0.18 : 0.55)), lineWidth: 0.65)
            let nodes = [(-0.80,-0.49),(-0.37,-0.76),(0.33,-0.60),(0.70,-0.47),(-0.15,-0.36)]
                .map { CGPoint(x: r * $0.0, y: r * $0.1) }
            let blue = Color(hex: dark ? 0x8FC5FF : 0x337AF0)
            for (a,b,x,y) in [(0,1,-0.75,-1.01),(1,2,-0.017,-1.37),(2,3,0.67,-0.94),(2,4,0.05,-0.76),(1,4,-0.17,-0.70)] {
                var path = Path()
                path.move(to: nodes[a])
                path.addQuadCurve(to: nodes[b], control: CGPoint(x: r*x, y: r*y))
                ctx.stroke(path, with: .color(blue), lineWidth: 1.55)
            }
            for pt in nodes {
                let pin = Path(ellipseIn: CGRect(x: pt.x-4.5, y: pt.y-4.5, width: 9, height: 9))
                ctx.stroke(pin, with: .color(blue.opacity(0.17)), lineWidth: 9)
                ctx.fill(pin, with: .color(Color(hex: 0x2576EF)))
                ctx.stroke(pin, with: .color(.white), lineWidth: 2)
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0.03), .init(color: .black, location: 0.49)],
                             startPoint: .leading, endPoint: .trailing))
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    // Decorative silhouettes, independent of server locations.
    private static let land: CGPath = {
        let p = CGMutablePath()
        let regions: [[Int]] = [
            [8,16,13,7,28,8,31,16,24,20,20,30,16,31,10,23,5,22],
            [27,35,32,32,37,39,34,46,27,44],[33,27,37,22,38,25,36,29],[36,35,42,28,44,31,40,38,38,39],
            [40,26,44,20,49,14,54,13,55,18,51,24,51,29,47,30,46,26,45,21],
            [30,50,32,46,39,46,42,39,36,39,40,34,46,32,49,36,51,32,55,24,60,17,64,16,70,11,76,16,83,16,88,20,91,19,96,24,110,18,102,46,85,48,82,59,74,61,73,66,66,60,66,56,60,51,59,45,52,44,51,48,55,49,59,51,57,56,50,54,47,49,44,46,43,50,47,55,45,57,40,50,39,46,36,47,37,51,35,54,29,54],
            [29,59,34,56,40,56,42,58,48,57,56,60,61,67,70,70,65,75,58,78,57,86,53,89,50,99,39,98,37,87,33,80,25,79,21,73,23,65]
        ]
        for coords in regions {
            p.addLines(between: stride(from: 0, to: coords.count, by: 2).map { CGPoint(x: coords[$0], y: coords[$0+1]) })
            p.closeSubpath()
        }
        return p
    }()
}
