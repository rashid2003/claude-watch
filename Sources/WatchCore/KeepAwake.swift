import Foundation
import WatchProtocol

/// When the Mac holds its idle-sleep assertion (the display may still sleep; closing the lid still sleeps).
public enum KeepAwake {
    public enum Reason: String, Sendable { case chatsRunning, paired }

    /// Only with a paired phone: "always when paired" (optionally on AC only), or, on battery too, while any chat is
    /// working or waiting on a prompt or answer, since sleeping would pause it and cut the phone off.
    public static func reason(_ cfg: Config, paired: Bool, onAC: Bool, snapshot: Snapshot?) -> Reason? {
        guard paired else { return nil }
        if cfg.keepAwakeWhenPaired && (onAC || !cfg.keepAwakeOnlyOnAC) { return .paired }
        if cfg.keepAwakeWhileChatsRun, let snapshot, chatsRunning(snapshot) { return .chatsRunning }
        return nil
    }

    public static func chatsRunning(_ s: Snapshot) -> Bool {
        // Background agents and shells a finished turn started still run in the chat's process.
        !s.prompts.isEmpty || s.sessions.contains { $0.activity == .working || $0.activity == .waiting || $0.work?.isActive == true }
    }
}
