import SwiftUI

@main
struct MintzaApp: App {
    @State private var model: AppModel?
    @State private var failure: String?

    var body: some Scene {
        WindowGroup {
            Group {
                if let model {
                    RootView(model: model)
                } else if let failure {
                    ContentUnavailableView(
                        "Couldn't start Mintza", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else {
                    ProgressView()
                }
            }
            .task { await bootstrap() }
        }
    }

    private func bootstrap() async {
        guard model == nil else { return }
        do {
            let demo = try await AppModel.makeDemo()
            demo.start()
            model = demo
        } catch {
            failure = error.localizedDescription
        }
    }
}
