import MintzoCalls
import MintzoCore
import SwiftUI
import UIKit

extension CallManager.StartFailure {
    var message: LocalizedStringKey {
        switch self {
        case .busy:
            "You're already in a call."
        case .notConnected:
            "Mintzo isn't connected to the server right now. Try again in a moment."
        case .unsupported(let media):
            switch media {
            case .audio:
                "This contact isn't available for voice calls right now. They need to be online with an app that supports calls."
            case .video:
                "This contact isn't available for video calls right now. They need to be online with an app that supports video calls."
            }
        case .microphoneDenied:
            "Mintzo needs the microphone to make calls. You can allow it in Settings."
        case .cameraDenied:
            "Mintzo needs the camera for video calls. You can allow it in Settings."
        case .failed:
            "The call couldn't be started."
        }
    }

    var needsSettings: Bool { self == .microphoneDenied || self == .cameraDenied }
}

extension View {
    /// Explains why a call couldn't be started and, for denied permissions, offers to open Settings.
    func callFailureAlert(_ failure: Binding<CallManager.StartFailure?>) -> some View {
        alert(
            Text("Can't start the call"),
            isPresented: Binding(get: { failure.wrappedValue != nil }, set: { if !$0 { failure.wrappedValue = nil } }),
            presenting: failure.wrappedValue
        ) { reason in
            if reason.needsSettings {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            Button("OK", role: .cancel) {}
        } message: { reason in
            Text(reason.message)
        }
    }
}
