import MintzoCalls
import MintzoCore
import SwiftUI

/// The call log: who called, when, how it went; tap an entry to call back.
struct CallsView: View {
    let model: AppModel
    @State private var records: [CallRecord] = []
    @State private var failure: CallManager.StartFailure?
    @State private var confirmsClear = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(records) { record in
                    Button { callBack(record) } label: { row(record) }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { delete(record) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }
            .listStyle(.plain)
            .safeAreaInset(edge: .top, spacing: 0) { ConnectionBanner(model: model) }
            .navigationTitle("Calls")
            .toolbar {
                if model.isDemo {
                    ToolbarItem(placement: .topBarLeading) { DemoBadge() }
                }
                if !records.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear", role: .destructive) { confirmsClear = true }
                    }
                }
            }
            .overlay {
                if records.isEmpty {
                    ContentUnavailableView(
                        "No calls yet", systemImage: "phone",
                        description: Text(
                            model.calls == nil
                                ? "Voice and video calls are available once you sign in."
                                : "Start a call from a chat. Your calls will appear here."))
                }
            }
            .confirmationDialog("Clear the call history?", isPresented: $confirmsClear, titleVisibility: .visible) {
                Button("Clear history", role: .destructive) { clear() }
            }
            .callFailureAlert($failure)
        }
        .task(id: model.accountId) { await observe() }
    }

    // MARK: Rows

    private func row(_ record: CallRecord) -> some View {
        HStack(spacing: 12) {
            AvatarView(name: model.displayName(for: record.peerJid), seed: record.peerJid, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: model.displayName(for: record.peerJid))
                    .font(.body.weight(.medium))
                    .foregroundStyle(record.outcome.needsAttention ? Color.red : Color.primary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Image(systemName: icon(for: record))
                    Text(verbatim: summary(for: record))
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(verbatim: TimeLabel.listLabel(for: record.startedAt))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Image(systemName: record.media == .video ? "video" : "phone")
                .foregroundStyle(Color.accentColor)
        }
        .contentShape(Rectangle())
    }

    private func icon(for record: CallRecord) -> String {
        record.direction == .incoming ? "phone.arrow.down.left" : "phone.arrow.up.right"
    }

    private func summary(for record: CallRecord) -> String {
        let direction = record.direction == .incoming ? String(localized: "Incoming") : String(localized: "Outgoing")
        switch record.outcome {
        case .completed:
            guard let duration = record.duration else { return direction }
            return "\(direction) · \(CallRecord.formatDuration(duration))"
        case .missed: return String(localized: "Missed")
        case .declined: return String(localized: "Declined")
        case .cancelled: return String(localized: "Cancelled")
        case .unanswered: return String(localized: "No answer")
        case .failed: return String(localized: "Failed")
        case .answeredElsewhere: return String(localized: "Answered on another device")
        }
    }

    // MARK: Actions

    private func callBack(_ record: CallRecord) {
        guard let calls = model.calls else { return }
        Task { failure = await calls.startCall(to: record.peerJid, media: record.media) }
    }

    private func delete(_ record: CallRecord) {
        Task { try? await model.store.deleteCall(accountId: model.accountId, sid: record.sid) }
    }

    private func clear() {
        Task { try? await model.store.clearCalls(accountId: model.accountId) }
    }

    private func observe() async {
        do {
            for try await list in model.store.callsStream(accountId: model.accountId) {
                records = list
            }
        } catch {}
    }
}
