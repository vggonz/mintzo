import SwiftUI
import UIKit

/// The switch for copying received photos and videos to the photo library. Turning it on asks iOS for permission to
/// add; if that is refused it goes back off and points to the iOS setting that allows it.
struct SavesMediaToggle: View {
    @Binding var isOn: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var allowed = PhotoLibrary.isAllowed
    @State private var refused = false

    var body: some View {
        Toggle("Save received photos and videos", isOn: $isOn)
            .onChange(of: isOn) { requestAccessIfNeeded() }
            .task(id: scenePhase) {
                allowed = PhotoLibrary.isAllowed
                if allowed { refused = false }
            }
        if refused || (isOn && !allowed) {
            Text("Allow Mintzo to add to Photos in Settings to save.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        }
    }

    private func requestAccessIfNeeded() {
        guard isOn, !allowed else { return }
        Task {
            allowed = await PhotoLibrary.requestAccess()
            if !allowed {
                refused = true
                isOn = false
            }
        }
    }
}
