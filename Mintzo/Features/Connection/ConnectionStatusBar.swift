import MintzoCore
import SwiftUI

extension ConnectionFailure {
    /// A sentence the user can act on.
    var userMessage: String {
        switch self {
        case .authenticationFailed:
            String(localized: "Wrong address or password.")
        case .serverNotFound:
            String(localized: "Server not found. Check the address and your internet connection.")
        case .timeout:
            String(localized: "Couldn't reach the server. Check the address and your network.")
        case .certificateRejected:
            String(localized: "The server's certificate isn't trusted.")
        case .connectionLost:
            String(localized: "The connection was lost.")
        case .streamError(let text):
            String(localized: "The server reported an error: \(text)")
        case .other(let text):
            String(localized: "Couldn't connect: \(text)")
        }
    }
}

extension ConnectionStatus {
    var label: String {
        switch self {
        case .connected: String(localized: "Connected")
        case .connecting: String(localized: "Connecting…")
        case .waitingToRetry: String(localized: "Reconnecting…")
        case .offline: String(localized: "Offline")
        case .failed(let failure): failure.userMessage
        }
    }

    var indicatorColor: Color {
        switch self {
        case .connected: .green
        case .connecting, .waitingToRetry: .orange
        case .offline: .gray
        case .failed: .red
        }
    }
}

extension View {
    /// Titles a root screen and shows the connection state in its navigation bar.
    ///
    /// The state lives in the bar (the title text plus one toolbar item) rather than in the content, because
    /// anything that comes and goes inside the content pushes the list and its search field around, which showed as a
    /// flicker each time the app reconnected after being suspended.
    func connectionStatusBar(model: AppModel, title: LocalizedStringResource) -> some View {
        modifier(ConnectionStatusBar(model: model, title: title))
    }
}

private struct ConnectionStatusBar: ViewModifier {
    let model: AppModel
    let title: LocalizedStringResource
    /// Connecting that lasts a moment is the normal resume from the background and is not worth announcing.
    @State private var isSlow = false
    @State private var showsDetails = false

    private static let patience: Duration = .milliseconds(1500)

    private var status: ConnectionStatus { model.connectionStatus }

    /// Nothing to report: connected, or deliberately offline.
    private var isQuiet: Bool { status.isConnected || status == .offline }

    private var isFailed: Bool {
        if case .failed = status { return true }
        return false
    }

    private var showsTrouble: Bool { !isQuiet && (isSlow || isFailed) }

    private var navigationTitle: String {
        guard showsTrouble else { return String(localized: title) }
        switch status {
        case .connecting: return String(localized: "Connecting…")
        case .waitingToRetry: return String(localized: "Reconnecting…")
        default: return String(localized: "Offline")
        }
    }

    func body(content: Content) -> some View {
        content
            .navigationTitle(navigationTitle)
            .toolbar {
                if showsTrouble {
                    ToolbarItem(placement: .topBarLeading) { indicator }
                }
            }
            .task(id: isQuiet) {
                guard !isQuiet else {
                    isSlow = false
                    return
                }
                try? await Task.sleep(for: Self.patience)
                guard !Task.isCancelled else { return }
                isSlow = true
            }
            .alert("Offline", isPresented: $showsDetails) {
                if case .failed(let failure) = status, !failure.isPermanent {
                    Button("Retry") { model.session?.retryNow() }
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: status.label)
            }
    }

    @ViewBuilder
    private var indicator: some View {
        switch status {
        case .connecting:
            ProgressView()
        case .waitingToRetry:
            Button { model.session?.retryNow() } label: { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel("Retry")
        default:
            Button { showsDetails = true } label: { Image(systemName: "wifi.exclamationmark") }
                .tint(.orange)
                .accessibilityLabel("Offline")
        }
    }
}
