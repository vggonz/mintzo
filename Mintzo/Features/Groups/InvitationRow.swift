import MintzoCore
import SwiftUI

/// An invitation to a group, with the two ways to answer it.
struct InvitationRow: View {
    let invitation: RoomInvitation
    let isBusy: Bool
    let onAccept: () -> Void
    let onDecline: () -> Void

    private var title: String { JID(invitation.roomJid)?.local ?? invitation.roomJid }
    /// Where the group lives, so an invitation from a stranger's server is recognisable.
    private var domain: String? { JID(invitation.roomJid)?.domain }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(name: title, seed: invitation.roomJid, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).font(.headline)
                if let domain {
                    Text(verbatim: domain).font(.caption).foregroundStyle(.secondary)
                }
                if let inviter = invitation.inviter {
                    Text("Invited by \(inviter)").font(.subheadline).foregroundStyle(.secondary)
                }
                if let reason = invitation.reason, !reason.isEmpty {
                    Text(verbatim: reason).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button("Accept", action: onAccept)
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.brandFill)
                    Button("Decline", role: .destructive, action: onDecline)
                        .buttonStyle(.bordered)
                    if isBusy { ProgressView() }
                }
                .controlSize(.small)
                .disabled(isBusy)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
    }
}
