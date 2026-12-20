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

/// Thin strip shown above the conversation list while the account isn't connected.
struct ConnectionBanner: View {
    let model: AppModel

    var body: some View {
        if let content {
            HStack(spacing: 10) {
                if content.isWorking {
                    ProgressView()
                } else {
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
                }
                Text(verbatim: content.text)
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if content.canRetry {
                    Button("Retry") { model.session?.retryNow() }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .combine)
        }
    }

    private struct Content {
        let text: String
        let isWorking: Bool
        let canRetry: Bool
    }

    /// Whether the banner has anything to say for this status.
    static func isShown(for status: ConnectionStatus) -> Bool { content(for: status) != nil }

    private var content: Content? { Self.content(for: model.connectionStatus) }

    private static func content(for status: ConnectionStatus) -> Content? {
        switch status {
        case .connected, .offline:
            return nil
        case .connecting:
            return Content(text: status.label, isWorking: true, canRetry: false)
        case .waitingToRetry:
            return Content(text: status.label, isWorking: true, canRetry: true)
        case .failed(let failure):
            return Content(text: status.label, isWorking: false, canRetry: !failure.isPermanent)
        }
    }
}
