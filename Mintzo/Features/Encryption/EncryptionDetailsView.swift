import AVFoundation
import MintzoCore
import MintzoXMPP
import SwiftUI

/// Lists the devices that can read (or send) encrypted messages for an address, with their fingerprints,
/// and lets the user decide whom to trust. For our own address it also shows this device's key as a QR code.
struct EncryptionDetailsView: View {
    let model: AppModel
    let jid: String
    /// Fingerprints that came with an `xmpp:` link. They are compared with what the server publishes and only mark a
    /// device as verified when the user says so.
    var linkedKeys: [OMEMOFingerprint.ScannedKey] = []

    @State private var devices: [OMEMOIdentity] = []
    @State private var ownIdentity: OMEMOIdentity?
    @State private var isLoading = true
    @State private var showsScanner = false
    @State private var scanOutcome: LocalizedStringKey?
    @State private var cameraChecked = false
    @State private var pendingRemoval: OMEMOIdentity?
    @State private var removingId: String?

    private var isOwnAccount: Bool { jid == model.myJid }

    var body: some View {
        List {
            if model.session == nil {
                Text("Sign in with your account to see the encryption keys.")
                    .foregroundStyle(.secondary)
            } else {
                linkedKeysSection
                if isOwnAccount, let ownIdentity {
                    ownKeySection(ownIdentity)
                }
                devicesSection
                if !isOwnAccount {
                    Section {
                        Button {
                            showsScanner = true
                        } label: {
                            Label("Scan their code", systemImage: "qrcode.viewfinder")
                        }
                    } footer: {
                        Text("Ask your contact to open Settings › Encryption keys in their app and show you their code.")
                    }
                }
            }
        }
        .navigationTitle(isOwnAccount ? "Encryption keys" : "Encryption")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(isPresented: $showsScanner) { scannerSheet }
        .alert(
            "Verification",
            isPresented: Binding(get: { scanOutcome != nil }, set: { if !$0 { scanOutcome = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            if let scanOutcome { Text(scanOutcome) }
        }
        .confirmationDialog(
            removalTitle,
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible, presenting: pendingRemoval
        ) { device in
            Button(removal(of: device) == .forget ? forgetLabel : removeLabel, role: .destructive) {
                confirm(device)
            }
        } message: { device in
            if removal(of: device) == .forget {
                Text("Its keys are deleted from this phone. If the device comes back, it is added again.")
            } else {
                Text("Its keys are deleted from your account, so nobody encrypts messages for it any more.")
            }
        }
    }

    private var forgetLabel: LocalizedStringKey { "Forget device" }
    private var removeLabel: LocalizedStringKey { "Remove device" }

    private var removalTitle: LocalizedStringKey {
        if let device = pendingRemoval, removal(of: device) == .forget { return "Forget this device?" }
        return "Remove this device?"
    }

    @ViewBuilder
    private var linkedKeysSection: some View {
        if !linkedKeys.isEmpty {
            let check = FingerprintCheck.compare(scanned: linkedKeys, with: devices)
            Section {
                if isLoading && devices.isEmpty {
                    ProgressView()
                } else {
                    switch check.outcome {
                    case .matches:
                        Label("The fingerprints in the link match this contact.", systemImage: "checkmark.seal")
                        if !isVerified(check.matching) {
                            Button("Mark as verified") { verify(check.matching) }
                        }
                    case .mismatch:
                        Label(
                            "The fingerprint doesn't match. Someone may be impersonating this contact.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(.red)
                    case .unknownDevices:
                        Label("That device isn't known yet. Try again in a moment.", systemImage: "questionmark.circle")
                    }
                }
            } header: {
                Text("Fingerprints from the link")
            } footer: {
                Text("Mark a device as verified only if the link came from the contact or from a source you trust.")
            }
        }
    }

    private func isVerified(_ deviceIds: [Int32]) -> Bool {
        deviceIds.allSatisfy { id in devices.first { $0.deviceId == id }?.status.trust == .verified }
    }

    private func verify(_ deviceIds: [Int32]) {
        for id in deviceIds { model.session?.setOMEMOTrust(.verified, jid: jid, deviceId: id) }
        reloadStored()
    }

    private func ownKeySection(_ own: OMEMOIdentity) -> some View {
        Section {
            QRCodeView(text: OMEMOFingerprint.qrURI(jid: jid, deviceId: own.deviceId, publicKey: own.publicKey))
                .frame(maxWidth: 220)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            Text(verbatim: OMEMOFingerprint.grouped(own.fingerprint))
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
        } header: {
            Text("This device")
        } footer: {
            Text("A contact can scan this code to verify that messages really come from this device.")
        }
    }

    private var devicesSection: some View {
        Section {
            if isLoading && devices.isEmpty {
                ProgressView()
            } else if devices.isEmpty {
                Text(isOwnAccount ? "You have no other devices with encryption." : "No encryption keys known for this contact yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(devices) { device in
                DeviceRow(
                    identity: device, isRemoving: removingId == device.id,
                    removal: removal(of: device),
                    onChange: { trust in
                        model.session?.setOMEMOTrust(trust, jid: jid, deviceId: device.deviceId)
                        reloadStored()
                    },
                    onRemove: { pendingRemoval = device })
            }
        } header: {
            Text(isOwnAccount ? "Your other devices" : "Contact devices")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("Messages are only encrypted for devices you trust. New devices are trusted when first seen, unless you have verified one of that person's devices.")
                if isOwnAccount {
                    Text("Removing a device deletes its keys from your account. If you still use it, it adds itself again the next time it connects.")
                }
            }
        }
    }

    /// What the user can do to get rid of a device. Our own published devices are taken off the account; devices
    /// that are no longer published are only forgotten here. A published contact device cannot be removed by us.
    private func removal(of device: OMEMOIdentity) -> DeviceRemoval? {
        if !device.status.isActive { return .forget }
        return isOwnAccount ? .remove : nil
    }

    private func confirm(_ device: OMEMOIdentity) {
        switch removal(of: device) {
        case .remove:
            removingId = device.id
            Task {
                _ = await model.removeOwnOMEMODevice(deviceId: device.deviceId)
                removingId = nil
                reloadStored()
            }
        case .forget:
            model.forgetOMEMODevice(jid: jid, deviceId: device.deviceId)
            reloadStored()
        case nil:
            break
        }
    }

    @ViewBuilder
    private var scannerSheet: some View {
        NavigationStack {
            Group {
                if !cameraChecked {
                    ProgressView()
                } else if QRScannerView.isAvailable {
                    QRScannerView { text in handleScan(text) }
                        .ignoresSafeArea()
                } else {
                    ContentUnavailableView(
                        "Scanner unavailable", systemImage: "camera",
                        description: Text("Allow Mintzo to use the camera in the iOS Settings app."))
                }
            }
            .task {
                // VisionKit reports itself unavailable until the user has answered the camera prompt.
                if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .video)
                }
                cameraChecked = true
            }
            .navigationTitle("Scan code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showsScanner = false }
                }
            }
        }
    }

    private func load() async {
        ownIdentity = model.session?.ownOMEMOIdentity()
        reloadStored()
        devices = await fetch(refresh: true)
        isLoading = false
    }

    private func reloadStored() {
        Task { devices = await fetch(refresh: false) }
    }

    private func fetch(refresh: Bool) async -> [OMEMOIdentity] {
        let all = await model.session?.omemoIdentities(of: jid, refresh: refresh) ?? []
        return all.filter { !$0.isOwn }
    }

    private func handleScan(_ text: String) {
        showsScanner = false
        guard let scanned = OMEMOFingerprint.parse(uri: text), scanned.jid.lowercased() == jid.lowercased() else {
            scanOutcome = "That code doesn't belong to this contact."
            return
        }
        // Scanning the code in person is the verification: devices that match are marked at once.
        let check = FingerprintCheck.compare(scanned: scanned.keys, with: devices)
        for id in check.matching { model.session?.setOMEMOTrust(.verified, jid: jid, deviceId: id) }
        switch check.outcome {
        case .mismatch:
            scanOutcome = "The fingerprint doesn't match. Someone may be impersonating this contact."
        case .matches:
            scanOutcome = "Verified. This device is now marked as verified."
        case .unknownDevices:
            scanOutcome = "That device isn't known yet. Try again in a moment."
        }
        reloadStored()
    }
}

/// How a device can be got rid of: taken off our account, or just forgotten here once it is no longer published.
private enum DeviceRemoval: Equatable {
    case remove
    case forget
}

private struct DeviceRow: View {
    let identity: OMEMOIdentity
    let isRemoving: Bool
    let removal: DeviceRemoval?
    let onChange: (OMEMOTrust) -> Void
    let onRemove: () -> Void

    private var trust: OMEMOTrust { identity.status.trust }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label {
                    Text(label)
                } icon: {
                    Image(systemName: symbol)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
                Spacer()
                if isRemoving {
                    ProgressView()
                } else {
                    Menu {
                        if trust != .trusted { Button("Trust", systemImage: "lock.shield") { onChange(.trusted) } }
                        if trust != .verified { Button("Mark as verified", systemImage: "checkmark.seal") { onChange(.verified) } }
                        if trust != .compromised {
                            Button("Don't trust", systemImage: "xmark.octagon", role: .destructive) { onChange(.compromised) }
                        }
                        if let removal {
                            Divider()
                            Button(
                                removal == .forget ? forgetLabel : removeLabel, systemImage: "trash", role: .destructive,
                                action: onRemove)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(Text("Trust options"))
                }
            }
            if let resource = identity.lastResource, !resource.isEmpty {
                Label {
                    Text("Last used from \(resource)")
                } icon: {
                    Image(systemName: "iphone")
                }
                .font(.footnote)
            }
            Text(verbatim: OMEMOFingerprint.grouped(identity.fingerprint))
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
            VStack(alignment: .leading, spacing: 2) {
                if let lastSeen = identity.lastSeenAt {
                    Text("Last active \(lastSeen.formatted(date: .abbreviated, time: .shortened))")
                }
                if let firstSeen = identity.firstSeenAt {
                    Text("First seen \(firstSeen.formatted(date: .abbreviated, time: .omitted))")
                }
                HStack(spacing: 6) {
                    Text("Device \(identity.deviceId)")
                    if !identity.status.isActive { Text("No longer in use") }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var forgetLabel: LocalizedStringKey { "Forget device" }
    private var removeLabel: LocalizedStringKey { "Remove device" }

    private var label: LocalizedStringKey {
        switch trust {
        case .verified: "Verified"
        case .trusted: "Trusted"
        case .undecided: "Needs your decision"
        case .compromised: "Not trusted"
        }
    }

    private var symbol: String {
        switch trust {
        case .verified: "checkmark.seal.fill"
        case .trusted: "lock.shield"
        case .undecided: "questionmark.circle"
        case .compromised: "xmark.octagon"
        }
    }

    private var color: Color {
        switch trust {
        case .verified: .green
        case .trusted: .accentColor
        case .undecided: .orange
        case .compromised: .red
        }
    }
}
