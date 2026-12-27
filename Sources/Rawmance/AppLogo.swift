import SwiftUI

/// The app's logo, drawn as vectors so it is crisp at any size. Also used to render the app icon
/// (scripts/make-icon.sh). A camera aperture: the left half is out of focus, the right half sharp,
/// with a sparkle for editing — "find the sharp ones, then make them beautiful".
struct AppLogo: View {
    var size: CGFloat = 256
    /// Draw the macOS icon tile (rounded square background). Off = just the lens.
    var tile = true

    var body: some View {
        ZStack {
            if tile {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.13, green: 0.16, blue: 0.33), Color(red: 0.05, green: 0.06, blue: 0.14)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                            .strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.02)],
                                                         startPoint: .top, endPoint: .bottom), lineWidth: size * 0.006)
                    )
                    .shadow(color: .black.opacity(0.35), radius: size * 0.02, y: size * 0.012)
            }
            lens(size * (tile ? 0.66 : 1))
            sparkle(size * (tile ? 0.2 : 0.3))
                .offset(x: size * (tile ? 0.255 : 0.36), y: -size * (tile ? 0.255 : 0.36))
        }
        .frame(width: size, height: size)
    }

    private func lens(_ d: CGFloat) -> some View {
        ZStack {
            // Outer ring (metal).
            Circle()
                .fill(AngularGradient(colors: [Color(white: 0.85), Color(white: 0.45), Color(white: 0.92), Color(white: 0.5), Color(white: 0.85)],
                                      center: .center))
            Circle().fill(Color(red: 0.03, green: 0.03, blue: 0.07)).padding(d * 0.045)

            // Left: the blurry half — soft colour blobs.
            ZStack {
                Circle().fill(Color(red: 1.0, green: 0.45, blue: 0.35)).frame(width: d * 0.42).offset(x: -d * 0.12, y: -d * 0.12)
                Circle().fill(Color(red: 0.25, green: 0.6, blue: 1.0)).frame(width: d * 0.38).offset(x: -d * 0.16, y: d * 0.14)
                Circle().fill(Color(red: 1.0, green: 0.8, blue: 0.3)).frame(width: d * 0.22).offset(x: -d * 0.02, y: d * 0.02)
            }
            .blur(radius: d * 0.07)
            .frame(width: d * 0.84, height: d * 0.84)
            .mask(HalfCircle(left: true).frame(width: d * 0.84, height: d * 0.84))

            // Right: the sharp half — crisp aperture blades.
            ZStack {
                Circle().fill(LinearGradient(colors: [Color(red: 0.3, green: 0.85, blue: 0.95), Color(red: 0.35, green: 0.35, blue: 0.95)],
                                             startPoint: .topTrailing, endPoint: .bottomLeading))
                ApertureBlades()
                    .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: d * 0.012, lineCap: .round, lineJoin: .round))
            }
            .frame(width: d * 0.84, height: d * 0.84)
            .mask(HalfCircle(left: false).frame(width: d * 0.84, height: d * 0.84))

            // The focus line between blurry and sharp.
            Rectangle().fill(Color.white).frame(width: d * 0.012, height: d * 0.84)
                .shadow(color: .white.opacity(0.8), radius: d * 0.02)
            // The aperture opening, across both halves.
            ApertureHexagon().fill(Color(red: 0.03, green: 0.03, blue: 0.07))
                .overlay(ApertureHexagon().stroke(Color.white.opacity(0.85), lineWidth: d * 0.01))
                .frame(width: d * 0.3, height: d * 0.3)
            // Glass highlight.
            Circle()
                .trim(from: 0.55, to: 0.72)
                .stroke(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: d * 0.025, lineCap: .round))
                .frame(width: d * 0.72, height: d * 0.72)
        }
        .frame(width: d, height: d)
    }

    private func sparkle(_ s: CGFloat) -> some View {
        Sparkle()
            .fill(LinearGradient(colors: [Color(red: 1.0, green: 0.93, blue: 0.6), Color(red: 1.0, green: 0.65, blue: 0.2)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: s, height: s)
            .shadow(color: Color(red: 1.0, green: 0.75, blue: 0.3).opacity(0.7), radius: s * 0.15)
    }
}

private struct HalfCircle: Shape {
    let left: Bool
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2,
                 startAngle: .degrees(left ? 90 : -90), endAngle: .degrees(left ? 270 : 90), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// Six blade edges running from the centre hexagon to the rim.
private struct ApertureBlades: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = rect.width / 2, inner = rect.width * 0.15
        for k in 0..<6 {
            let a = Double(k) * .pi / 3 - .pi / 2
            let start = CGPoint(x: c.x + inner * cos(a), y: c.y + inner * sin(a))
            let b = a + .pi / 2.1
            let end = CGPoint(x: start.x + r * 1.1 * cos(b), y: start.y + r * 1.1 * sin(b))
            p.move(to: start)
            p.addLine(to: end)
        }
        return p
    }
}

private struct ApertureHexagon: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY), r = rect.width / 2
        for k in 0..<6 {
            let a = Double(k) * .pi / 3 - .pi / 2
            let pt = CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
            if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// Four-pointed star.
private struct Sparkle: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY), r = rect.width / 2, w = rect.width * 0.11
        p.move(to: CGPoint(x: c.x, y: c.y - r))
        p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + w, y: c.y - w))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x + w, y: c.y + w))
        p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - w, y: c.y + w))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x - w, y: c.y - w))
        p.closeSubpath()
        return p
    }
}
