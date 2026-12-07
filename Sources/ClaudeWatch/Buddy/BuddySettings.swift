import SwiftUI
import WatchCore

/// The "buddy" section of Settings: where it lives, which character, and a way to see every mood.
struct BuddySettingsSection: View {
    @ObservedObject private var prefs = BuddyPrefs.shared

    var body: some View {
        Section {
            Toggle("On the screen", isOn: $prefs.showPet)
            Toggle("In the Dock icon", isOn: $prefs.showDock)
            Toggle("In the menu bar", isOn: $prefs.showMenuBar)
            Toggle("Walks around while chats work", isOn: $prefs.walks).disabled(!prefs.showPet)
            Toggle("Speech bubble with the chat name", isOn: $prefs.showBubble).disabled(!prefs.showPet)
            Toggle("Celebrates when a chat finishes", isOn: $prefs.celebrates)
            Picker("Terminal chats open in", selection: $prefs.terminalOpensIn) {
                Text("Their terminal tab").tag(OpenTarget.native)
                Text("Session Watch").tag(OpenTarget.sessionWatch)
            }
            Picker("Claude app chats open in", selection: $prefs.desktopOpensIn) {
                Text("Their Claude app window").tag(OpenTarget.native)
                Text("Session Watch").tag(OpenTarget.sessionWatch)
            }
            if !BuddyController.shared.state.ignored.isEmpty {
                LabeledContent("Ignored chats") {
                    Button("Stop ignoring \(BuddyController.shared.state.ignored.count)") { prefs.unignoreAll() }
                }
            }
            LabeledContent("Size") {
                Slider(value: $prefs.scale, in: 0.7...1.6).frame(width: 170)
            }.disabled(!prefs.showPet)
            HStack(spacing: 10) {
                ForEach(BuddyStyle.allCases) { s in
                    Button { prefs.style = s } label: {
                        VStack(spacing: 2) {
                            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
                                BuddyView(style: s, mood: prefs.preview ?? .busy, t: tl.date.timeIntervalSinceReferenceDate)
                                    .frame(width: 64, height: 64)
                            }
                            Text(s.title).font(.caption)
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 10)
                            .fill(prefs.style == s ? Color.accentColor.opacity(0.2) : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke(prefs.style == s ? Color.accentColor : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            LabeledContent("Preview a mood") {
                Picker("", selection: $prefs.preview) {
                    Text("Follow my chats").tag(BuddyMood?.none)
                    ForEach(BuddyMood.allCases, id: \.self) { Text($0.title).tag(BuddyMood?.some($0)) }
                }.labelsHidden().frame(width: 170)
            }
        } header: { Text("BUDDY") } footer: {
            Text("A little friend that shows if your chats are working or need you. Click it to open the chat that needs you, where the pickers above say (also for Mac notifications). Hover its bubble and press × to ignore a chat until it changes; right-click for everything that needs action. The Dock icon needs “Show in Dock”.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
