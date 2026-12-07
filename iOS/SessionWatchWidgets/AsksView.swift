import AppIntents
import SwiftUI
import WatchProtocol
import WidgetKit

/// The buttons that answer the first chat waiting, right on the Lock Screen (`AnswerPromptIntent`, no app opening):
/// Deny / Allow, Keep planning / Approve, or a question's options. What can't be answered with one tap (view-only
/// prompts, multi-select or typed questions) gets one Open button, which opens that chat in the app.
///
/// Full-width and 40 pt tall, in the app's button look (`ClayButtonStyle`, `OutlineButtonStyle`): a Live Activity is
/// at most 160 pt tall, so they're a little under the app's 44.
struct AskActions: View {
    let ask: LiveAsk
    var height: CGFloat = 40

    var body: some View {
        HStack(spacing: 8) {
            switch ask.kind {
            case .permission:
                AskButton(label: "deny", style: .destructive, height: height, ask: ask, answer: .deny)
                    .frame(maxWidth: 110)
                AskButton(label: "allow", style: .primary, height: height, ask: ask, answer: .allow)
            case .plan:
                AskButton(label: "keep planning", style: .destructive, height: height, ask: ask, answer: .deny)
                AskButton(label: "approve", style: .primary, height: height, ask: ask, answer: .allow)
            case .choice:
                ForEach(Array((ask.options ?? []).prefix(3).enumerated()), id: \.offset) { i, label in
                    AskButton(label: label, style: i == 0 ? .primary : .secondary, height: height, ask: ask, answer: .option(i))
                }
            case .open:
                Link(destination: AppLink.chat(ask.chat)) {
                    LAButtonLabel(text: "open in app ›", style: .secondary, height: height)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// One button that answers the prompt from the Lock Screen.
struct AskButton: View {
    let label: String
    let style: LAButtonLabel.Style
    var height: CGFloat = 40
    let ask: LiveAsk
    let answer: QuickAnswer

    var body: some View {
        Button(intent: AnswerPromptIntent(ask, answer)) { LAButtonLabel(text: label, style: style, height: height) }
            .buttonStyle(.plain)
    }
}

/// The app's buttons, drawn for the extension: clay fill for the answer you'd usually give, an outline for the
/// others, red text on an outline for deny.
struct LAButtonLabel: View {
    enum Style { case primary, secondary, destructive }

    let text: String
    let style: Style
    var height: CGFloat = 40

    var body: some View {
        Text(text)
            .font(WTheme.mono(14, style == .primary ? .bold : .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .foregroundStyle(style == .destructive ? WTheme.red : .white)
            .background(RoundedRectangle(cornerRadius: 6).fill(style == .primary ? WTheme.clay : Color.white.opacity(0.06)))
            .overlay {
                if style != .primary {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder((style == .destructive ? WTheme.red : Color.white).opacity(0.35))
                }
            }
            .contentShape(Rectangle())
    }
}
