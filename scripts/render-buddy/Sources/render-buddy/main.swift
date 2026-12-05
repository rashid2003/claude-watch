// Renders WatchProtocol.BuddyView, exactly as the app draws it, into sprite sheets for the website.
//
//   render-buddy sheets <dir>      one horizontal PNG strip per style × mood, plus frames.json
//   render-buddy compare <png>     a native grid of the frames Tests/website/buddy-poses.html shows
//   render-buddy bubbles <png>     the Mac pet's speech bubbles, to match the website's against
//   render-buddy seams             how far each loop's last frame is from its first
//
// BuddyView is deterministic in `t`, so frame i of a sheet is BuddyView(t: t0 + i * L / n).
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import WatchProtocol

/// One loop per mood: `L` seconds in `n` frames (fps = n / L), starting at `t0`.
/// The moods mix periods that share no short common multiple (sin(1.3t) against sin(7t), confetti
/// falling every 10/9 s against a 6 rad/s hop…), so these are chosen by hand, term by term
/// (see `seams` for the check):
/// - sleeping: 4 s = two z cycles and ~one breath; the 2° sway turns round at upright.
/// - busy: three steps (3 × 2π/7). The seam sits on the peak of the slow eye drift sin(1.3t) and of
///   Bolt's antenna sin(3t), where both stand still, and has one blink in the middle.
/// - needsYou: π s. Hop, waving arm and Bolt's glow repeat exactly; lean, "!" pulse and antenna are
///   at zero there and simply turn round.
/// - celebrating: π/3 s = two hops, exact for body and arms; the confetti is off by ~4 units.
/// - error: 5/3 s = two sweat drops; the shake is fast enough that its 0.08-cycle slip is invisible.
struct Loop { var mood: BuddyMood; var web: String; var L: Double; var n: Int; var t0: Double }
let loops: [Loop] = [
    Loop(mood: .sleeping, web: "sleeping", L: 4, n: 60, t0: 0),
    Loop(mood: .busy, web: "busy", L: 3 * 2 * .pi / 7, n: 64, t0: 2.3),
    Loop(mood: .needsYou, web: "needsyou", L: .pi, n: 75, t0: 0),
    Loop(mood: .celebrating, web: "celebrating", L: .pi / 3, n: 25, t0: 0),
    Loop(mood: .error, web: "error", L: 5.0 / 3, n: 40, t0: 0.738),
]
let styles: [(BuddyStyle, String)] = [(.blobby, "blobby"), (.pixel, "pixel"), (.bot, "bolt")]

@MainActor func frame(_ style: BuddyStyle, _ mood: BuddyMood, t: Double, px: Int, speed: Double = 1,
                      left: Bool = false) -> CGImage {
    let r = ImageRenderer(content: BuddyView(style: style, mood: mood, t: t, speed: speed, facingLeft: left)
        .frame(width: 100, height: 100))
    r.scale = CGFloat(px) / 100
    r.isOpaque = false
    return r.cgImage!
}

func canvas(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func writePNG(_ img: CGImage, _ path: String) {
    let url = URL(fileURLWithPath: path) as CFURL
    let d = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil)
    precondition(CGImageDestinationFinalize(d), "could not write \(path)")
}

@MainActor func sheets(_ dir: String, px: Int) throws {
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    var lines: [String] = []
    for (style, name) in styles {
        for lp in loops {
            let ctx = canvas(px * lp.n, px)
            for i in 0..<lp.n {
                let img = frame(style, lp.mood, t: lp.t0 + Double(i) * lp.L / Double(lp.n), px: px)
                ctx.draw(img, in: CGRect(x: i * px, y: 0, width: px, height: px))
            }
            writePNG(ctx.makeImage()!, "\(dir)/\(name)-\(lp.web).png")
            lines.append(String(format: "  \"%@-%@\": {\"frames\": %d, \"fps\": %.4f, \"seconds\": %.4f, \"size\": %d}",
                                name, lp.web, lp.n, Double(lp.n) / lp.L, lp.L, px))
        }
    }
    try ("{\n" + lines.joined(separator: ",\n") + "\n}\n").write(toFile: "\(dir)/frames.json", atomically: true, encoding: .utf8)
}

/// The cells of Tests/website/buddy-poses.html, at frame `k` of each sheet, natively.
/// Poses here are what the web player does with them: walk = busy frames, wave = celebrating frames.
@MainActor func compare(_ out: String, px: Int, k: Int) {
    let cells: [(BuddyMood, Bool)] = [(.busy, false), (.busy, true), (.busy, false), (.busy, false),
                                      (.celebrating, false), (.needsYou, false), (.sleeping, false), (.error, false)]
    let pad = 20, gap = 18, cell = 110, rowH = cell + 18 + 18
    let w = pad * 2 + cells.count * cell + (cells.count - 1) * gap, h = pad * 2 + styles.count * rowH
    let ctx = canvas(w * px / 100, h * px / 100)
    ctx.scaleBy(x: CGFloat(px) / 100, y: CGFloat(px) / 100)
    ctx.setFillColor(CGColor(red: 0x0d / 255, green: 0x0c / 255, blue: 0x10 / 255, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    for (r, (style, _)) in styles.enumerated() {
        for (c, (mood, left)) in cells.enumerated() {
            let lp = loops.first { $0.mood == mood }!
            let img = frame(style, mood, t: lp.t0 + Double(k % lp.n) * lp.L / Double(lp.n), px: cell * px / 100, left: left)
            let x = pad + c * (cell + gap), yTop = pad + r * rowH
            ctx.draw(img, in: CGRect(x: x, y: h - yTop - cell, width: cell, height: cell))
        }
    }
    writePNG(ctx.makeImage()!, out)
}

/// The Mac pet's speech bubble, copied from Sources/ClaudeWatch/Buddy/BuddyPet.swift (BubbleView,
/// Triangle) to check the website's .cmp-note against: same notes as companion-core.js.
struct Bubble: View {
    var title: String, subtitle: String, color: Color
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .bold, design: .rounded)).lineLimit(1)
                Text(subtitle).font(.system(size: 10, weight: .medium, design: .rounded)).opacity(0.85).lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .frame(maxWidth: 190)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(color.gradient))
            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            Tail().fill(color).frame(width: 14, height: 7)
        }
        .padding(.bottom, 2)
    }
}
struct Tail: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(); p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.closeSubpath(); return p
    }
}

@MainActor func bubbles(_ out: String) {
    let notes: [(BuddyMood, String, String)] = [(.needsYou, "acme", "5-hour cap in ~30 min"),
                                                (.celebrating, "Acme is free again", "resuming 3 chats"),
                                                (.error, "ios pairing flow", "limit hit again, back in queue"),
                                                (.busy, "Working", "3 chats")]
    let r = ImageRenderer(content: HStack(alignment: .bottom, spacing: 24) {
        ForEach(notes, id: \.1) { Bubble(title: $0.1, subtitle: $0.2, color: BuddyPalette.accent($0.0)).frame(width: 210) }   // the pet panel is 210 wide
    }.padding(20).background(Color(red: 0x0d / 255, green: 0x0c / 255, blue: 0x10 / 255)))
    r.scale = 2
    writePNG(r.cgImage!, out)
}

// MARK: checks

func pixels(_ img: CGImage, _ px: Int) -> [UInt8] {
    let ctx = canvas(px, px)
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: px, height: px))
    let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: p, count: px * px * 4))
}

func diff(_ a: [UInt8], _ b: [UInt8]) -> Double {
    var s = 0
    for i in 0..<a.count { s += abs(Int(a[i]) - Int(b[i])) }
    return Double(s)
}

/// How big each sheet's wrap (last frame back to frame 0) is, next to its ordinary frame steps:
/// a ratio near or below 1 means the loop point can't be told from any other frame.
@MainActor func seams() {
    let px = 100
    for (style, name) in styles {
        for lp in loops {
            let f = (0...lp.n).map { pixels(frame(style, lp.mood, t: lp.t0 + Double($0) * lp.L / Double(lp.n), px: px), px) }
            let steps = (0..<lp.n - 1).map { diff(f[$0], f[$0 + 1]) }
            let mean = steps.reduce(0, +) / Double(steps.count)
            let wrap = diff(f[lp.n - 1], f[0])
            print(String(format: "%-20@ wrap/mean step %.2f  (max step/mean %.2f)", "\(name)-\(lp.web)" as NSString,
                         wrap / mean, steps.max()! / mean))
        }
    }
}

// MARK: main

let args = CommandLine.arguments
MainActor.assumeIsolated {
    switch args.dropFirst().first {
    case "sheets": try! sheets(args[2], px: args.count > 3 ? Int(args[3])! : 200)
    case "compare": compare(args[2], px: 100, k: args.count > 3 ? Int(args[3])! : 0)
    case "seams": seams()
    case "bubbles": bubbles(args[2])
    default: print("usage: render-buddy sheets <dir> [px] | compare <png> [frame] | seams | bubbles <png>"); exit(2)
    }
}
