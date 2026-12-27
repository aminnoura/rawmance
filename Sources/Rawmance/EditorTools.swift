import SwiftUI
import AppKit
import RawmanceCore

// MARK: - Histogram

/// RGB + luminance histogram of a rendered preview, plus a clipping overlay
/// (red = blown highlights, blue = crushed shadows).
struct HistogramData: @unchecked Sendable {
    var red: [Double], green: [Double], blue: [Double], luma: [Double]
    var clipHigh: Double, clipLow: Double
    var clippingOverlay: CGImage?

    static let bins = 64

    static func compute(_ image: CGImage) -> HistogramData? {
        let w = min(image.width, 640)
        let h = max(1, Int(Double(w) * Double(image.height) / Double(max(image.width, 1))))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var r = [Double](repeating: 0, count: bins), g = r, b = r, l = r
        var over = [UInt8](repeating: 0, count: w * h * 4)
        var hi = 0, lo = 0
        for k in 0..<(w * h) {
            let i = k * 4
            let R = Int(px[i]), G = Int(px[i + 1]), B = Int(px[i + 2])
            r[R * bins / 256] += 1; g[G * bins / 256] += 1; b[B * bins / 256] += 1
            let L = (R * 54 + G * 183 + B * 19) >> 8
            l[min(L, 255) * bins / 256] += 1
            if R >= 254 || G >= 254 || B >= 254 {
                hi += 1; over[i] = 255; over[i + 1] = 30; over[i + 2] = 30; over[i + 3] = 255
            } else if R <= 2 && G <= 2 && B <= 2 {
                lo += 1; over[i] = 40; over[i + 1] = 110; over[i + 2] = 255; over[i + 3] = 255
            }
        }
        let peak = max(1, [r, g, b, l].flatMap { $0.dropFirst().dropLast() }.max() ?? 1)
        func norm(_ a: [Double]) -> [Double] { a.map { min(1, $0 / peak) } }
        var overlay: CGImage?
        if hi + lo > 0, let provider = CGDataProvider(data: Data(over) as CFData) {
            overlay = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        let n = Double(w * h)
        return HistogramData(red: norm(r), green: norm(g), blue: norm(b), luma: norm(l),
                             clipHigh: Double(hi) / n, clipLow: Double(lo) / n, clippingOverlay: overlay)
    }
}

struct HistogramView: View {
    let data: HistogramData

    var body: some View {
        Canvas { ctx, size in
            func path(_ v: [Double]) -> Path {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height))
                for (i, y) in v.enumerated() {
                    p.addLine(to: CGPoint(x: size.width * CGFloat(i) / CGFloat(v.count - 1), y: size.height * (1 - CGFloat(y))))
                }
                p.addLine(to: CGPoint(x: size.width, y: size.height))
                p.closeSubpath()
                return p
            }
            ctx.fill(path(data.luma), with: .color(.gray.opacity(0.45)))
            ctx.blendMode = .plusLighter
            ctx.fill(path(data.red), with: .color(.red.opacity(0.45)))
            ctx.fill(path(data.green), with: .color(.green.opacity(0.45)))
            ctx.fill(path(data.blue), with: .color(.blue.opacity(0.5)))
        }
        .background(Color.black.opacity(0.85))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(alignment: .topLeading) {
            if data.clipLow > 0.001 { Circle().fill(.blue).frame(width: 7, height: 7).padding(5).help("Shadows clipped") }
        }
        .overlay(alignment: .topTrailing) {
            if data.clipHigh > 0.001 { Circle().fill(.red).frame(width: 7, height: 7).padding(5).help("Highlights clipped") }
        }
    }
}

// MARK: - Tone curve editor

enum CurveChannel: String, CaseIterable, Identifiable {
    case rgb = "RGB", red = "Red", green = "Green", blue = "Blue"
    var id: String { rawValue }
    var keyPath: WritableKeyPath<EditRecipe, [Double]?> {
        switch self { case .rgb: \.curve; case .red: \.curveRed; case .green: \.curveGreen; case .blue: \.curveBlue }
    }
    var color: Color {
        switch self { case .rgb: .white; case .red: .red; case .green: .green; case .blue: .blue }
    }
}

/// 5-point curve (inputs fixed at 0, ¼, ½, ¾, 1): drag a point up or down. Double-click resets.
struct CurveEditor: View {
    @Binding var values: [Double]?
    let color: Color
    @State private var dragStart: [Double]?

    private var ys: [Double] { values ?? EditRecipe.identityCurve }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let curve = Curve(ys)
            ZStack {
                Path { p in
                    for k in 1...3 {
                        let x = w * CGFloat(k) / 4, y = h * CGFloat(k) / 4
                        p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: h))
                        p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y))
                    }
                    p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: w, y: 0))
                }
                .stroke(Color.white.opacity(0.12), lineWidth: 0.7)
                Path { p in
                    for i in 0...100 {
                        let x = Double(i) / 100
                        let pt = CGPoint(x: w * x, y: h * (1 - curve(x)))
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                }
                .stroke(color, lineWidth: 1.6)
                ForEach(0..<5, id: \.self) { k in
                    Circle().fill(color).frame(width: 11, height: 11)
                        .overlay(Circle().stroke(.black.opacity(0.5), lineWidth: 1))
                        .position(x: w * CGFloat(EditRecipe.identityCurve[k]), y: h * (1 - CGFloat(ys[k])))
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                if dragStart == nil { dragStart = ys }
                                var next = dragStart!
                                next[k] = min(max(next[k] - Double(v.translation.height / h), 0), 1)
                                values = next == EditRecipe.identityCurve ? nil : next
                            }
                            .onEnded { _ in dragStart = nil })
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .background(Color.black.opacity(0.85))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .onTapGesture(count: 2) { values = nil }
        .help("Drag the points up or down. Double-click to reset.")
    }
}

// MARK: - Hue slider

/// Slider over a rainbow track, for picking a hue (0…360).
struct HueSlider: View {
    let title: String
    @Binding var hue: Double

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Circle().fill(Color(hue: hue / 360, saturation: 0.8, brightness: 0.9)).frame(width: 10, height: 10)
                Text("\(Int(hue.rounded()))°").monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
            ZStack {
                LinearGradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 6).map { Color(hue: $0, saturation: 0.8, brightness: 0.9) },
                               startPoint: .leading, endPoint: .trailing)
                    .frame(height: 4).clipShape(Capsule())
                Slider(value: $hue, in: 0...360).controlSize(.small).tint(.clear)
            }
        }
    }
}
