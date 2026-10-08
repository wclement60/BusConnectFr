import SwiftUI

struct SplashView: View {
    @ObservedObject private var auth = AuthStore.shared

    @State private var logoScale: CGFloat = 0.8
    @State private var logoOpacity: Double = 0

    @State private var taglineLine1Opacity: Double = 0
    @State private var taglineLine1Offset: CGFloat = 14
    @State private var taglineLine1Blur: CGFloat = 6

    @State private var taglineLine2Opacity: Double = 0
    @State private var taglineLine2Offset: CGFloat = 18
    @State private var taglineLine2Scale: CGFloat = 0.94

    @State private var barProgress: CGFloat = 0
    @State private var barOpacity: Double = 0

    @State private var screenOpacity: Double = 1

    var onFinished: () -> Void

    private let splashDuration: TimeInterval = 4.0
    private let fadeOutDuration: TimeInterval = 0.35

    private let logoGradient = LinearGradient(
        stops: [
            .init(color: Color(red: 1.0,   green: 0.4,   blue: 0.769), location: 0),
            .init(color: Color(red: 0.514, green: 0.62,  blue: 0.875), location: 0.48),
            .init(color: Color(red: 0.027, green: 0.839, blue: 0.984), location: 1)
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            VStack {
                Spacer()

                Image("busconnect-logo")
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 220)
                    .scaleEffect(logoScale)
                    .opacity(logoOpacity)

                VStack(spacing: 8) {
                    Text("Fait avec passion")
                        .font(.system(.callout, design: .rounded, weight: .semibold))
                        .foregroundStyle(.primary)
                        .opacity(taglineLine1Opacity)
                        .offset(y: taglineLine1Offset)
                        .blur(radius: taglineLine1Blur)

                    Text("pour les usagers.")
                        .font(.system(.title3, design: .rounded, weight: .bold))
                        .foregroundStyle(logoGradient)
                        .opacity(taglineLine2Opacity)
                        .offset(y: taglineLine2Offset)
                        .scaleEffect(taglineLine2Scale)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
                .padding(.top, 24)

                Spacer()
            }

            VStack(spacing: 0) {
                Spacer()

                Text("v. \(AppVersion.display)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 16)
                    .opacity(barOpacity)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color(.systemGray5))
                            .frame(height: 10)

                        Rectangle()
                            .fill(logoGradient)
                            .frame(width: geo.size.width * barProgress, height: 10)
                    }
                }
                .frame(height: 10)
                .opacity(barOpacity)
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .opacity(screenOpacity)
        .onAppear { runAnimation() }
    }

    private func runAnimation() {
        withAnimation(.spring(response: 0.6, dampingFraction: 0.72)) {
            logoScale = 1.0
            logoOpacity = 1
        }

        withAnimation(.spring(response: 0.55, dampingFraction: 0.82).delay(0.5)) {
            taglineLine1Opacity = 1
            taglineLine1Offset = 0
            taglineLine1Blur = 0
        }

        withAnimation(.spring(response: 0.62, dampingFraction: 0.76).delay(0.95)) {
            taglineLine2Opacity = 1
            taglineLine2Offset = 0
            taglineLine2Scale = 1.0
        }

        withAnimation(.easeIn(duration: 0.3).delay(0.6)) {
            barOpacity = 1
        }
        withAnimation(.easeInOut(duration: 3.0).delay(0.6)) {
            barProgress = 1.0
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + splashDuration) {
            withAnimation(.easeInOut(duration: fadeOutDuration)) {
                screenOpacity = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + fadeOutDuration) {
                onFinished()
            }
        }
    }
}
