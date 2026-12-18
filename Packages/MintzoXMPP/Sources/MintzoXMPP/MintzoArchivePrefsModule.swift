import Foundation
import Martin
import MintzoCore

/// What the server archives (XEP-0313 §6), read and written as raw stanzas.
///
/// Martin's settings calls read the "never" list from the "always" element and never write it back, so changing only
/// the default through them would wipe the per-contact exceptions the server holds. Here the preferences the server
/// returns go back untouched except for the default.
final class MintzoArchivePrefsModule: XmppModuleBase, XmppModule {
    static let ID = "mintzo:archive-prefs"
    static let IDENTIFIER = XmppModuleIdentifier<MintzoArchivePrefsModule>()

    let criteria = Criteria.empty()
    let features = [String]()

    func process(stanza: Stanza) throws {
        throw ErrorCondition.feature_not_implemented
    }

    /// The server's default, as it is written in the protocol ("always", "never" or "roster").
    func defaultValue(namespace: String) async throws -> String {
        try await preferences(namespace: namespace).getAttribute("default") ?? "always"
    }

    func setDefault(_ value: String, namespace: String) async throws {
        let prefs = Element(element: try await preferences(namespace: namespace))
        prefs.setAttribute("default", value: value)
        let iq = Iq()
        iq.type = .set
        iq.addChild(prefs)
        try await write(iq: iq, timeout: 30)
    }

    private func preferences(namespace: String) async throws -> Element {
        let iq = Iq()
        iq.type = .get
        iq.addChild(Element(name: "prefs", xmlns: namespace))
        let response = try await write(iq: iq, timeout: 30)
        guard let prefs = response.firstChild(name: "prefs", xmlns: namespace) else {
            throw ErrorCondition.undefined_condition
        }
        return prefs
    }
}
