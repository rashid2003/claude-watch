import AppKit
import SwiftUI
import WatchCore
import WatchProtocol

/// The animated buddy as a plain layer-backed view drawn with Core Graphics. Each frame only marks
/// this view for display: no SwiftUI graph update, layout or constraint pass, which is what a
/// `TimelineView` + `Canvas` cost every frame (most of Session Watch's CPU while the pet was shown).
final class BuddyFrameView: NSView {
    var style: BuddyStyle = .blobby { didSet { if style != oldValue { needsDisplay = true } } }
    var mood: BuddyMood = .sleeping { didSet { if mood != oldValue { needsDisplay = true } } }
    var speed: Double = 1
    var facingLeft = false { didSet { if facingLeft != oldValue { needsDisplay = true } } }
    /// Seconds between frames; nil stops the animation (nobody can see it).
    var frameInterval: TimeInterval? { didSet { if frameInterval != oldValue { syncTimer() } } }
    /// Drawn behind the buddy (the Dock tile's rounded square).
    var background: ((inout CGBuddyCanvas, CGSize, BuddyMood) -> Void)?

    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }   // the art is drawn y down
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        var canvas = CGBuddyCanvas(cg)
        background?(&canvas, bounds.size, mood)
        BuddyArt.render(&canvas, size: bounds.size, style: style, mood: mood,
                        t: Date.timeIntervalSinceReferenceDate, speed: speed, facingLeft: facingLeft)
    }

    private func syncTimer() {
        timer?.invalidate(); timer = nil
        guard let frameInterval else { return }
        let t = Timer(timeInterval: frameInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsDisplay = true }
        }
        t.tolerance = frameInterval / 5   // lets macOS batch the wake-ups
        RunLoop.main.add(t, forMode: .common)   // keeps animating while a menu is open
        timer = t
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { timer?.invalidate(); timer = nil } else if timer == nil, frameInterval != nil { syncTimer() }
    }

    deinit { timer?.invalidate() }
}

/// `BuddyFrameView` inside SwiftUI (the screen pet).
struct BuddyFrame: NSViewRepresentable {
    var style: BuddyStyle, mood: BuddyMood, speed: Double, facingLeft: Bool
    var frameInterval: TimeInterval?

    func makeNSView(context: Context) -> BuddyFrameView { BuddyFrameView(frame: .zero) }

    func updateNSView(_ v: BuddyFrameView, context: Context) {
        v.style = style; v.mood = mood; v.speed = speed; v.facingLeft = facingLeft
        v.frameInterval = frameInterval
    }
}
