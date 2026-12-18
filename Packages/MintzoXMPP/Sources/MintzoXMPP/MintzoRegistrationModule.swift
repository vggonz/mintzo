import Foundation
import Martin
import MintzoCore

/// In-band registration (XEP-0077): creating an account, changing its password and deleting it.
///
/// Martin's module keeps the form it receives out of reach, so the form is read and answered here. Both flavours
/// of the protocol are handled: the legacy one (a fixed list of fields) and the one driven by a data form (XEP-0004).
final class MintzoRegistrationModule: XmppModuleBase, XmppModule {
    static let ID = "mintzo:registration"
    static let IDENTIFIER = XmppModuleIdentifier<MintzoRegistrationModule>()
    static let namespace = "jabber:iq:register"
    private static let dataNamespace = "jabber:x:data"
    private static let mediaNamespace = "urn:xmpp:media-element"
    private static let oobNamespace = "jabber:x:oob"

    let criteria = Criteria.empty()
    let features = [String]()

    func process(stanza: Stanza) throws {
        throw ErrorCondition.feature_not_implemented
    }

    // MARK: Creating an account

    /// What the server at `domain` asks for; use it before signing in.
    func fetchForm(from domain: String) async throws -> RegistrationForm {
        let iq = Iq()
        iq.type = .get
        iq.to = Martin.JID(domain)
        iq.addChild(Element(name: "query", xmlns: Self.namespace))
        let response = try await write(iq: iq, timeout: 20)
        guard let query = response.findChild(name: "query", xmlns: Self.namespace) else {
            throw ErrorCondition.feature_not_implemented
        }
        return Self.parse(query)
    }

    func submit(_ form: RegistrationForm, to domain: String) async throws {
        let iq = Iq()
        iq.type = .set
        iq.to = Martin.JID(domain)
        iq.addChild(Self.submission(for: form))
        try await write(iq: iq, timeout: 30)
    }

    // MARK: Managing the account we are signed in with

    func changePassword(username: String, to password: String) async throws {
        let iq = Iq()
        iq.type = .set
        let query = Element(name: "query", xmlns: Self.namespace)
        query.addChild(Element(name: "username", cdata: username))
        query.addChild(Element(name: "password", cdata: password))
        iq.addChild(query)
        try await write(iq: iq, timeout: 30)
    }

    func unregister() async throws {
        let iq = Iq()
        iq.type = .set
        let query = Element(name: "query", xmlns: Self.namespace)
        query.addChild(Element(name: "remove"))
        iq.addChild(query)
        try await write(iq: iq, timeout: 30)
    }

    // MARK: Forms

    static func parse(_ query: Element) -> RegistrationForm {
        var form: RegistrationForm
        if let data = query.findChild(name: "x", xmlns: dataNamespace), (data.getAttribute("type") ?? "form") == "form" {
            form = parseDataForm(data)
        } else {
            form = parseLegacy(query)
        }
        // A web page to visit instead of a form to fill in.
        if query.findChild(name: "x", xmlns: oobNamespace) != nil { form.unsupportedFields.append("oob") }
        return form
    }

    private static func parseDataForm(_ data: Element) -> RegistrationForm {
        var form = RegistrationForm(usesDataForm: true)
        form.instructions = data.getChildren(name: "instructions").compactMap { $0.value }.joined(separator: "\n")
        for (index, element) in data.getChildren(name: "field").enumerated() {
            let name = element.getAttribute("var") ?? ""
            let type = element.getAttribute("type") ?? "text-single"
            let value = element.findChild(name: "value")?.value ?? ""
            let label = element.getAttribute("label") ?? name
            let isRequired = element.findChild(name: "required") != nil

            if type == "fixed" {
                form.fields.append(RegistrationField(name: "note-\(index)", label: value, kind: .note))
                continue
            }
            guard !name.isEmpty else { continue }
            if type == "hidden" {
                form.hiddenValues[name] = value
                continue
            }
            // An image to read, as in a CAPTCHA.
            if element.findChild(name: "media", xmlns: mediaNamespace) != nil {
                form.unsupportedFields.append(name)
                continue
            }
            switch type {
            case "text-single", "text-multi", "jid-single":
                form.fields.append(RegistrationField(name: name, label: label, kind: .text, isRequired: isRequired, value: value))
            case "text-private":
                form.fields.append(RegistrationField(name: name, label: label, kind: .secret, isRequired: isRequired, value: value))
            case "boolean":
                let isOn = value == "1" || value.lowercased() == "true"
                form.fields.append(
                    RegistrationField(name: name, label: label, kind: .toggle, isRequired: isRequired, value: isOn ? "1" : "0"))
            case "list-single":
                let options = element.getChildren(name: "option").map { option in
                    let optionValue = option.findChild(name: "value")?.value ?? ""
                    return RegistrationField.Option(value: optionValue, label: option.getAttribute("label") ?? optionValue)
                }
                form.fields.append(
                    RegistrationField(
                        name: name, label: label, kind: .choice, isRequired: isRequired, value: value, options: options))
            default:
                form.unsupportedFields.append(name)
            }
        }
        return form
    }

    private static func parseLegacy(_ query: Element) -> RegistrationForm {
        var form = RegistrationForm(usesDataForm: false)
        form.instructions = query.findChild(name: "instructions")?.value ?? ""
        for child in query.getChildren() {
            switch child.name {
            case "instructions", "registered", "x", "remove", "data":
                continue
            case "key":
                // A token the server expects back unchanged.
                form.hiddenValues["key"] = child.value ?? ""
            case "password":
                form.fields.append(RegistrationField(name: child.name, label: "Password", kind: .secret, isRequired: true))
            default:
                form.fields.append(
                    RegistrationField(name: child.name, label: legacyLabel(child.name), kind: .text, isRequired: true))
            }
        }
        return form
    }

    private static func legacyLabel(_ name: String) -> String {
        switch name {
        case "username": return "Username"
        case "email": return "Email"
        case "name": return "Name"
        case "first": return "First name"
        case "last": return "Last name"
        case "nick": return "Nickname"
        case "phone": return "Phone"
        default: return name.prefix(1).uppercased() + name.dropFirst()
        }
    }

    static func submission(for form: RegistrationForm) -> Element {
        let query = Element(name: "query", xmlns: namespace)
        guard form.usesDataForm else {
            for answer in form.answers { query.addChild(Element(name: answer.name, cdata: answer.value)) }
            return query
        }
        let data = Element(name: "x", xmlns: dataNamespace)
        data.setAttribute("type", value: "submit")
        var answers = form.answers
        if !answers.contains(where: { $0.name == "FORM_TYPE" }) {
            answers.insert((name: "FORM_TYPE", value: namespace), at: 0)
        }
        for answer in answers {
            let field = Element(name: "field")
            field.setAttribute("var", value: answer.name)
            if answer.name == "FORM_TYPE" || form.hiddenValues[answer.name] != nil { field.setAttribute("type", value: "hidden") }
            field.addChild(Element(name: "value", cdata: answer.value))
            data.addChild(field)
        }
        query.addChild(data)
        return query
    }
}

extension AccountFailure {
    /// How a failed request reads to the user.
    static func from(_ error: Error) -> AccountFailure {
        if let failure = error as? AccountFailure { return failure }
        if let error = error as? XMPPError { return AccountFailure(condition: error.errorCondition.rawValue, text: error.message) }
        if let error = error as? ErrorCondition { return AccountFailure(condition: error.rawValue) }
        return .other(error.localizedDescription)
    }
}
