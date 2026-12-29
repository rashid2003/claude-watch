import SwiftUI

/// Claude Code's own recap of where the chat stands, above the composer. Three lines; a tap shows all of it.
struct RecapLine: View {
    let text: String
    @State private var open = false

    var body: some View {
        Button { withAnimation(.snappy) { open.toggle() } } label: {
            HStack(alignment: .top, spacing: 6) {
                Text("※").foregroundStyle(Theme.clay)
                (Text("recap ").fontWeight(.semibold) + Text(text))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(open ? nil : 3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(Theme.monoSmall)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(open ? "Shows less" : "Shows all of it")
    }
}
