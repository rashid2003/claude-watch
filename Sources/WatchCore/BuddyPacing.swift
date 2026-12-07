import Foundation
import WatchProtocol

/// How often the buddy redraws and moves, so it costs next to nothing while nothing happens.
/// The screen pet used to redraw at the display's refresh rate (up to 120 Hz) and move its window
/// 30 times a second even while asleep; the Dock and menu bar copies redrew at 12 and 8 fps.
public enum BuddyPacing {
    /// Seconds between frames of the screen pet's animation. Each frame costs the main thread a few
    /// milliseconds (SwiftUI, Core Animation commit, GPU submit), so: 30 fps while something happens,
    /// 6 fps asleep (it only breathes and lets "z"s drift up; most of the day is spent here).
    public static func petFrame(_ mood: BuddyMood) -> TimeInterval { mood == .sleeping ? 1.0 / 6 : 1.0 / 30 }

    /// Seconds between redraws of the Dock tile (the menu bar item uses `menuBarFrame`).
    public static func dockFrame(_ mood: BuddyMood) -> TimeInterval { mood == .sleeping ? 1.0 / 4 : 1.0 / 12 }

    public static func menuBarFrame(_ mood: BuddyMood) -> TimeInterval { mood == .sleeping ? 1.0 / 4 : 1.0 / 8 }

    /// Whether the screen pet's window has to move every frame: while it walks (busy, walking on), or
    /// while it eases back home from where the walk left it.
    public static func petMoves(mood: BuddyMood, walks: Bool, offset: Double) -> Bool {
        (mood == .busy && walks) || abs(offset) >= 0.3
    }
}
