import SwiftUI

/// Animated launch screen shown after the static system launch screen.
struct SplashView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var glow = false

    private let brandRed = Color(red: 0.86, green: 0.08, blue: 0.19)

    var body: some View {
        ZStack {
            Color("LaunchBackground")
                .ignoresSafeArea()

            Circle()
                .fill(brandRed.opacity(0.38))
                .frame(width: 420, height: 420)
                .blur(radius: 96)
                .scaleEffect(glow ? 1.18 : 0.82)
                .opacity(appeared ? 1 : 0)

            VStack(spacing: 18) {
                Image("LaunchLogo")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 132, height: 132)
                    .scaleEffect(appeared ? 1 : 0.70)
                    .opacity(appeared ? 1 : 0)
                    .shadow(color: brandRed.opacity(0.55), radius: 28, x: 0, y: 12)

                Text("哈弗助手")
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(.white)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 16)

                Text("HAVAL CONNECT")
                    .font(.system(size: 12, weight: .semibold))
                    .kerning(3.2)
                    .foregroundStyle(.white.opacity(0.55))
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 10)
            }
        }
        .onAppear {
            if reduceMotion {
                appeared = true
                glow = true
            } else {
                withAnimation(.spring(response: 0.75, dampingFraction: 0.72)) {
                    appeared = true
                }
                withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: true)) {
                    glow = true
                }
            }
        }
        .accessibilityHidden(true)
    }
}
