import AVFoundation
import MintzoCore
import MintzoXMPP
import SwiftUI

/// Lists the devices that can read (or send) encrypted messages for an address, with their fingerprints,
/// and lets the user decide whom to trust. For our own address it also shows this device's key as a QR code.
struct EncryptionDetailsView: View {
    let model: AppModel
    let jid: String

    @State private var devices: [OMEMOIdentity] = []
    @State private var ownIdentity: OMEMOIdentity?
    @State private var isLoading = true
    @State private var showsScanner = false
    @State private var scanOutcome: LocalizedStringKey?
    @State private var cameraChecked = false

    private var isOwnAccount: Bool { jid == model.myJid }

    var body: some View {
        List {
            if model.session == nil {
                Text("Sign in with your account to see the encryption keys.")
                    .foregroundStyle(.secondary)
            } else {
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
                DeviceRow(identity: device) { trust in
                    model.session?.setOMEMOTrust(trust, jid: jid, deviceId: device.deviceId)
                    reloadStored()
                }
            }
        } header: {
            Text(isOwnAccount ? "Your other devices" : "Contact devices")
        } footer: {
            Text("Messages are only encrypted for devices you trust. New devices are trusted when first seen, unless you have verified one of that person's devices.")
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
        var verified = false
        var mismatch = false
        for key in scanned.keys {
            guard let device = devices.first(where: { $0.deviceId == key.deviceId }) else { continue }
            if device.fingerprint == key.fingerprint {
                model.session?.setOMEMOTrust(.verified, jid: jid, deviceId: key.deviceId)
                verified = true
            } else {
                mismatch = true
            }
        }
        if mismatch {
            scanOutcome = "The fingerprint doesn't match. Someone may be impersonating this contact."
        } else if verified {
            scanOutcome = "Verified. This device is now marked as verified."
        } else {
            scanOutcome = "That device isn't known yet. Try again in a moment."
        }
        reloadStored()
    }
}

private struct DeviceRow: View {
    let identity: OMEMOIdentity
    let onChange: (OMEMOTrust) -> Void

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
                Menu {
                    if trust != .trusted { Button("Trust", systemImage: "lock.shield") { onChange(.trusted) } }
                    if trust != .verified { Button("Mark as verified", systemImage: "checkmark.seal") { onChange(.verified) } }
                    if trust != .compromised {
                        Button("Don't trust", systemImage: "xmark.octagon", role: .destructive) { onChange(.compromised) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(Text("Trust options"))
            }
            Text(verbatim: OMEMOFingerprint.grouped(identity.fingerprint))
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
            HStack(spacing: 6) {
                Text("Device \(identity.deviceId)")
                if !identity.status.isActive { Text("No longer in use") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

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
