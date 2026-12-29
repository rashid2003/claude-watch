import SwiftUI
import WatchProtocol

/// A pending prompt: a permission (allow / always / deny), a question (pick options or type an answer)
/// or a plan (approve / keep planning). One the Mac can't answer for the phone is view-only.
///
/// Answering collapses it in the same frame as the tap ("✓ allowed", with a small sending → sent → delivered glyph),
/// without waiting for the Mac; the Mac's next state takes it away. If the answer doesn't go through, the card comes
/// back with the reason and its buttons.
struct PromptCard: View {
    @Environment(RemoteStore.self) private var store
    @Environment(AppLock.self) private var lock
    let prompt: PendingPrompt
    @State private var showDetail = false
    @State private var picked: [String: [String]] = [:]   // question → chosen labels
    @State private var typed: [String: String] = [:]      // question → own answer
    @State private var showOtherWays = false
    /// Several questions show one at a time, as in the terminal; past the last one, the answers to check and send.
    @State private var step = 0

    var body: some View {
        switch store.card(for: prompt) {
        case .sent(let label, let denied, let state):
            collapsed(label, denied: denied, state: state)
                .transition(.opacity)
        case .failed(let reason, let cid):
            full(failure: reason, cid: cid)
        case .normal:
            full(failure: nil, cid: nil)
        }
    }

    /// The answered card: one line, until the Mac's state drops the prompt.
    private func collapsed(_ label: String, denied: Bool, state: OutboxEntry.State) -> some View {
        HStack(spacing: 6) {
            Text(denied ? "✕" : "✓").foregroundStyle(denied ? Theme.red : Theme.green).fixedSize()
            Text(label).fontWeight(.semibold).fixedSize()
            Text("· " + (prompt.isPlan ? "plan" : prompt.kind == .question ? prompt.summary : prompt.toolName))
                .foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            DeliveryGlyph(state: state)
        }
        .font(Theme.monoSmall)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.background))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func full(failure: String?, cid: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure {
                Text("✕ didn't go through · " + failure)
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
                if let issue = DeliveryIssue(reason: failure) {
                    Text(issue.advice.lowercased()).font(Theme.monoSmall).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    failureWays(issue, cid: cid)
                }
            }
            HStack(spacing: 6) {
                Text("◆").foregroundStyle(Theme.clay).fixedSize()
                Text(prompt.kind == .permission ? "needs you" : prompt.isPlan ? "plan" : "question").fontWeight(.semibold).fixedSize()
                Text("· " + prompt.toolName).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    Text(Fmt.relativeAgo(prompt.at, now: ctx.date)).font(Theme.monoTiny).foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .font(Theme.monoSmall)
            if let agent = prompt.agent {   // asked from inside a sub-agent of this chat
                Text("└ sub-agent · " + agent).font(Theme.monoSmall).foregroundStyle(.secondary).lineLimit(1)
            }

            if prompt.kind == .permission {
                code(prompt.summary, lines: showDetail ? nil : 3)
                if let detail = prompt.detail, !detail.isEmpty, detail != prompt.summary {
                    Button {
                        withAnimation(.snappy) { showDetail.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Text("▸").rotationEffect(.degrees(showDetail ? 90 : 0)).fixedSize()
                            Text("detail")
                        }
                    }
                    .buttonStyle(LinkButtonStyle(color: .secondary))
                    if showDetail {
                        ScrollView { code(detail, lines: nil) }
                            .frame(maxHeight: 180)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                if prompt.viewOnly == true {
                    Text(prompt.viewOnlyReason ?? "Answer this in the terminal on the Mac").font(Theme.monoSmall).foregroundStyle(.secondary)
                } else {
                    buttons
                }
            } else if !prompt.isAnswerable {
                Text(prompt.summary).font(Theme.mono)
                // Newer Macs say why (an old chat, no phone when Claude asked, a plan in a terminal…).
                Text(prompt.viewOnlyReason ?? "answer on mac").font(Theme.monoSmall).foregroundStyle(.secondary)
            } else if prompt.isPlan {
                planBody
            } else {
                questionBody
            }
            otherWays
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.background))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(failure == nil ? Theme.clay : Theme.red, lineWidth: 1))
    }

    // MARK: Other ways (no hands on the Mac)

    /// The chat runs in a terminal and this prompt is answered by a key there (not through the hook).
    private var keyAnswered: Bool {
        prompt.source != .headless && store.session(prompt.chatId)?.info.isTerminalChat == true
    }

    /// A failed answer's fallbacks: the same answer as a background run, or the chat on the Mac's screen. Retrying
    /// is the card's own buttons.
    @ViewBuilder private func failureWays(_ issue: DeliveryIssue, cid: String?) -> some View {
        let ways = issue.fallbacks(terminal: keyAnswered).filter { $0 != .retry }
        if !ways.isEmpty {
            HStack(spacing: 8) {
                ForEach(ways, id: \.self) { f in
                    Button(f.label) { runFallback(f, cid: cid) }.buttonStyle(.outline).fixedSize()
                }
            }
            .font(Theme.monoSmall)
            .disabled(!store.canSend(prompt.chatId))
        }
    }

    private func runFallback(_ f: DeliveryFallback, cid: String?) {
        switch f {
        case .takeOver:
            let a = cid.flatMap { store.failedAnswer($0) }
            store.takeOver(prompt, decision: a?.decision ?? .allow, answers: a?.answers)
        default:
            store.runFallback(f, chatId: prompt.chatId, cid: cid)
        }
    }

    /// Picked on purpose: answer from here without the terminal's keys (a background run), or bring the chat up on
    /// the Mac. For terminal prompts only: the ones a locked or sleeping Mac can't take by key.
    @ViewBuilder private var otherWays: some View {
        if keyAnswered {
            Button {
                withAnimation(.snappy) { showOtherWays.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("▸").rotationEffect(.degrees(showOtherWays ? 90 : 0)).fixedSize()
                    Text(prompt.isAnswerable ? "other ways" : "answer from here instead")
                }
            }
            .buttonStyle(LinkButtonStyle(color: .secondary))
            if showOtherWays {
                VStack(alignment: .leading, spacing: 6) {
                    Text(DeliveryFallback.takeOver.explanation.lowercased()).font(Theme.monoTiny).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        if prompt.kind == .question, !prompt.isPlan {
                            Button("answer in background") { store.takeOver(prompt, decision: .allow, answers: answers(prompt.questions ?? [])) }
                                .buttonStyle(.outline).fixedSize()
                                .disabled(answers(prompt.questions ?? []) == nil)
                        } else {
                            Button(prompt.isPlan ? "approve in background" : "allow in background") { store.takeOver(prompt, decision: .allow) }
                                .buttonStyle(.outline).fixedSize()
                        }
                        Button(prompt.isPlan ? "keep planning" : prompt.kind == .question ? "skip" : "deny") {
                            store.takeOver(prompt, decision: .deny)
                        }
                        .buttonStyle(LinkButtonStyle(color: Theme.red, font: Theme.monoSmall)).fixedSize()
                    }
                    Button(DeliveryFallback.openOnMac.label) { store.runFallback(.openOnMac, chatId: prompt.chatId) }
                        .buttonStyle(LinkButtonStyle(color: .secondary)).fixedSize()
                }
                .font(Theme.monoSmall)
                .disabled(!store.canSend(prompt.chatId))
                .transition(.opacity)
            }
        }
    }

    private func code(_ text: String, lines: Int?) -> some View {
        Text(text)
            .font(Theme.monoSmall)
            .lineLimit(lines)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.code))
    }

    // MARK: Plans and questions

    /// The plan Claude wrote, then approve / keep planning.
    @ViewBuilder private var planBody: some View {
        Text(prompt.summary).font(Theme.mono)
        if let plan = prompt.detail, !plan.isEmpty {
            ScrollView { code(plan, lines: nil) }.frame(maxHeight: showDetail ? 420 : 160)
            Button(showDetail ? "less" : "more") { withAnimation(.snappy) { showDetail.toggle() } }
                .buttonStyle(LinkButtonStyle(color: .secondary))
        }
        HStack(spacing: 8) {
            Button("approve plan") { answer(.allow) }.buttonStyle(.clay).fixedSize()
            Spacer(minLength: 8)
            Button { answer(.deny) } label: {
                Text("keep planning").frame(minHeight: 36, alignment: .trailing)
            }
            .buttonStyle(LinkButtonStyle(color: Theme.red, font: Theme.mono)).fixedSize()
        }
        .disabled(!store.canSend(prompt.chatId))
    }

    /// Each question with its options as buttons (several for multi-choice), an own-answer field,
    /// then answer / skip.
    @ViewBuilder private var questionBody: some View {
        let qs = prompt.questions ?? []
        if qs.count > 1 { stepTabs(qs) }
        if qs.count > 1, step >= qs.count { review(qs) }
        ForEach(qs.count > 1 ? Array(qs.dropFirst(step).prefix(1)) : qs, id: \.question) { q in
            VStack(alignment: .leading, spacing: 6) {
                Text(q.question).font(Theme.mono)
                ForEach(q.options, id: \.label) { o in
                    let on = picked[q.question, default: []].contains(o.label)
                    Button { toggle(q, o.label) } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: q.multiSelect ? (on ? "checkmark.square.fill" : "square")
                                                            : (on ? "largecircle.fill.circle" : "circle"))
                                .foregroundStyle(on ? Theme.clay : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(o.label).font(Theme.mono).foregroundStyle(.primary)
                                if let d = o.description, !d.isEmpty {
                                    Text(d).font(Theme.monoTiny).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 4).fill(on ? Theme.clay.opacity(0.12) : Theme.code))
                    }
                    .buttonStyle(.plain)
                }
                if prompt.source == .headless {   // typed answers go through the hook / prompt tool only
                    TextField("or type your own answer", text: Binding(get: { typed[q.question] ?? "" },
                                                                        set: { typed[q.question] = $0 }))
                        .font(Theme.monoSmall).textFieldStyle(.roundedBorder)
                }
            }
        }
        HStack(spacing: 8) {
            if qs.count > 1, step < qs.count {
                Button("next") { go(step + 1) }.buttonStyle(.clay).fixedSize()
                    .disabled(answers([qs[step]]) == nil)
            } else {
                Button(qs.count > 1 ? "submit answers" : "answer") { submit(qs) }.buttonStyle(.clay).fixedSize()
                    .disabled(answers(qs) == nil)
            }
            if step > 0 { Button("back") { go(step - 1) }.buttonStyle(.outline).fixedSize() }
            Spacer(minLength: 8)
            Button { answer(.deny) } label: {
                Text("skip").frame(minWidth: 56, minHeight: 36, alignment: .trailing)
            }
            .buttonStyle(LinkButtonStyle(color: Theme.red, font: Theme.mono)).fixedSize()
        }
        .disabled(!store.canSend(prompt.chatId))
    }

    private func go(_ n: Int) { withAnimation(.snappy) { step = min(max(0, n), prompt.questions?.count ?? 0) } }

    /// "☑ Database  ☐ Auth  · submit": where you are; a tap goes to that question.
    private func stepTabs(_ qs: [PromptQuestion]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Array(qs.enumerated()), id: \.offset) { i, q in
                    let name = q.header.flatMap { $0.isEmpty ? nil : $0 } ?? "question \(i + 1)"
                    tab((answers([q]) == nil ? "☐ " : "☑ ") + name.lowercased(), on: step == i) { go(i) }
                }
                tab("submit", on: step >= qs.count) { go(qs.count) }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func tab(_ text: String, on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            Text(text).font(Theme.monoTiny).fixedSize()
                .padding(.horizontal, 8).frame(minHeight: 28)
                .background(RoundedRectangle(cornerRadius: 4).fill(on ? Theme.clay.opacity(0.25) : Theme.code))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func review(_ qs: [PromptQuestion]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("check your answers").font(Theme.mono)
            ForEach(qs, id: \.question) { q in
                VStack(alignment: .leading, spacing: 2) {
                    Text(q.question).font(Theme.monoTiny).foregroundStyle(.secondary)
                    Text("→ " + (answers([q])?[q.question] ?? "not answered yet")).font(Theme.monoSmall)
                        .foregroundStyle(answers([q]) == nil ? Theme.yellow : .primary)
                }
            }
        }
    }

    private func toggle(_ q: PromptQuestion, _ label: String) {
        var set = picked[q.question, default: []]
        if q.multiSelect { if set.contains(label) { set.removeAll { $0 == label } } else { set.append(label) } }
        else { set = [label]; typed[q.question] = nil }
        picked[q.question] = set
        Haptics.send()
        // One choice answers the question: on to the next, as Enter does in the terminal.
        if !q.multiSelect, (prompt.questions?.count ?? 0) > 1 { go(step + 1) }
    }

    /// Question → answer, or nil while one is still unanswered. Typed text wins over picks.
    private func answers(_ qs: [PromptQuestion]) -> [String: String]? {
        var out: [String: String] = [:]
        for q in qs {
            let t = typed[q.question]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let picks = q.options.map(\.label).filter { picked[q.question, default: []].contains($0) }
            if !t.isEmpty { out[q.question] = t } else if !picks.isEmpty { out[q.question] = picks.joined(separator: ", ") } else { return nil }
        }
        return out.isEmpty ? nil : out
    }

    private func submit(_ qs: [PromptQuestion]) {
        guard let a = answers(qs) else { return }
        Haptics.allow()
        store.answer(prompt, decision: .allow, answers: a)   // collapses in this frame
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("allow") { answer(.allow) }.buttonStyle(.clay).fixedSize()
            if prompt.canAllowAlways {
                Button("always") { answer(.allowAlways) }.buttonStyle(.outline).fixedSize()
            }
            Spacer(minLength: 8)
            Button { answer(.deny) } label: {
                Text("deny").frame(minWidth: 56, minHeight: 36, alignment: .trailing)
            }
            .buttonStyle(LinkButtonStyle(color: Theme.red, font: Theme.mono))
            .fixedSize()
            .padding(.trailing, 4)
        }
        .disabled(!store.canSend(prompt.chatId))
    }

    private func answer(_ d: PromptDecision) {
        // Allowing a shell command is the riskiest thing the phone can do: with the app lock on, Face ID again first.
        if d != .deny, prompt.toolName == "Bash", lock.enabled {
            Task {
                guard await lock.confirm("Allow “\(prompt.summary.prefix(60))”") else { return }
                Haptics.allow()
                store.answer(prompt, decision: d)
            }
            return
        }
        if d == .deny { Haptics.deny() } else { Haptics.allow() }
        store.answer(prompt, decision: d)   // collapses in this frame, before anything goes over the network
    }
}

#Preview {
    VStack(spacing: 12) {
        ForEach(Fixtures.snapshot.prompts) { PromptCard(prompt: $0) }
        PromptCard(prompt: PendingPrompt(id: "q", chatId: "c", profileId: "default", chatTitle: "Plan",
                                         toolName: "AskUserQuestion", summary: "Which database should I use?",
                                         source: .headless, kind: .question, at: .now, viewOnly: false,
                                         questions: [PromptQuestion(question: "Which database should I use?", header: "Database",
                                                                    options: [.init(label: "Postgres", description: "Relational, robust"),
                                                                              .init(label: "SQLite", description: "One file")])]))
    }
    .padding()
    .screenBackground()
    .environment(RemoteStore(preview: Fixtures.snapshot))
    .environment(AppLock(previewEnabled: false))
}
