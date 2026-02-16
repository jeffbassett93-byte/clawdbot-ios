import SwiftUI

@main
struct ClawdBotMobileApp: App {
    @StateObject private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .onAppear {
                    appState.bootstrap()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                appState.lockIfNeeded()
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Group {
            if appState.requiresLock && !appState.isUnlocked {
                LockView()
            } else {
                MainTabView()
            }
        }
        .task {
            await appState.authenticateIfNeeded(reason: "Unlock Auri")
        }
    }
}
