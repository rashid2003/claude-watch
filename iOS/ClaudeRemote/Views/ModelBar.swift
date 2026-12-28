import SwiftUI
import WatchProtocol

/// The model and effort a chat runs on, under its title. Tapping changes them for this chat (when its Mac can).
struct ModelBar: View {
    let info: SessionInfo
    let store: RemoteStore

    private var support: NewChatSupport? { info.canSetModel == true ? store.mac(for: info.id)?.snapshot?.newChat : nil }
    private var pending: Bool { store.isPending(Keys.model(info.id)) }

    private var text: String {
        ([info.shownModel.map(ModelCatalog.name), info.shownEffort.map { $0 + " effort" }].compactMap { $0 }
            + (info.modelWaiting == true ? ["next message"] : [])).joined(separator: " · ").lowercased()
    }

    var body: some View {
        if let s = support, let models = s.models {
            Menu {
                Picker("Model", selection: Binding(get: { ModelCatalog.alias(info.shownModel) ?? "" },
                                                   set: { set(ModelChoice(model: $0)) })) {
                    ForEach(models) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.inline)
                Picker("Effort", selection: Binding(get: { info.shownEffort ?? "" }, set: { set(ModelChoice(effort: $0)) })) {
                    ForEach(s.efforts ?? [], id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
            } label: {
                row(changeable: true)
            }
            .disabled(pending || !store.canSend(info.id))
            .accessibilityLabel("Model, \(text)")
            .accessibilityHint("Changes it for this chat")
        } else {
            row(changeable: false).accessibilityElement(children: .combine)
        }
    }

    private func set(_ c: ModelChoice) {
        Haptics.send()
        Task { await store.manage(.setModel(chatId: info.id, choice: c)) }
    }

    private func row(changeable: Bool) -> some View {
        HStack(spacing: 6) {
            Text("✻").foregroundStyle(Theme.clay)
            Text(text).lineLimit(1)
            Spacer(minLength: 4)
            if pending { ProgressView().controlSize(.mini) }
            else if changeable { Image(systemName: "chevron.up.chevron.down").font(.caption2) }
        }
        .font(Theme.monoSmall)
        .foregroundStyle(Color(.secondaryLabel))   // not the menu's dimmed tint
        .padding(.horizontal, 12)
        .frame(minHeight: changeable ? 36 : 26)
        .contentShape(Rectangle())
    }
}
