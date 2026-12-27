import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WatchBridge
import WatchCore

/// Adds the APNs key from its .p8 file: checked, kept in the Keychain and used at once.
struct PushKeySheet: View {
    let bridge: BridgeController
    @Environment(\.dismiss) private var dismiss
    @State private var file: URL?
    @State private var keyId = ""
    @State private var teamId = "6W5NJUTUCV"   // the team the iPhone app is signed by: the key must be its
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set up push").font(.title3.bold())
            Text("1. At developer.apple.com › Keys, make a key with Apple Push Notifications service (production) turned on.\n"
                 + "2. Download its .p8 file. Apple lets you download it only once.\n3. Choose the file here.")
                .fixedSize(horizontal: false, vertical: true)
            Link("Open developer.apple.com", destination: URL(string: "https://developer.apple.com/account/resources/authkeys/list")!)
            HStack {
                Button("Choose .p8 file…") { choose() }
                Text(file?.lastPathComponent ?? "none chosen").foregroundStyle(.secondary).lineLimit(1)
            }
            Form {
                TextField("Key ID", text: $keyId)
                TextField("Team ID", text: $teamId)
            }
            if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(file == nil || keyId.trimmingCharacters(in: .whitespaces).isEmpty || teamId.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "p8")].compactMap { $0 }
        guard p.runModal() == .OK, let u = p.url else { return }
        file = u
        problem = nil
        let name = u.deletingPathExtension().lastPathComponent   // AuthKey_ABC123DEFG
        if name.hasPrefix("AuthKey_") { keyId = String(name.dropFirst(8).prefix(10)) }
    }

    private func save() {
        guard let file, let pem = try? String(contentsOf: file, encoding: .utf8) else { problem = "Couldn't read that file"; return }
        let key = APNsKey(keyId: keyId.trimmingCharacters(in: .whitespaces), teamId: teamId.trimmingCharacters(in: .whitespaces),
                          pem: pem, topic: "dev.lajward.SessionWatch")
        guard (try? key.signingKey()) != nil else { problem = "That file isn't an APNs key"; return }
        guard key.save(access: KeychainSharing.access(label: "claude-watch APNs key \(key.keyId)")) else {
            problem = "macOS didn't let Session Watch save the key in the Keychain"
            return
        }
        bridge.pusher.use(key)
        bridge.sendTestPush()
        dismiss()
    }
}
