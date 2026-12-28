import Foundation

/// Several prompts waiting in one chat show one at a time, the oldest first, as Claude Code asks them on the Mac.
public enum PromptQueue {
    /// The prompt to show, and how many wait. `sent`: answered here, still on its way. One the terminal takes by key
    /// stays until the Mac has pressed it (the next prompt isn't on its screen before that); others make way at once.
    public static func next(_ prompts: [PendingPrompt], sent: (PendingPrompt) -> Bool) -> (prompt: PendingPrompt, total: Int)? {
        let sorted = prompts.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
        let open = sorted.filter { !sent($0) }
        if let held = sorted.first(where: { sent($0) && $0.source != .headless }) { return (held, open.count) }
        return (open.first ?? sorted.last).map { ($0, open.count) }
    }
}
