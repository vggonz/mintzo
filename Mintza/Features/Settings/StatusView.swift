import MintzaCore
import SwiftUI

/// Picks the availability and the short message contacts see next to the user's name.
struct StatusView: View {
    let model: AppModel
    @State private var availability: Availability
    @State private var message: String

    init(model: AppModel) {
        self.model = model
        _availability = State(initialValue: model.ownStatus.availability)
        _message = State(initialValue: model.ownStatus.message)
    }

    var body: some View {
        Form {
            Section {
                ForEach(Availability.allCases, id: \.self) { option in
                    Button {
                        availability = option
                    } label: {
                        HStack {
                            Label {
                                Text(verbatim: option.localizedText).foregroundStyle(.primary)
                            } icon: {
                                Image(systemName: option.symbol).foregroundStyle(option.color)
                            }
                            Spacer()
                            if availability == option {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                    }
                    .accessibilityAddTraits(availability == option ? .isSelected : [])
                }
            }

            Section {
                TextField("Status message", text: $message)
                    .submitLabel(.done)
                    .onSubmit(save)
            } footer: {
                Text("Contacts see this message next to your name. Leave it empty to show only your availability.")
            }
        }
        .navigationTitle("Status")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: availability) { save() }
        .onChange(of: message) {
            if message.count > OwnStatus.maxMessageLength { message = String(message.prefix(OwnStatus.maxMessageLength)) }
        }
        .onDisappear(perform: save)
    }

    private func save() {
        let status = OwnStatus(availability: availability, message: message)
        guard status != model.ownStatus else { return }
        model.setOwnStatus(status)
    }
}
