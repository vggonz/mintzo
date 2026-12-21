import Foundation

/// Machine-readable reasons stored in `Message.sendError`; the UI maps them to text.
public enum SendErrorCode {
    public static let omemoUnavailable = "omemo.unavailable"
    public static let omemoNoKeys = "omemo.noKeys"
    public static let omemoUntrusted = "omemo.untrusted"
    public static let omemoFailed = "omemo.failed"
    /// The group is open to anyone or hides who its members are, so it cannot be encrypted.
    public static let omemoRoomUnsupported = "omemo.room.unsupported"
    /// No other member of the group has encryption keys.
    public static let omemoRoomNoKeys = "omemo.room.noKeys"
    /// The server has no file upload service.
    public static let uploadUnavailable = "upload.unavailable"
    /// The file is bigger than the server accepts.
    public static let uploadTooLarge = "upload.tooLarge"
    /// The file is no longer on this device.
    public static let uploadFileMissing = "upload.fileMissing"
    /// The upload service refused the file.
    public static let uploadRejected = "upload.rejected"
    /// The upload kept failing, for example for lack of a connection.
    public static let uploadFailed = "upload.failed"
}

/// Whether a contact can receive OMEMO messages.
public enum OMEMOPeerStatus: Sendable, Equatable {
    /// The contact published at least one device.
    case available
    /// The contact published no devices (or no device list at all).
    case unavailable
    /// The answer could not be obtained (offline, server error).
    case unknown
}

/// Whether a message to a conversation goes out encrypted. The app and the share extension must agree on this, so
/// it lives here.
public enum EncryptionPolicy {
    /// Whether the contact's server has to be asked before the choice can be made: the conversation is not already
    /// encrypted, the user has not switched encryption off for it, and encrypting by default is on.
    public static func needsPeerStatus(
        supportsOMEMO: Bool, omemoEnabled: Bool, omemoPinned: Bool, usesByDefault: Bool
    ) -> Bool {
        supportsOMEMO && !omemoEnabled && !omemoPinned && usesByDefault
    }

    /// `peer` is what asking the contact's server returned, `nil` when it was not asked. Unknown (offline, slow server)
    /// counts as encrypted: a message must not go out in the clear by accident.
    public static func shouldEncrypt(
        supportsOMEMO: Bool, omemoEnabled: Bool, omemoPinned: Bool, usesByDefault: Bool, peer: OMEMOPeerStatus?
    ) -> Bool {
        guard supportsOMEMO else { return false }
        if omemoEnabled { return true }
        guard !omemoPinned, let peer else { return false }
        return usesByDefault && peer != .unavailable
    }
}

/// How much we trust one OMEMO device key. Raw values match MartinOMEMO's `IdentityStatus`
/// (the trust value, plus one when the device is inactive).
public enum OMEMOTrust: Int, Sendable, Equatable {
    case compromised = -2
    case undecided = 0
    case trusted = 2
    case verified = 4
}

public struct OMEMOIdentityStatus: Sendable, Equatable {
    public var trust: OMEMOTrust
    /// An inactive device is no longer in its owner's device list.
    public var isActive: Bool

    public init(trust: OMEMOTrust, isActive: Bool = true) {
        self.trust = trust
        self.isActive = isActive
    }

    public init?(rawValue: Int) {
        let isActive = rawValue % 2 == 0
        guard let trust = OMEMOTrust(rawValue: isActive ? rawValue : rawValue - 1) else { return nil }
        self.init(trust: trust, isActive: isActive)
    }

    public var rawValue: Int { trust.rawValue + (isActive ? 0 : 1) }

    /// Only trusted or verified devices that are still published receive our messages.
    public var canReceiveMessages: Bool {
        isActive && (trust == .trusted || trust == .verified)
    }
}

public struct OMEMOIdentity: Sendable, Equatable, Identifiable {
    public var name: String
    public var deviceId: Int32
    /// Serialized public identity key (33 bytes, with the Curve25519 type prefix).
    public var publicKey: Data
    public var status: OMEMOIdentityStatus
    public var isOwn: Bool
    /// When we first learned about this key.
    public var firstSeenAt: Date?
    /// When the device last sent us a message we could read.
    public var lastSeenAt: Date?
    /// The resource it last wrote from, which usually names the client ("Client.x7Kq").
    public var lastResource: String?

    public var id: String { "\(name)/\(deviceId)" }
    public var fingerprint: String { OMEMOFingerprint.hex(publicKey) }

    public init(
        name: String, deviceId: Int32, publicKey: Data, status: OMEMOIdentityStatus, isOwn: Bool,
        firstSeenAt: Date? = nil, lastSeenAt: Date? = nil, lastResource: String? = nil
    ) {
        self.name = name
        self.deviceId = deviceId
        self.publicKey = publicKey
        self.status = status
        self.isOwn = isOwn
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.lastResource = lastResource
    }
}

/// Fingerprint formatting and the `xmpp:` URI exchanged in QR codes (the format common OMEMO clients use).
public enum OMEMOFingerprint {
    private static let keyTypePrefix: UInt8 = 0x05

    /// Lowercase hex of the identity key without the key-type prefix: the 64 characters people compare.
    public static func hex(_ publicKey: Data) -> String {
        var bytes = [UInt8](publicKey)
        if bytes.count == 33, bytes.first == keyTypePrefix { bytes.removeFirst() }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Eight-character groups, easier to read aloud and compare.
    public static func grouped(_ hex: String) -> String {
        stride(from: 0, to: hex.count, by: 8).map { offset -> String in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            let end = hex.index(start, offsetBy: 8, limitedBy: hex.endIndex) ?? hex.endIndex
            return String(hex[start..<end])
        }.joined(separator: " ")
    }

    public static func qrURI(jid: String, deviceId: Int32, publicKey: Data) -> String {
        var bytes = [UInt8](publicKey)
        if bytes.count == 32 { bytes.insert(keyTypePrefix, at: 0) }
        let full = bytes.map { String(format: "%02x", $0) }.joined()
        return "xmpp:\(jid)?omemo-sid-\(deviceId)=\(full)"
    }

    public struct ScannedKey: Sendable, Equatable {
        public var deviceId: Int32
        /// 64 hex characters, comparable with `OMEMOIdentity.fingerprint`.
        public var fingerprint: String
    }

    /// The name every fingerprint parameter of an `xmpp:` link starts with: `omemo-sid-<device id>=<hex>`.
    static let parameterPrefix = "omemo-sid-"

    /// One `omemo-sid-<id>=<hex>` parameter of an `xmpp:` link (both 64 and 66 character keys), or nil when it is not
    /// a well-formed fingerprint.
    static func scannedKey(parameter: String, value: String) -> ScannedKey? {
        let name = parameter.lowercased()
        guard name.hasPrefix(parameterPrefix), let deviceId = Int32(name.dropFirst(parameterPrefix.count)) else { return nil }
        var fingerprint = value.lowercased()
        if fingerprint.count == 66, fingerprint.hasPrefix("05") { fingerprint.removeFirst(2) }
        guard fingerprint.count == 64, fingerprint.allSatisfy(\.isHexDigit) else { return nil }
        return ScannedKey(deviceId: deviceId, fingerprint: fingerprint)
    }

    /// Reads `xmpp:jid?omemo-sid-<id>=<hex>[;omemo-sid-<id>=<hex>…]` (both 64 and 66 character keys).
    public static func parse(uri: String) -> (jid: String, keys: [ScannedKey])? {
        guard let link = XMPPLink.parse(uri), case .omemo(let keys) = link.action else { return nil }
        return (link.jid, keys)
    }
}

/// What a set of fingerprints from a link or a QR code says about the devices we know for a contact.
public enum FingerprintCheck {
    public struct Result: Sendable, Equatable {
        /// Devices whose key is the one given.
        public var matching: [Int32] = []
        /// Devices we know whose key is different from the one given: a possible impersonation.
        public var mismatching: [Int32] = []
        /// Devices we have not heard of yet.
        public var unknown: [Int32] = []

        public enum Outcome: Sendable, Equatable {
            case matches
            case mismatch
            case unknownDevices
        }

        /// A mismatch outweighs everything else.
        public var outcome: Outcome {
            if !mismatching.isEmpty { return .mismatch }
            return matching.isEmpty ? .unknownDevices : .matches
        }
    }

    public static func compare(scanned keys: [OMEMOFingerprint.ScannedKey], with known: [OMEMOIdentity]) -> Result {
        var result = Result()
        for key in keys {
            guard let device = known.first(where: { $0.deviceId == key.deviceId }) else {
                result.unknown.append(key.deviceId)
                continue
            }
            if device.fingerprint == key.fingerprint {
                result.matching.append(key.deviceId)
            } else {
                result.mismatching.append(key.deviceId)
            }
        }
        return result
    }
}
