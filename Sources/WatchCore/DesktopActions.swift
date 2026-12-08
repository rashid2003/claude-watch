import AppKit
import ApplicationServices
import Foundation
import WatchProtocol

/// Serialises everything that drives a desktop window (retries, remote actions): two at once would
/// type into the wrong place.
public enum UILock {
    private static let lock = NSRecursiveLock()
    public static func run<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    /// Runs `body` only if nothing else is driving a window right now.
    public static func tryRun<T>(_ body: () -> T) -> T? {
        guard lock.try() else { return nil }
        defer { lock.unlock() }
        return body()
    }
}

/// Remote actions performed in a profile's own Claude window.
public enum DesktopActions {
    // MARK: Public actions

    /// Presses the prompt's Allow / Always / Deny button in the chat's window. `dryRun` presses nothing
    /// and reports the buttons it can see.
    public static func answer(decision: PromptDecision, session: SessionInfo, profile: Profile,
                              dryRun: Bool = false) -> Result<String, RetryError> {
        UILock.run {
            withChat(session, profile) { pid, win in
                let buttons = buttons(in: win)
                if dryRun {
                    return .success("Buttons: " + buttons.map { "“\($0.title)”" }.joined(separator: ", "))
                }
                guard let i = matchButton(buttons.map { ($0.title, $0.y) }, for: decision) else {
                    return .failure(RetryError(message: "Couldn't find the \(label(decision)) button in the \(profile.name) window",
                                               permanent: true))
                }
                guard AXUIElementPerformAction(buttons[i].el, kAXPressAction as CFString) == .success else {
                    return .failure(RetryError(message: "Couldn't press “\(buttons[i].title)”"))
                }
                return .success("Pressed “\(buttons[i].title)”")
            }
        }
    }

    /// Answers an `AskUserQuestion` in the chat's window: presses each chosen option's button (several
    /// for a multi-choice question), then the submit button if the window shows one.
    public static func answerQuestions(_ answers: [String: String], questions: [PromptQuestion],
                                       session: SessionInfo, profile: Profile) -> Result<String, RetryError> {
        let picks = questionPicks(answers, questions: questions)
        guard !picks.isEmpty else {
            return .failure(RetryError(message: "Typed answers can't be given in the \(profile.name) window. Pick one of the options", permanent: true))
        }
        return UILock.run {
            withChat(session, profile) { _, win in
                // Every pick must be on screen before anything is pressed: no half-answered questions.
                let all = buttons(in: win)
                var targets: [Button] = []
                for label in picks {
                    let hits = all.filter { optionMatches($0.title, label: label) }
                    guard hits.count == 1, let b = hits.first else {
                        return .failure(RetryError(message: hits.isEmpty ? "Couldn't find “\(label)” in the \(profile.name) window"
                                                                         : "“\(label)” matches more than one button. Answer it on the Mac",
                                                   permanent: true))
                    }
                    targets.append(b)
                }
                var pressed: [String] = []
                for b in targets {
                    guard AXUIElementPerformAction(b.el, kAXPressAction as CFString) == .success else {
                        return .failure(RetryError(message: "Couldn't press “\(b.title)”"))
                    }
                    pressed.append(b.title)
                    usleep(250_000)
                }
                if let submit = buttons(in: win).first(where: { isSubmit($0.title) }) {
                    _ = AXUIElementPerformAction(submit.el, kAXPressAction as CFString)
                }
                return .success("Picked " + pressed.map { "“\($0)”" }.joined(separator: ", "))
            }
        }
    }

    /// The option labels to press, in question order; empty if an answer isn't one of the options.
    static func questionPicks(_ answers: [String: String], questions: [PromptQuestion]) -> [String] {
        var out: [String] = []
        for q in questions {
            guard let a = answers[q.question] else { continue }
            let labels = q.multiSelect ? a.components(separatedBy: ", ") : [a]
            for l in labels {
                guard q.options.contains(where: { $0.label == l }) else { return [] }
                out.append(l)
            }
        }
        return out
    }

    static func optionMatches(_ title: String, label: String) -> Bool {
        let t = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), l = label.lowercased()
        return t == l || t.hasPrefix(l + "\n") || t.hasPrefix(l + " ") || t.hasPrefix(l + ",") || t.hasPrefix(l + ".")
    }

    static func isSubmit(_ title: String) -> Bool {
        ["submit", "submit answers"].contains(title.lowercased().trimmingCharacters(in: .whitespaces))
    }

    /// Interrupts a running turn: presses a Stop button if there is one, otherwise sends Esc.
    public static func stop(session: SessionInfo, profile: Profile) -> Result<String, RetryError> {
        UILock.run {
            withChat(session, profile) { pid, win in
                if let b = buttons(in: win).first(where: { ["stop", "interrupt", "stop generating"].contains($0.title.lowercased()) }),
                   AXUIElementPerformAction(b.el, kAXPressAction as CFString) == .success {
                    return .success("Pressed “\(b.title)”")
                }
                UIRetry.key(53, pid: pid)   // Esc
                return .success("Sent Esc")
            }
        }
    }

    /// Opens a new Code chat in `cwd` in the profile's window with `prompt`, and sends it.
    ///
    /// The desktop asks "Trust this workspace?" for every folder that arrives in a link, trusted or not.
    /// The prompt is accepted here only when it names this very folder, and only when Claude Code
    /// already trusts it or the phone explicitly asked to trust it (`allowTrust`).
    public static func newChat(profile: Profile, cwd: String, prompt: String, allowTrust: Bool = false) -> Result<String, RetryError> {
        UILock.run {
            guard UIRetry.isTrusted else {
                UIRetry.requestTrust()
                return .failure(RetryError(message: "ClaudeWatch needs Accessibility permission", blocked: true))
            }
            guard FileManager.default.fileExists(atPath: cwd) else {
                return .failure(RetryError(message: "No such folder on the Mac: \(cwd)", permanent: true))
            }
            guard allowTrust || WorkspaceTrust.isTrusted(cwd) else {
                return .failure(RetryError(message: untrustedMessage, permanent: true))
            }
            guard let pid = DesktopLink.ensureRunning(profile) else {
                return .failure(RetryError(message: "Couldn't start the \(profile.name) Claude window"))
            }
            let before = Set(SessionIndex().sessions(for: profile).map(\.id))
            let previous = NSWorkspace.shared.frontmostApplication
            defer { restoreFocus(previous, pid) }
            NSRunningApplication(processIdentifier: pid)?.activate()
            guard DesktopLink.sendGetURL(newChatURL(cwd: cwd, prompt: prompt), pid: pid) else {
                return .failure(RetryError(message: "Waiting for Automation permission (Apple events to Claude)", blocked: true))
            }
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)

            // Wait for the folder prompt; a desktop that doesn't ask goes on once its composer has the prompt.
            let shown = linkFolder(cwd)
            let start = Date()
            var accepted = false
            while Date().timeIntervalSince(start) < 12 {
                usleep(400_000)
                if let (button, texts) = trustPrompt(ax) {
                    guard promptNames(shown, texts) else {
                        return .failure(RetryError(message: "The \(profile.name) window is asking to trust a different folder. Answer it on the Mac.",
                                                   permanent: true))
                    }
                    guard AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
                        return .failure(RetryError(message: "Couldn't confirm the folder in the \(profile.name) window"))
                    }
                    accepted = true
                    usleep(900_000)
                    break
                }
                if Date().timeIntervalSince(start) > 8, let c = UIRetry.findComposer(ax),
                   startsLike(UIRetry.attr(c, kAXValueAttribute) as? String, prompt) { break }
            }
            if accepted, trustPrompt(ax) != nil {
                return .failure(RetryError(message: "The folder prompt is still showing in the \(profile.name) window"))
            }

            guard let composer = UIRetry.findComposer(ax) else {
                return .failure(RetryError(message: "Opened a new chat but couldn't find its message box"))
            }
            AXUIElementSetAttributeValue(composer, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            usleep(200_000)
            let value = (UIRetry.attr(composer, kAXValueAttribute) as? String) ?? ""
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { UIRetry.type(prompt, pid: pid) }
            usleep(250_000)
            UIRetry.key(36, pid: pid)   // Return

            // Confirm the chat exists before reporting success.
            for _ in 0..<20 {
                usleep(750_000)
                if let s = SessionIndex().sessions(for: profile).first(where: { !before.contains($0.id) }) {
                    return sameFolder(s.cwd, cwd) || sameFolder(s.cwd, shown)
                        ? .success("Started in \(profile.name)")
                        : .success("Started in \(profile.name), in \(s.cwd)")
                }
            }
            return .success("Sent to the \(profile.name) window; the chat hasn't shown up yet")
        }
    }

    // MARK: Rename / archive / delete in the window

    /// Why the window's own UI can't be used right now (screen locked, no Accessibility, another remote action
    /// driving a window); nil when it can be tried.
    public static func uiBlocker() -> String? {
        if isScreenLocked() { return "the Mac's screen is locked" }
        if !UIRetry.isTrusted { return "Session Watch doesn't have Accessibility permission on the Mac" }
        return nil
    }

    static func isScreenLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool ?? false) || (d["CGSSessionScreenIsLocked"] as? Int ?? 0) != 0
    }

    /// Renames, archives, unarchives or deletes a chat with the running window's own sidebar: opens the chat, finds
    /// its one sidebar row by title, opens the row's menu (right click, else its "more" button) and picks the item;
    /// a rename types the name into the field that opens, a delete confirms the app's dialog. `verify` reads the
    /// app's storage and says whether the change landed. Presses nothing unless the row and the item are found
    /// exactly; never runs while another remote action drives a window.
    public static func manageInWindow(_ action: ChatAction, title newTitle: String?, session: SessionInfo, profile: Profile,
                                      verify: @escaping () -> Bool) -> Result<String, RetryError> {
        if let why = uiBlocker() { return .failure(RetryError(message: why, blocked: true)) }
        guard let word = menuWord(action) else { return .failure(RetryError(message: "not a window action", permanent: true)) }
        let r = UILock.tryRun { () -> Result<String, RetryError> in
            withChat(session, profile) { pid, win in
                let ax = AXUIElementCreateApplication(pid)
                let rows = sidebarRows(in: win, title: session.title)
                guard rows.count == 1, let row = rows.first else {
                    return .failure(RetryError(message: rows.isEmpty ? "couldn't find “\(session.title)” in the window's sidebar"
                                                                     : "\(rows.count) chats in the sidebar are called “\(session.title)”",
                                               permanent: true))
                }
                guard let item = openRowMenu(row, app: ax, win: win, word: word) else {
                    UIRetry.key(53, pid: pid)   // Esc: close whatever opened
                    return .failure(RetryError(message: "the chat's menu in the window has no “\(word.capitalized)”", permanent: true))
                }
                guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
                    UIRetry.key(53, pid: pid)
                    return .failure(RetryError(message: "couldn't press “\(word.capitalized)” in the window"))
                }
                usleep(600_000)
                switch action {
                case .rename:
                    guard let t = newTitle, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                          let field = UIRetry.attr(ax, kAXFocusedUIElementAttribute), isTextField(field as! AXUIElement) else {
                        UIRetry.key(53, pid: pid)
                        return .failure(RetryError(message: "the rename field didn't open in the window"))
                    }
                    UIRetry.keyWithCommand(0, pid: pid)   // ⌘A: replace the old name
                    usleep(150_000)
                    UIRetry.type(t, pid: pid)
                    usleep(250_000)
                    UIRetry.key(36, pid: pid)   // Return
                case .delete:
                    // The app asks before deleting: press its one "Delete" button (the menu item is gone by now).
                    let confirm = buttons(in: win).filter { $0.title.trimmingCharacters(in: .whitespaces).lowercased() == "delete" }
                    if confirm.count == 1 {
                        _ = AXUIElementPerformAction(confirm[0].el, kAXPressAction as CFString)
                    } else if confirm.count > 1 {
                        UIRetry.key(53, pid: pid)
                        return .failure(RetryError(message: "the window's delete dialog wasn't clear; nothing was deleted", permanent: true))
                    }
                default: break
                }
                for _ in 0..<16 {   // the window writes its storage within a moment
                    usleep(400_000)
                    if verify() { return .success("\(action.done) in the \(profile.name) window") }
                }
                return .failure(RetryError(message: "the window didn't save the change"))
            }
        }
        return r ?? .failure(RetryError(message: "another remote action is using a Claude window right now", blocked: true))
    }

    /// The menu item's word for an action.
    static func menuWord(_ a: ChatAction) -> String? {
        switch a {
        case .rename: "rename"
        case .archive: "archive"
        case .unarchive: "unarchive"
        case .delete: "delete"
        case .end, .remove: nil
        }
    }

    /// A menu item's title names `word`: "Rename", "Rename…", "Archive chat", "Delete session".
    static func menuItemMatches(_ title: String, word: String) -> Bool {
        var t = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["…", "..."] where t.hasSuffix(suffix) { t = String(t.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces) }
        return t == word || ["chat", "session", "conversation"].contains { t == word + " " + $0 }
    }

    /// A row's menu button: "More", "More options", "Open menu", "…".
    static func isMoreButton(_ title: String) -> Bool {
        let t = title.lowercased().trimmingCharacters(in: .whitespaces)
        return t.contains("more") || t.contains("option") || t.contains("menu") || t == "…" || t == "..."
    }

    /// A sidebar entry's text is the chat's title (whitespace and a trailing time or badge aside).
    static func rowMatches(_ texts: [String], title: String) -> Bool {
        let want = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !want.isEmpty else { return false }
        return texts.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == want }
    }

    private static func isTextField(_ el: AXUIElement) -> Bool {
        let role = UIRetry.attr(el, kAXRoleAttribute) as? String
        return role == kAXTextFieldRole as String || role == kAXTextAreaRole as String
    }

    /// Clickable sidebar entries (links, buttons, rows) whose own text is `title`, outermost only, in the left part
    /// of the window: the chat's title elsewhere (its header) doesn't count.
    static func sidebarRows(in win: AXUIElement, title: String) -> [AXUIElement] {
        var winX: CGFloat = 0, winW: CGFloat = 0
        if let v = UIRetry.attr(win, kAXPositionAttribute) { var p = CGPoint.zero; AXValueGetValue(v as! AXValue, .cgPoint, &p); winX = p.x }
        if let v = UIRetry.attr(win, kAXSizeAttribute) { var z = CGSize.zero; AXValueGetValue(v as! AXValue, .cgSize, &z); winW = z.width }
        let roles: Set<String> = [kAXButtonRole as String, "AXLink", kAXRowRole as String, kAXCellRole as String, "AXTreeItem", kAXMenuItemRole as String]
        var out: [AXUIElement] = []
        var queue: [(AXUIElement, Int)] = [(win, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 8000 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            if let role = UIRetry.attr(el, kAXRoleAttribute) as? String, roles.contains(role), rowMatches(ownTexts(el), title: title) {
                var x: CGFloat = 0
                if let v = UIRetry.attr(el, kAXPositionAttribute) { var p = CGPoint.zero; AXValueGetValue(v as! AXValue, .cgPoint, &p); x = p.x }
                if winW <= 0 || x - winX < winW * 0.45 { out.append(el) }
                continue   // its children are the same entry
            }
            if depth < 40, let kids = UIRetry.attr(el, kAXChildrenAttribute) as? [AnyObject] {
                for k in kids { queue.append((k as! AXUIElement, depth + 1)) }
            }
        }
        return out
    }

    /// An element's own label and the texts of its descendants (a few levels down).
    private static func ownTexts(_ el: AXUIElement, depth: Int = 0) -> [String] {
        var out = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { UIRetry.attr(el, $0) as? String }.filter { !$0.isEmpty }
        if depth < 4, let kids = UIRetry.attr(el, kAXChildrenAttribute) as? [AnyObject] {
            for k in kids { out += ownTexts(k as! AXUIElement, depth: depth + 1) }
        }
        return out
    }

    /// Opens the row's menu and returns its item for `word`: the row's context menu first (AXShowMenu), then a "more"
    /// button on the row. Nil when neither shows that item.
    private static func openRowMenu(_ row: AXUIElement, app: AXUIElement, win: AXUIElement, word: String) -> AXUIElement? {
        func find() -> AXUIElement? {
            for _ in 0..<6 {
                usleep(200_000)
                let items = menuItems(app) + menuItems(win)
                let hits = items.filter { menuItemMatches($0.title, word: word) }
                if hits.count == 1 { return hits[0].el }
                if hits.count > 1 { return nil }   // ambiguous: press nothing
            }
            return nil
        }
        if AXUIElementPerformAction(row, kAXShowMenuAction as CFString) == .success, let item = find() { return item }
        // The row's own "more" button; else its parent's, only when the parent holds exactly one (a parent that is
        // the whole sidebar holds every row's: pressing the first could act on another chat).
        func moreButtons(_ el: AXUIElement) -> [Button] { buttons(in: el).filter { isMoreButton($0.title) } }
        var more = moreButtons(row)
        if more.isEmpty, let parent = UIRetry.attr(row, kAXParentAttribute).map({ $0 as! AXUIElement }) {
            more = moreButtons(parent)
        }
        guard more.count == 1, AXUIElementPerformAction(more[0].el, kAXPressAction as CFString) == .success else { return nil }
        return find()
    }

    /// Menu items on screen under `root` (a native context menu hangs off the app, a web one off the window).
    private static func menuItems(_ root: AXUIElement) -> [Button] {
        var out: [Button] = []
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 8000 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            let role = UIRetry.attr(el, kAXRoleAttribute) as? String
            if role == kAXMenuItemRole as String {
                let title = ([kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].lazy
                    .compactMap { UIRetry.attr(el, $0) as? String }.first { !$0.isEmpty }) ?? ownTexts(el).first ?? ""
                if !title.isEmpty, (UIRetry.attr(el, kAXEnabledAttribute) as? Bool) != false { out.append(Button(el: el, title: title, y: 0)) }
                continue
            }
            if role == kAXMenuBarRole as String { continue }   // the app's own menu bar isn't the row's menu
            if depth < 40, let kids = UIRetry.attr(el, kAXChildrenAttribute) as? [AnyObject] {
                for k in kids { queue.append((k as! AXUIElement, depth + 1)) }
            }
        }
        return out
    }

    public static let untrustedMessage = "Claude Code doesn't trust this folder on the Mac yet."

    /// The desktop opens a folder inside `<repo>/.claude/worktrees/` at the repo itself.
    static func linkFolder(_ cwd: String) -> String {
        let parts = (cwd as NSString).standardizingPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for i in 1..<max(1, parts.count - 2) where parts[i].lowercased() == ".claude" && parts[i + 1].lowercased() == "worktrees" {
            let root = parts[0..<i].joined(separator: "/")
            return root.isEmpty ? "/" : root
        }
        return (cwd as NSString).standardizingPath
    }

    /// The prompt's texts show `folder`: in full, or (very long paths) its start before the ellipsis.
    static func promptNames(_ folder: String, _ texts: [String]) -> Bool {
        let f = WorkspaceTrust.normalize(folder)
        return texts.contains { t in
            let t = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if WorkspaceTrust.normalize(t) == f { return true }
            return f.count > 120 && t.count >= 120 && f.hasPrefix(String(t.prefix(120)))
        }
    }

    static func startsLike(_ value: String?, _ prompt: String) -> Bool {
        let v = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return !v.isEmpty && v.hasPrefix(String(p.prefix(40)))
    }

    static func sameFolder(_ a: String, _ b: String) -> Bool { WorkspaceTrust.normalize(a) == WorkspaceTrust.normalize(b) }

    /// The "Trust workspace" button of an open folder prompt, with the texts in its window.
    private static func trustPrompt(_ ax: AXUIElement) -> (AXUIElement, [String])? {
        for case let win as AXUIElement in (UIRetry.attr(ax, kAXWindowsAttribute) as? [AnyObject]) ?? [] {
            guard let b = buttons(in: win).first(where: { $0.title.trimmingCharacters(in: .whitespaces).lowercased() == "trust workspace" })
            else { continue }
            return (b.el, texts(in: win))
        }
        return nil
    }

    /// `claude://code/new?folder=<cwd>&q=<prompt>` (the desktop app caps the prompt at 14 336 chars).
    public static func newChatURL(cwd: String, prompt: String) -> String {
        var c = URLComponents()
        c.scheme = "claude"; c.host = "code"; c.path = "/new"
        c.queryItems = [URLQueryItem(name: "folder", value: cwd), URLQueryItem(name: "q", value: String(prompt.prefix(14_000))),
                        URLQueryItem(name: "source", value: "claude-watch")]
        // URLSearchParams reads "+" as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.string ?? ""
    }

    // MARK: Matching (pure, tested)

    /// Index of the button to press for a decision: the lowest one on screen whose title matches.
    static func matchButton(_ buttons: [(title: String, y: CGFloat)], for d: PromptDecision) -> Int? {
        func norm(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func isAlways(_ t: String) -> Bool {
            t.contains("always") || t.contains("don't ask again") || t.contains("for this session") || t.hasPrefix("allow all")
        }
        func matches(_ raw: String) -> Bool {
            let t = norm(raw)
            switch d {
            case .allowAlways: return isAlways(t) && !t.hasPrefix("don't allow") && !t.hasPrefix("deny")
            case .allow:
                if isAlways(t) || t.hasPrefix("don't") { return false }
                return ["allow", "allow once", "allow this time", "yes", "approve", "accept", "run", "run once"].contains(t)
                    || t.hasPrefix("allow ") || t.hasPrefix("yes,") || t.hasPrefix("yes ")
            case .deny:
                return ["deny", "no", "reject", "decline", "don't allow", "keep planning", "skip"].contains(t)
                    || t.hasPrefix("deny ") || t.hasPrefix("no,") || t.hasPrefix("no ") || t.hasPrefix("don't allow")
            }
        }
        return buttons.indices.filter { matches(buttons[$0].title) }.max { buttons[$0].y < buttons[$1].y }
    }

    static func label(_ d: PromptDecision) -> String {
        switch d { case .allow: "Allow"; case .allowAlways: "Always allow"; case .deny: "Deny" }
    }

    // MARK: AX helpers

    struct Button { var el: AXUIElement; var title: String; var y: CGFloat }

    /// Opens the chat in its window, runs `body` with the pid and window, then gives focus back.
    private static func withChat(_ session: SessionInfo, _ profile: Profile,
                                 _ body: (Int32, AXUIElement) -> Result<String, RetryError>) -> Result<String, RetryError> {
        guard UIRetry.isTrusted else {
            UIRetry.requestTrust()
            return .failure(RetryError(message: "ClaudeWatch needs Accessibility permission", blocked: true))
        }
        guard let pid = DesktopLink.ensureRunning(profile) else {
            return .failure(RetryError(message: "Couldn't start the \(profile.name) Claude window"))
        }
        let previous = NSWorkspace.shared.frontmostApplication
        NSRunningApplication(processIdentifier: pid)?.activate()
        guard DesktopLink.openSession(session.id, pid: pid) else {
            return .failure(RetryError(message: "Waiting for Automation permission (Apple events to Claude)", blocked: true))
        }
        usleep(2_500_000)
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        usleep(300_000)
        guard let win = (UIRetry.attr(ax, kAXFocusedWindowAttribute) ?? (UIRetry.attr(ax, kAXWindowsAttribute) as? [AnyObject])?.first)
        else { return .failure(RetryError(message: "Couldn't read the \(profile.name) window")) }
        let r = body(pid, win as! AXUIElement)
        usleep(500_000)
        restoreFocus(previous, pid)
        return r
    }

    private static func restoreFocus(_ previous: NSRunningApplication?, _ pid: Int32) {
        if let previous, previous.processIdentifier != pid, previous.bundleIdentifier != Bundle.main.bundleIdentifier {
            previous.activate()
        }
    }

    /// Static texts (and the full-path tooltips the desktop puts on shortened ones) in a window.
    static func texts(in win: AXUIElement) -> [String] {
        var out: [String] = []
        var queue: [(AXUIElement, Int)] = [(win, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 8000 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            for name in [kAXValueAttribute, kAXTitleAttribute, kAXHelpAttribute, kAXDescriptionAttribute] {
                if let t = UIRetry.attr(el, name) as? String, !t.isEmpty { out.append(t) }
            }
            if depth < 40, let kids = UIRetry.attr(el, kAXChildrenAttribute) as? [AnyObject] {
                for k in kids { queue.append((k as! AXUIElement, depth + 1)) }
            }
        }
        return out
    }

    static func buttons(in win: AXUIElement) -> [Button] {
        var out: [Button] = []
        var queue: [(AXUIElement, Int)] = [(win, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 8000 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            if (UIRetry.attr(el, kAXRoleAttribute) as? String) == kAXButtonRole as String {
                let title = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
                    .lazy.compactMap { UIRetry.attr(el, $0) as? String }.first { !$0.isEmpty } ?? ""
                var y: CGFloat = 0
                if let v = UIRetry.attr(el, kAXPositionAttribute) {
                    var p = CGPoint.zero
                    AXValueGetValue(v as! AXValue, .cgPoint, &p)
                    y = p.y
                }
                if !title.isEmpty { out.append(Button(el: el, title: title, y: y)) }
            }
            if depth < 40, let kids = UIRetry.attr(el, kAXChildrenAttribute) as? [AnyObject] {
                for k in kids { queue.append((k as! AXUIElement, depth + 1)) }
            }
        }
        return out
    }
}
