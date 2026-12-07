import XCTest
import SwiftUI
@testable import WatchProtocol

final class BuddyArtTests: XCTestCase {
    /// The pixel critter is drawn from four prebuilt paths; they must cover exactly the cells of its
    /// grid, with the feet (rows 12+) split by side so they can swing.
    func testPixelCellsCoverTheGrid() {
        let u: CGFloat = 5
        let cells = BuddyArt.PixelCells(BuddyArt.pixelBody, unit: u)
        var body = 0, shade = 0, footL = 0, footR = 0
        for (r, row) in BuddyArt.pixelBody.enumerated() {
            for (col, ch) in row.enumerated() where ch == "O" {
                let mid = CGPoint(x: (CGFloat(col) + 0.5) * u, y: (CGFloat(r) + 0.5) * u)
                if r >= 12 {
                    if col < 8 { footL += 1; XCTAssertTrue(cells.footL.contains(mid)) } else { footR += 1; XCTAssertTrue(cells.footR.contains(mid)) }
                } else if r >= 10 || col == 1 || col == 14 {
                    shade += 1; XCTAssertTrue(cells.shade.contains(mid)); XCTAssertFalse(cells.body.contains(mid))
                } else {
                    body += 1; XCTAssertTrue(cells.body.contains(mid)); XCTAssertFalse(cells.shade.contains(mid))
                }
            }
        }
        XCTAssertGreaterThan(body, 50)
        XCTAssertEqual(footL, 3); XCTAssertEqual(footR, 3)
        XCTAssertFalse(cells.body.contains(CGPoint(x: 0.5 * u, y: 0.5 * u)), "empty cells stay empty")
    }

    /// Draws a frame with Core Graphics (y down, as the Mac's views use it) into a bitmap.
    func render(_ style: BuddyStyle, _ mood: BuddyMood, size: Int = 200, t: Double = 1.3) -> CGContext {
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1)
        var c = CGBuddyCanvas(ctx)
        BuddyArt.render(&c, size: CGSize(width: size, height: size), style: style, mood: mood, t: t)
        if let dir = ProcessInfo.processInfo.environment["SW_BUDDY_PNG"], let img = ctx.makeImage(),
           let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(dir)/\(style)-\(mood).png") as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
        }
        return ctx
    }

    func alpha(_ ctx: CGContext, x: Int, y: Int) -> UInt8 {   // y counted from the top
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return p[y * ctx.bytesPerRow + x * 4 + 3]
    }

    func testCoreGraphicsDrawsEveryStyleAndMood() {
        for style in BuddyStyle.allCases {
            for mood in BuddyMood.allCases {
                let ctx = render(style, mood)
                var painted = 0
                for y in stride(from: 0, to: 200, by: 4) { for x in stride(from: 0, to: 200, by: 4) where alpha(ctx, x: x, y: y) > 0 { painted += 1 } }
                XCTAssertGreaterThan(painted, 200, "\(style) \(mood) draws a body")
                XCTAssertEqual(alpha(ctx, x: 2, y: 198), 0, "\(style) \(mood): corners stay clear")
                // Drawn y down: the body sits in the lower half, the ground shadow at the very bottom.
                XCTAssertGreaterThan(alpha(ctx, x: 100, y: 120), 0, "\(style) \(mood) upright")
            }
        }
    }

    func testSleepingZsAreDrawn() {
        // The z's drift up and right of the head (x 70-84, y 14-34 in the 100-point design box).
        let ctx = render(.blobby, .sleeping, t: 0.2)
        var painted = 0
        for y in 20..<80 { for x in 130..<190 where alpha(ctx, x: x, y: y) > 0 { painted += 1 } }
        XCTAssertGreaterThan(painted, 20)
    }
}
