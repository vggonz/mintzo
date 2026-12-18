import Foundation

/// One question of an account registration form (XEP-0077).
public struct RegistrationField: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case text
        case secret
        case choice
        case toggle
        /// Text to read, nothing to fill in.
        case note
    }

    public struct Option: Sendable, Equatable {
        public var value: String
        public var label: String

        public init(value: String, label: String) {
            self.value = value
            self.label = label
        }
    }

    public var id: String { name }
    public let name: String
    public var label: String
    public var kind: Kind
    public var isRequired: Bool
    public var value: String
    public var options: [Option]

    public init(
        name: String, label: String, kind: Kind, isRequired: Bool = false, value: String = "", options: [Option] = []
    ) {
        self.name = name
        self.label = label
        self.kind = kind
        self.isRequired = isRequired
        self.value = value
        self.options = options
    }

    var isEditable: Bool { kind != .note }
}

/// What a server asks for when creating an account.
public struct RegistrationForm: Sendable, Equatable {
    public var instructions: String
    public var fields: [RegistrationField]
    /// Values the server put in hidden fields; they go back as they came.
    public var hiddenValues: [String: String]
    public var usesDataForm: Bool
    /// Fields that need something Mintza can't do here, such as solving an image CAPTCHA.
    public var unsupportedFields: [String]

    public init(
        instructions: String = "", fields: [RegistrationField] = [], hiddenValues: [String: String] = [:],
        usesDataForm: Bool = false, unsupportedFields: [String] = []
    ) {
        self.instructions = instructions
        self.fields = fields
        self.hiddenValues = hiddenValues
        self.usesDataForm = usesDataForm
        self.unsupportedFields = unsupportedFields
    }

    public var isSupported: Bool { unsupportedFields.isEmpty && fields.contains { $0.isEditable } }

    public func value(of name: String) -> String? { fields.first { $0.name == name }?.value }

    public mutating func set(_ value: String, for name: String) {
        guard let index = fields.firstIndex(where: { $0.name == name }) else { return }
        fields[index].value = value
    }

    /// The required fields still empty.
    public var missingRequiredFields: [RegistrationField] {
        fields.filter { $0.isEditable && $0.isRequired && $0.value.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// The answers to send, in the order the server asked, with the hidden values first.
    public var answers: [(name: String, value: String)] {
        let hidden = hiddenValues.keys.sorted().map { (name: $0, value: hiddenValues[$0] ?? "") }
        let filled = fields.filter { $0.isEditable && !$0.value.isEmpty }.map { (name: $0.name, value: $0.value) }
        return hidden + filled
    }
}

/// Why creating an account or changing its password didn't work, in terms the user can act on.
public enum AccountFailure: Error, Sendable, Equatable {
    case notOffered
    case usernameTaken
    case invalidInput
    case notAllowed
    case needsRecentLogin
    case timedOut
    /// The server never confirmed the request, so it is unknown whether it was carried out.
    case unconfirmed
    /// The server couldn't be reached.
    case unreachable
    case certificateRejected
    case other(String)

    /// Maps an XMPP stanza error condition (RFC 6120 §8.3.3) to a failure.
    public init(condition: String?, text: String? = nil) {
        switch condition {
        case "conflict": self = .usernameTaken
        case "not-acceptable", "bad-request", "jid-malformed": self = .invalidInput
        case "not-allowed", "forbidden": self = .notAllowed
        case "not-authorized": self = .needsRecentLogin
        case "service-unavailable", "feature-not-implemented": self = .notOffered
        case "remote-server-timeout", "recipient-unavailable": self = .timedOut
        default: self = .other(text ?? condition ?? "unknown error")
        }
    }

    public init(_ failure: ConnectionFailure) {
        switch failure {
        case .certificateRejected: self = .certificateRejected
        case .serverNotFound, .timeout, .connectionLost: self = .unreachable
        case .authenticationFailed: self = .notAllowed
        case .streamError(let text), .other(let text): self = .other(text)
        }
    }
}
