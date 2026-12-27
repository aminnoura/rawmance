import SwiftUI
import RawmanceCore

/// Start-up screen: shown for a moment when the app opens (click to skip).
struct SplashView: View {
    @State private var appeared = false
    @State private var glow = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.27), Color(red: 0.03, green: 0.04, blue: 0.10)],
                           startPoint: .top, endPoint: .bottom)
            // Soft colour glows behind the logo.
            Circle().fill(Color(red: 1.0, green: 0.45, blue: 0.35).opacity(0.22)).frame(width: 420).blur(radius: 90)
                .offset(x: -170, y: -80)
            Circle().fill(Color(red: 0.25, green: 0.6, blue: 1.0).opacity(0.25)).frame(width: 460).blur(radius: 100)
                .offset(x: 180, y: 40)

            VStack(spacing: 22) {
                AppLogo(size: 176)
                    .scaleEffect(appeared ? 1 : 0.82)
                    .shadow(color: Color(red: 0.4, green: 0.6, blue: 1).opacity(glow ? 0.55 : 0.2), radius: glow ? 40 : 16)
                VStack(spacing: 8) {
                    Text("Rawmance")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("Find the sharp ones. Make them shine.")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.7))
                }
                HStack(spacing: 10) {
                    chip("star.fill", "Rate & sort")
                    chip("camera.metering.unknown", "Catch blurry shots")
                    chip("wand.and.stars", "Auto edit")
                    chip("paintpalette", "\(EditStyle.allCases.count) looks")
                }
                .padding(.top, 6)
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                    .padding(.top, 8)
                    .opacity(0.7)
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 14)
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.75)) { appeared = true }
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { glow = true }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Rawmance is starting")
    }

    private func chip(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon)
            .font(.callout.weight(.medium))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(.white.opacity(0.08)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
    }
}
