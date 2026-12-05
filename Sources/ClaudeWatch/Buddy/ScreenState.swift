import AppKit

/// Whether anyone can see the screen: false while the displays sleep or another user's session is
/// in front. The buddy stops drawing then.
@MainActor
final class ScreenState {
    static let shared = ScreenState()

    private(set) var isAwake = true
    private var handlers: [() -> Void] = []
    private var asleep = false, inactive = false

    private init() {
        let nc = NSWorkspace.shared.notificationCenter
        let pairs: [(Notification.Name, (ScreenState) -> Void)] = [
            (NSWorkspace.screensDidSleepNotification, { $0.asleep = true }),
            (NSWorkspace.screensDidWakeNotification, { $0.asleep = false }),
            (NSWorkspace.sessionDidResignActiveNotification, { $0.inactive = true }),
            (NSWorkspace.sessionDidBecomeActiveNotification, { $0.inactive = false }),
        ]
        for (name, apply) in pairs {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let s = ScreenState.shared
                    apply(s)
                    s.isAwake = !s.asleep && !s.inactive
                    s.handlers.forEach { $0() }
                }
            }
        }
    }

    /// Calls `handler` on the main thread whenever `isAwake` may have changed.
    func observe(_ handler: @escaping () -> Void) { handlers.append(handler) }
}
