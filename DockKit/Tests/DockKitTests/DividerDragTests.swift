import XCTest
import AppKit
@testable import DockKit

@MainActor final class DividerDragTests: DockKitTestCase {
    private func twoUp() -> (window: DockWindow, split: DockSplitViewController, root: Panel) {
        let p = makePanels("A", "B")
        func tabs(_ t: TestPanel) -> Panel { Panel(content: .group(PanelGroup(children: [t.tab], style: .tabs))) }
        var root = Panel(content: .group(PanelGroup(children: [tabs(p[0]), tabs(p[1])], axis: .horizontal,
                                                     proportions: [0.5, 0.5], style: .split)))
        root.isTopLevelWindow = true
        root.frame = frame(slot: 1, size: NSSize(width: 900, height: 600))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        let window = self.window(containing: p[0])!
        return (window, window.rootViewController as! DockSplitViewController, root)
    }

    private func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    func testDividerDragReportsBeginAndEndToTheDelegate() {
        let t = twoUp()
        let sv = t.split.splitView
        let first = sv.arrangedSubviews[0].frame
        let second = sv.arrangedSubviews[1].frame
        let centre = NSPoint(x: (first.maxX + second.minX) / 2, y: sv.bounds.midY)
        let inWindow = sv.convert(centre, to: nil)
        let down = mouseEvent(.leftMouseDown, at: inWindow, in: t.window)
        let up = mouseEvent(.leftMouseUp, at: inWindow, in: t.window)
        // The mouse up is queued first so super.mouseDown's tracking loop ends.
        NSApp.postEvent(up, atStart: false)
        sv.mouseDown(with: down)
        spin()
        XCTAssertEqual(delegate.dividerDrags.map(\.event), ["begin", "end"])
        for drag in delegate.dividerDrags {
            XCTAssertEqual(drag.groupId, t.root.id)
            XCTAssertEqual(drag.dividerIndex, 0)
            XCTAssertEqual(drag.windowId, t.window.windowId)
        }
    }

    /// A real mouseDown at `inWindow` with the mouse-up queued first; returns once super's tracking loop ended.
    private func click(_ sv: NSSplitView, at inWindow: NSPoint, in window: NSWindow) {
        NSApp.postEvent(mouseEvent(.leftMouseUp, at: inWindow, in: window), atStart: false)
        sv.mouseDown(with: mouseEvent(.leftMouseDown, at: inWindow, in: window))
        spin()
    }

    private func gapCentre(_ sv: NSSplitView, _ i: Int) -> NSPoint {
        let a = sv.arrangedSubviews[i].frame, b = sv.arrangedSubviews[i + 1].frame
        return sv.convert(NSPoint(x: (a.maxX + b.minX) / 2, y: sv.bounds.midY), to: nil)
    }

    private func tabs(_ t: TestPanel) -> Panel { Panel(content: .group(PanelGroup(children: [t.tab], style: .tabs))) }

    func testSecondDividerOfThreeReportsIndexOne() {
        let p = makePanels("A", "B", "C")
        var root = Panel(content: .group(PanelGroup(children: p.map(tabs), axis: .horizontal,
                                                     proportions: [0.3, 0.3, 0.4], style: .split)))
        root.isTopLevelWindow = true
        root.frame = frame(slot: 1, size: NSSize(width: 900, height: 600))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        let window = self.window(containing: p[0])!
        let split = window.rootViewController as! DockSplitViewController
        click(split.splitView, at: gapCentre(split.splitView, 1), in: window)
        XCTAssertEqual(delegate.dividerDrags.map(\.event), ["begin", "end"])
        XCTAssertEqual(delegate.dividerDrags.map(\.dividerIndex), [1, 1])
        XCTAssertEqual(delegate.dividerDrags.map(\.groupId), [root.id, root.id])
    }

    func testNestedSplitDividerReportsTheInnerSplitsGroupId() {
        let p = makePanels("A", "B", "C")
        let inner = Panel(content: .group(PanelGroup(children: [tabs(p[1]), tabs(p[2])], axis: .vertical,
                                                      proportions: [0.5, 0.5], style: .split)))
        var root = Panel(content: .group(PanelGroup(children: [tabs(p[0]), inner], axis: .horizontal,
                                                     proportions: [0.5, 0.5], style: .split)))
        root.isTopLevelWindow = true
        root.frame = frame(slot: 1, size: NSSize(width: 900, height: 600))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        let window = self.window(containing: p[0])!
        let outer = window.rootViewController as! DockSplitViewController
        let innerVC = outer.splitViewItems[1].viewController as! DockSplitViewController
        let a = innerVC.splitView.arrangedSubviews[0].frame, b = innerVC.splitView.arrangedSubviews[1].frame
        let point = innerVC.splitView.convert(NSPoint(x: innerVC.splitView.bounds.midX, y: (a.maxY + b.minY) / 2), to: nil)
        click(innerVC.splitView, at: point, in: window)
        XCTAssertEqual(delegate.dividerDrags.map(\.event), ["begin", "end"])
        XCTAssertEqual(delegate.dividerDrags.map(\.groupId), [inner.id, inner.id])
        XCTAssertEqual(delegate.dividerDrags.map(\.dividerIndex), [0, 0])
    }

    func testClickInsideAPaneReportsNothingAndReturns() {
        let t = twoUp()
        let sv = t.split.splitView
        let inPane = sv.convert(NSPoint(x: sv.arrangedSubviews[0].frame.midX, y: sv.bounds.midY), to: nil)
        NSApp.postEvent(mouseEvent(.leftMouseUp, at: inPane, in: t.window), atStart: false)
        sv.mouseDown(with: mouseEvent(.leftMouseDown, at: inPane, in: t.window))
        spin()
        XCTAssertTrue(delegate.dividerDrags.isEmpty)
        // Observed: off a divider, NSSplitView's super.mouseDown does not run a tracking loop, so the
        // queued mouse-up is still pending (the call returned without consuming it). Drain it so it
        // can't leak into later tests.
        XCTAssertNotNil(NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true))
    }

    func testDividerDragEndIsReportedEvenIfTheSplitLeftTheWindowDuringTheDrag() {
        let t = twoUp()
        NotificationCenter.default.post(name: .dockDividerDragDidBegin, object: t.split,
                                        userInfo: ["groupId": t.root.id, "dividerIndex": 0])
        t.split.view.removeFromSuperview()
        XCTAssertNil(t.split.view.window)
        NotificationCenter.default.post(name: .dockDividerDragDidEnd, object: t.split,
                                        userInfo: ["groupId": t.root.id, "dividerIndex": 0])
        XCTAssertEqual(delegate.dividerDrags.map(\.event), ["begin", "end"])
        XCTAssertEqual(delegate.dividerDrags.last?.groupId, t.root.id)
        XCTAssertEqual(delegate.dividerDrags.last?.windowId, t.window.windowId)
    }

    func testDividerDragEndWithoutABeginIsNotForwarded() {
        let t = twoUp()
        NotificationCenter.default.post(name: .dockDividerDragDidEnd, object: t.split,
                                        userInfo: ["groupId": t.root.id, "dividerIndex": 0])
        XCTAssertTrue(delegate.dividerDrags.isEmpty)
    }

    func testAStaleBeginRecordDoesNotPairWithALaterDragThatFailedToBegin() {
        let t = twoUp()
        let info: [AnyHashable: Any] = ["groupId": t.root.id, "dividerIndex": 0]
        NotificationCenter.default.post(name: .dockDividerDragDidBegin, object: t.split, userInfo: info) // its end is lost
        t.split.view.removeFromSuperview()
        NotificationCenter.default.post(name: .dockDividerDragDidBegin, object: t.split, userInfo: info) // fails the window guard
        NotificationCenter.default.post(name: .dockDividerDragDidEnd, object: t.split, userInfo: info)
        XCTAssertEqual(delegate.dividerDrags.map(\.event), ["begin"], "an end was reported for a drag whose begin never was")
    }
}
