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
}
