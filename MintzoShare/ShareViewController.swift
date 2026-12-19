import Intents
import MintzoCore
import SwiftUI
import UIKit

/// The principal class of the share extension: hosts the SwiftUI sheet and ends the request.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let model = ShareModel(items: items, suggestedJid: ConversationDonor.conversationJid(of: extensionContext?.intent))
        let root = ShareView(model: model, cancel: { [weak self] in self?.cancel() }, close: { [weak self] in self?.close() })
        let host = UIHostingController(rootView: root)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private func cancel() {
        release()
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }

    private func close() {
        release()
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// iOS ends a process that is suspended while it holds a lock on a database in the shared container.
    private func release() {
        MintzoDatabase.suspendAll()
    }
}
