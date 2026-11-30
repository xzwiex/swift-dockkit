import XCTest
import AppKit
@testable import DockKit

@MainActor final class InactiveTabTests: DockKitTestCase {
    private var abc: [TestPanel] = []
    private var window: DockWindow!
    private var group: DockTabGroupViewController!

    private func open(active: Int = 1) {
        abc = makePanels("a", "b", "c")
        window = openWindow(abc, slot: 0, active: active)
        spin(0.2)
        group = tabGroup(containing: abc[0])
    }

    private func isRendering(_ p: TestPanel) -> Bool {
        let v = p.panelViewController.view
        return !(v.isHiddenOrHasHiddenAncestor || v.window == nil)
    }

    private func settle(_ group: DockTabGroupViewController, max: TimeInterval = 1.0) {
        let deadline = Date(timeIntervalSinceNow: max)
        while group.isCarouselMoving && Date() < deadline { spin(0.02) }
        spin(0.05)
    }

    func testOnlyActiveTabIsShownByDefault() {
        open()
        XCTAssertTrue(isRendering(abc[1]))
        XCTAssertFalse(isRendering(abc[0]))
        XCTAssertFalse(isRendering(abc[2]))
    }

    func testSelectingATabShowsItAndHidesThePreviousOneAfterTheAnimation() {
        open()
        group.tabBar(DockTabBarView(), didSelectTabAt: 2)
        settle(group)
        XCTAssertTrue(isRendering(abc[2]))
        XCTAssertFalse(isRendering(abc[0]))
        XCTAssertFalse(isRendering(abc[1]))
    }

    func testWrappersAreShownWhileTheCarouselMoves() {
        open()
        group.selectTab(at: 2)
        XCTAssertTrue(group.isTabContentShown(abc[1].panelId))
        XCTAssertTrue(group.isTabContentShown(abc[2].panelId))
        settle(group)
        XCTAssertTrue(group.isTabContentShown(abc[2].panelId))
        XCTAssertFalse(group.isTabContentShown(abc[1].panelId))
        XCTAssertFalse(group.isTabContentShown(abc[0].panelId))
    }

    func testPanelsAreNotRecreatedOrReparentedAcrossSwitches() {
        open()
        let before = abc.map { (ObjectIdentifier($0.panelViewController), ObjectIdentifier($0.panelViewController.view)) }
        for target in [2, 0] {
            group.selectTab(at: target)
            settle(group)
        }
        for (i, p) in abc.enumerated() {
            XCTAssertEqual(ObjectIdentifier(p.panelViewController), before[i].0)
            XCTAssertEqual(ObjectIdentifier(p.panelViewController.view), before[i].1)
            XCTAssertTrue(p.panelViewController.parent === group, "\(p.panelTitle) lost its parent")
        }
    }

    func testDetachedModeRemovesInactiveWrappersFromTheHierarchy() {
        open()
        group.inactiveTabContent = .detached
        for i in [0, 2] {
            XCTAssertNil(abc[i].panelViewController.view.window)
            XCTAssertTrue(abc[i].panelViewController.parent === group)
            XCTAssertFalse(group.isTabContentShown(abc[i].panelId))
        }
        XCTAssertTrue(abc[1].panelViewController.view.window === window)
        group.selectTab(at: 0)
        XCTAssertTrue(abc[0].panelViewController.view.window === window, "shown while moving")
        settle(group)
        XCTAssertTrue(abc[0].panelViewController.view.window === window)
        XCTAssertNil(abc[1].panelViewController.view.window)
        assertConsistent()
    }

    func testLayoutInsideCommitCallbackKeepsOutgoingTabShownDuringAnimation() {
        open()
        // nonisolated(unsafe): the observer runs synchronously on the main thread, where the test uses `group` too.
        nonisolated(unsafe) let group = self.group!
        let observer = NotificationCenter.default.addObserver(
            forName: .dockActiveTabDidChange, object: group, queue: nil) { _ in
            // Posted synchronously on the main thread by selectTab.
            MainActor.assumeIsolated {
                group.view.needsLayout = true
                group.view.layoutSubtreeIfNeeded()
                group.viewDidLayout()
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        group.selectTab(at: 2)
        XCTAssertTrue(group.isTabContentShown(abc[1].panelId))
        XCTAssertTrue(group.isTabContentShown(abc[2].panelId))
        settle(group)
        XCTAssertTrue(group.isTabContentShown(abc[2].panelId))
        XCTAssertFalse(group.isTabContentShown(abc[1].panelId))
        XCTAssertFalse(group.isTabContentShown(abc[0].panelId))
    }

    func testLiveModeKeepsEveryTabRendering() {
        open()
        group.inactiveTabContent = .live
        for p in abc {
            XCTAssertTrue(p.panelViewController.view.window === window)
            XCTAssertFalse(p.panelViewController.view.isHiddenOrHasHiddenAncestor)
        }
    }

    func testInactiveTabMovedToAnotherGroupShowsWhenActivated() {
        let ps = makePanels("a", "b", "c")
        func tabs(_ p: [TestPanel], active: Int = 0) -> Panel {
            Panel(content: .group(PanelGroup(children: p.map(\.tab), activeIndex: active, style: .tabs)))
        }
        let aGroup = tabs([ps[0], ps[1]]), cGroup = tabs([ps[2]])
        var root = Panel(content: .group(PanelGroup(
            children: [aGroup, cGroup], activeIndex: 0, axis: .horizontal,
            proportions: [0.5, 0.5], style: .split)))
        root.isTopLevelWindow = true
        root.frame = frame(slot: 1, size: NSSize(width: 900, height: 600))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        manager.updateLayout(manager.getLayout().movingChild(ps[1].panelId, toGroupId: cGroup.id, at: 1))
        spin(0.2)
        manager.updateLayout(manager.getLayout().settingActiveChild(in: cGroup.id, to: 1))
        spin(0.3)
        XCTAssertTrue(isRendering(ps[1]), "moved tab not shown")
        XCTAssertFalse(isRendering(ps[2]))
        assertConsistent()
    }
}
