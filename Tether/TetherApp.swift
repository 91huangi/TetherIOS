import SwiftUI

@main
struct TetherApp: App {
    @StateObject private var sessions = RelationshipSessions()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            TetherLaunchView()
                .environmentObject(sessions)
                .onChange(of: phase) { _, value in if value == .active { sessions.prune() } }
                .tint(TetherTheme.electricBlue)

        }
    }
}

private struct TetherLaunchView: View {
    @State private var isShowingSplash = true
    @State private var isAnimating = false

    var body: some View {
        ZStack {
            RootView()
                .opacity(isShowingSplash ? 0 : 1)

            if isShowingSplash {
                splashView
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .task {
            guard isShowingSplash else { return }

            withAnimation(.easeOut(duration: 0.55)) {
                isAnimating = true
            }

            try? await Task.sleep(nanoseconds: 1_260_000_000)

            withAnimation(.easeInOut(duration: 0.35)) {
                isShowingSplash = false
            }
        }
    }

    private var splashView: some View {
        ZStack {
            TetherTheme.darkBrandGradient
            .ignoresSafeArea()

            VStack(spacing: 18) {
                Image("TetherLogoExact")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 128, height: 128)
                    .scaleEffect(isAnimating ? 1 : 0.88)
                    .shadow(color: TetherTheme.cyan.opacity(0.35), radius: 28, x: 0, y: 14)
                
                VStack(spacing: 6) {
                    Text("Tether")
                        .font(.largeTitle.bold())
                        .foregroundStyle(.white)
                    Text("Control who you trust")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                }
                .opacity(isAnimating ? 1 : 0)
                .offset(y: isAnimating ? 0 : 8)
            }
        }
    }
}
