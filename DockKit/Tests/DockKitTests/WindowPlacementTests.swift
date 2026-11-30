import XCTest
import AppKit
@testable import DockKit

/// Window placement: a restored frame is moved onto a live screen when its
/// display is gone or it is unreachable. Pure geometry, no windows.
@MainActor final class WindowPlacementTests: XCTestCase {
    let primary = DockScreenInfo(
        id: "P",
        frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
        visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1085))
    let right = DockScreenInfo(
        id: "R",
        frame: CGRect(x: 1728, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 1728, y: 0, width: 1920, height: 1055))

    private func place(_ frame: CGRect, _ id: String?) -> CGRect {
        DockWindowPlacement.placedFrame(for: frame, savedScreenId: id, screens: [primary, right])
    }

    func testFrameOnLiveSavedScreenIsKept() {
        let f = CGRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertEqual(place(f, "P"), f)
    }

    func testWindowSpanningTwoLiveScreensIsKept() {
        let f = CGRect(x: 1500, y: 200, width: 600, height: 400)
        XCTAssertEqual(place(f, "P"), f)
    }

    func testMissingDisplayFrameMovesOntoPrimary() {
        let placed = place(CGRect(x: 5000, y: 300, width: 800, height: 600), "GONE")
        XCTAssertTrue(primary.visibleFrame.contains(placed))
        XCTAssertEqual(placed.size, CGSize(width: 800, height: 600))
    }

    func testMissingDisplayFrameMovesOntoLargestOverlap() {
        let placed = place(CGRect(x: 3500, y: 300, width: 800, height: 600), "GONE")
        XCTAssertTrue(right.visibleFrame.contains(placed))
        XCTAssertEqual(placed.size, CGSize(width: 800, height: 600))
    }

    func testMissingDisplayFrameFullyOnLiveScreenIsKept() {
        let f = CGRect(x: 200, y: 200, width: 500, height: 400)
        XCTAssertEqual(place(f, "GONE"), f)
    }

    func testOffScreenFrameOnLiveSavedScreenIsClampedOntoIt() {
        let placed = place(CGRect(x: 1800, y: -3000, width: 800, height: 600), "R")
        XCTAssertTrue(right.visibleFrame.contains(placed))
    }

    func testOversizedFrameShrinksToVisibleFrame() {
        let placed = place(CGRect(x: 0, y: 0, width: 4000, height: 3000), "GONE")
        // The decided rule picks the largest overlap: here the right screen's
        // visible area (1920x1055) beats the primary's (1728x1085).
        XCTAssertEqual(placed, right.visibleFrame)
    }

    func testPartlyOffScreenWithVisibleTitleBarIsKept() {
        let f = CGRect(x: 100, y: -500, width: 800, height: 600)
        XCTAssertEqual(place(f, "P"), f)
    }

    func testNoScreensReturnsFrame() {
        let f = CGRect(x: -9000, y: 9000, width: 800, height: 600)
        XCTAssertEqual(DockWindowPlacement.placedFrame(for: f, savedScreenId: "P", screens: []), f)
    }

    func testNilScreenIdUnreachableFrameIsClamped() {
        let placed = place(CGRect(x: -5000, y: -5000, width: 800, height: 600), nil)
        XCTAssertTrue(primary.visibleFrame.contains(placed))
    }
}
