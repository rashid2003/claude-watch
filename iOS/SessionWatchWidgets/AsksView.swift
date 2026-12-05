import AppIntents
import SwiftUI
import WatchProtocol
import WidgetKit

/// The chats waiting on you, each with the buttons that answer it right here (`AnswerPromptIntent`, no app
/// opening): Allow / Deny, Approve / Keep planning, a question's options. What can't be answered with one tap
/// (view-only prompts, multi-select or typed questions) gets Open, which opens that chat in the app.
///
/// A Live Activity is at most 160 pt tall, so it shows `limit` of them and counts the rest.
struct AskList: View {
    let asks: [LiveAsk]
    /// Every prompt waiting (the state lists only the first few).
    let total: Int
    var limit = 2
    var offline = false

    var body: some View {
        let shown = Array(asks.prefix(limit))
        VStack(alignment: .leading, spacing: 7) {
            ForEach(shown) { AskRow(ask: $0, offline: offline) }
            if total > shown.count {
                Text("+\(total - shown.count) more waiting · open the app")
                    .font(WTheme.mono(10))
                    .foregroundStyle(WTheme.dim)
            }
        }
    }
}

struct AskRow: View {
    let ask: LiveAsk
    var offline = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text("◆").foregroundStyle(WTheme.clay)
                Text(ask.title).fontWeight(.semibold).lineLimit(1)
                Text(ask.account).foregroundStyle(WTheme.dim).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(WTheme.mono(11))
            if ask.kind == .choice, !offline, let options = ask.options, !options.isEmpty {
                Text(ask.summary).font(WTheme.mono(10)).foregroundStyle(WTheme.dim).lineLimit(1)
                HStack(spacing: 5) {
                    ForEach(Array(options.enumerated()), id: \.offset) { i, label in
                        AskButton(label: label, style: i == 0 ? .primary : .secondary, ask: ask, answer: .option(i))
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Text(ask.summary).font(WTheme.mono(10)).foregroundStyle(WTheme.dim).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if offline {
                        Text("Mac offline").font(WTheme.mono(10)).foregroundStyle(WTheme.dim)
                    } else {
                        buttons.fixedSize()
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var buttons: some View {
        switch ask.kind {
        case .permission:
            AskButton(label: "deny", style: .destructive, ask: ask, answer: .deny)
            AskButton(label: "allow", style: .primary, ask: ask, answer: .allow)
        case .plan:
            AskButton(label: "keep planning", style: .destructive, ask: ask, answer: .deny)
            AskButton(label: "approve", style: .primary, ask: ask, answer: .allow)
        case .choice, .open:
            Link(destination: AppLink.chat(ask.chat)) { AskButton.Label(text: "open ›", style: .secondary) }
        }
    }
}

/// One small capsule that answers the prompt from the Lock Screen.
struct AskButton: View {
    enum Style { case primary, secondary, destructive }

    let label: String
    let style: Style
    let ask: LiveAsk
    let answer: QuickAnswer

    var body: some View {
        Button(intent: AnswerPromptIntent(ask, answer)) { Label(text: label, style: style) }
            .buttonStyle(.plain)
    }

    struct Label: View {
        let text: String
        let style: Style
        var body: some View {
            Text(text)
                .font(WTheme.mono(11, .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 9)
                .frame(minHeight: 24)
                .foregroundStyle(style == .primary ? WTheme.graphite : style == .destructive ? WTheme.red : .white)
                .background(Capsule().fill(style == .primary ? WTheme.clay : Color.white.opacity(0.14)))
        }
    }
}
