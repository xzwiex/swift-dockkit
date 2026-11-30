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

    // MARK: - Physical swipe

    /// One trackpad scroll event for the group's view: CGEvent phases are began 1, changed 2, ended 4, cancelled 8.
    private func scroll(_ phase: Int64, _ delta: Int32) throws {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: delta, wheel3: 0))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        group.view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cg)))
    }

    func testAPhysicalSwipeShowsNeighboursWhileActiveAndOnlyTheActiveTabAfter() throws {
        open()
        try scroll(1, -4)
        try scroll(2, -4)
        XCTAssertTrue(group.isCarouselMoving)
        XCTAssertTrue(group.isTabContentShown(abc[0].panelId), "the left neighbour shows while the gesture is active")
        XCTAssertTrue(group.isTabContentShown(abc[1].panelId))
        XCTAssertTrue(group.isTabContentShown(abc[2].panelId), "the right neighbour shows while the gesture is active")
        try scroll(4, 0)
        settle(group)
        XCTAssertFalse(group.isCarouselMoving)
        let active = group.activeChild?.id
        for p in abc { XCTAssertEqual(group.isTabContentShown(p.panelId), p.panelId == active, "\(p.panelTitle) after the swipe") }
    }

    func testACancelledPhysicalSwipeEndsTheGesture() throws {
        open()
        try scroll(1, -4)
        try scroll(2, -4)
        XCTAssertTrue(group.isCarouselMoving)
        try scroll(8, 0) // cancelled, no momentum
        settle(group, max: 2)
        XCTAssertFalse(group.isCarouselMoving, "a cancelled swipe left the carousel moving")
        let active = group.activeChild?.id
        for p in abc { XCTAssertEqual(group.isTabContentShown(p.panelId), p.panelId == active, "\(p.panelTitle) after the cancel") }
    }

    // MARK: - Visibility reports

    func testInitialVisibilityIsReportedForActiveAndInactiveTabs() {
        open()
        XCTAssertEqual(abc[1].visibility, [true])
        XCTAssertEqual(abc[0].visibility, [false])
        XCTAssertEqual(abc[2].visibility, [false])
    }

    func testTabSwitchReportsVisibilityChanges() {
        open()
        group.selectTab(at: 2)
        XCTAssertEqual(abc[2].visibility, [false, true], "the target shows as the carousel starts")
        XCTAssertEqual(abc[0].visibility, [false, true], "neighbours show while the carousel moves")
        settle(group)
        XCTAssertEqual(abc[1].visibility, [true, false])
        XCTAssertEqual(abc[2].visibility, [false, true])
        XCTAssertEqual(abc[0].visibility, [false, true, false], "and hide again when it settles")
    }

    func testNoDuplicateVisibilityReports() {
        open()
        group.selectTab(at: 2)
        settle(group)
        group.inactiveTabContent = .live
        group.inactiveTabContent = .detached
        group.inactiveTabContent = .hidden
        group.selectTab(at: 0)
        settle(group)
        group.view.needsLayout = true
        group.view.layoutSubtreeIfNeeded()
        for p in abc {
            XCTAssertFalse(zip(p.visibility, p.visibility.dropFirst()).contains { $0 == $1 }, "\(p.panelTitle): \(p.visibility)")
        }
    }

    func testInactiveTabContentModeChangeReportsVisibility() {
        open()
        group.inactiveTabContent = .live
        XCTAssertEqual(abc[0].visibility, [false, true], "docked panels report true under .live")
        XCTAssertEqual(abc[2].visibility, [false, true])
        XCTAssertEqual(abc[1].visibility, [true])
        group.inactiveTabContent = .detached
        XCTAssertEqual(abc[0].visibility, [false, true, false])
    }

    func testRemovedPanelReportsHidden() {
        open()
        XCTAssertEqual(abc[1].visibility, [true])
        manager.removePanel(abc[1].panelId)
        spin(0.2)
        XCTAssertEqual(abc[1].visibility, [true, false])
    }

    func testRemovingATabReportsItHidden() {
        open()
        group.removeTab(withId: abc[1].panelId)
        XCTAssertEqual(abc[1].visibility, [true, false])
        XCTAssertEqual(abc[0].visibility, [false], "the others are untouched")
    }

    func testMovedInactiveTabReportsHidden() {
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
        XCTAssertEqual(ps[0].visibility, [true])
        manager.updateLayout(manager.getLayout().movingChild(ps[0].panelId, toGroupId: cGroup.id, at: 1))
        spin(0.2)
        XCTAssertEqual(ps[0].visibility, [true, false], "a visible panel moved in behind another tab")
        XCTAssertEqual(ps[2].visibility, [true])
    }

    // MARK: - Hidden wrappers are not resized

    func testHiddenTabsAreNotResizedByLayoutPassesAndShowAtTheCurrentSize() throws {
        open()
        let hiddenView = abc[0].panelViewController.view
        let before = hiddenView.frame
        let activeBefore = abc[1].panelViewController.view.frame
        var frame = window.frame
        frame.size.width += 160
        window.setFrame(frame, display: true)
        spin(0.2)
        XCTAssertGreaterThan(abc[1].panelViewController.view.frame.width, activeBefore.width, "the visible tab follows the window")
        XCTAssertEqual(hiddenView.frame, before, "a hidden tab was resized by a layout pass")

        group.selectTab(at: 0)
        settle(group)
        let clip = try XCTUnwrap(hiddenView.superview?.superview?.superview) // wrapper, content view, clip view
        XCTAssertTrue(group.isTabContentShown(abc[0].panelId))
        XCTAssertEqual(hiddenView.frame.size, clip.bounds.size, "a tab shows at its stale size")
    }

    // MARK: - Visibility when groups and windows go away

    func testClosingTheWindowReportsItsPanelsHidden() {
        open()
        XCTAssertEqual(abc[1].visibility, [true])
        manager.closeWindow(window.windowId)
        spin(0.2)
        XCTAssertEqual(abc[1].visibility.last, false)
    }

    func testUpdateLayoutDroppingAWindowReportsItsPanelsHidden() {
        open()
        let other = makePanels("x")
        openWindow(other, slot: 3)
        spin(0.2)
        let id = window.windowId
        var layout = manager.getLayout()
        layout.panels.removeAll { $0.id == id }
        manager.updateLayout(layout)
        spin(0.2)
        XCTAssertEqual(abc[1].visibility.last, false)
        XCTAssertEqual(other[0].visibility, [true], "the other window is untouched")
    }

    func testRemovingASoleTabGroupInASplitReportsItsPanelHidden() {
        let ps = makePanels("a", "b", "c", "d")
        func tabs(_ p: [TestPanel]) -> Panel {
            Panel(content: .group(PanelGroup(children: p.map(\.tab), activeIndex: 0, style: .tabs)))
        }
        var root = Panel(content: .group(PanelGroup(
            children: [tabs([ps[0], ps[1]]), tabs([ps[2]]), tabs([ps[3]])], activeIndex: 0, axis: .horizontal,
            proportions: [0.4, 0.3, 0.3], style: .split)))
        root.isTopLevelWindow = true
        root.frame = frame(slot: 1, size: NSSize(width: 900, height: 600))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        XCTAssertEqual(ps[2].visibility, [true])
        manager.updateLayout(manager.getLayout().removingChild(ps[2].panelId))
        spin(0.2)
        XCTAssertEqual(ps[2].visibility.last, false)
        XCTAssertEqual(ps[0].visibility, [true], "the group left is untouched")
    }

    func testDetachedThenLiveThenSelectingATabShowsItAtTheCurrentSize() throws {
        open()
        group.inactiveTabContent = .detached
        group.inactiveTabContent = .live
        group.selectTab(at: 2)
        settle(group)
        let view = abc[2].panelViewController.view
        let clip = try XCTUnwrap(view.superview?.superview?.superview)
        XCTAssertGreaterThan(clip.bounds.width, 0)
        XCTAssertEqual(view.frame.size, clip.bounds.size, "the re-attached wrapper was never sized")
    }
}
