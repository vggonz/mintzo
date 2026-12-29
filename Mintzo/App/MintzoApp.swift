import SwiftUI

@main
struct MintzoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var launch = AppLaunch.shared

    var body: some Scene {
        WindowGroup {
            AppContentView(launch: launch)
        }
    }
}

private struct AppContentView: View {
    let launch: AppLaunch
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch launch.phase {
            case .launching:
                ProgressView()
            case .needsLogin:
                LoginView(launch: launch)
            case .ready(let model):
                RootView(model: model, launch: launch)
                    .environment(model.avatars)
            case .failed(let message):
                ContentUnavailableView(
                    "Couldn't start Mintzo", systemImage: "exclamationmark.triangle", description: Text(message))
            }
        }
        .task {
            DonationStore.shared.start()
            await launch.bootstrap()
            if ScreenshotMode.isActive, case .needsLogin = launch.phase { await launch.tryDemo() }
        }
        .onChange(of: scenePhase) { _, newPhase in launch.scenePhaseChanged(newPhase) }
        .onOpenURL { launch.open(url: $0) }
    }
}
