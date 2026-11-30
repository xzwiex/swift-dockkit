import XCTest
import AppKit
@testable import DockKit

@MainActor final class ReconcilerStructureTests: DockKitTestCase {
    private func tabs(_ p: [TestPanel], active: Int = 0) -> Panel {
        Panel(content: .group(PanelGroup(children: p.map(\.tab), activeIndex: active, style: .tabs)))
    }

    private func split(_ axis: SplitAxis, _ children: [Panel]) -> Panel {
        let n = CGFloat(children.count)
        return Panel(content: .group(PanelGroup(
            children: children, activeIndex: 0, axis: axis,
            proportions: Array(repeating: 1 / n, count: children.count), style: .split)))
    }

    private func topLevel(_ root: Panel) -> Panel {
        var r = root
        r.isTopLevelWindow = true
        r.frame = frame(slot: 1, size: NSSize(width: 900, height: 600))
        return r
    }

    private func makeNested() -> (window: DockWindow, a: Panel, y: Panel, ap: TestPanel, xp: TestPanel, yp: TestPanel) {
        let ps = makePanels("a", "x", "y")
        let A = tabs([ps[0]]), X = tabs([ps[1]]), Y = tabs([ps[2]])
        let root = topLevel(split(.horizontal, [A, split(.vertical, [X, Y])]))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        return (window(containing: ps[0])!, A, Y, ps[0], ps[1], ps[2])
    }

    private func splitItemIds(_ window: DockWindow) -> [UUID] {
        let split = window.rootViewController as! DockSplitViewController
        return split.splitViewItems.map { ($0.viewController as? DockTabGroupViewController)?.panel.id
            ?? ($0.viewController as! DockSplitViewController).nodeId }
    }

    private func assertCollapsed(_ n: (window: DockWindow, a: Panel, y: Panel, ap: TestPanel, xp: TestPanel, yp: TestPanel),
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(splitItemIds(n.window), [n.a.id, n.y.id], file: file, line: line)
        XCTAssertEqual(tabGroup(containing: n.xp)?.panel.id, n.a.id, file: file, line: line)
        assertConsistent(file: file, line: line)
    }

    func testSoleTabLeavingNestedSplitDoesNotCrash() {
        let n = makeNested()
        manager.updateLayout(manager.getLayout().movingChild(n.xp.panelId, toGroupId: n.a.id, at: 1))
        spin(0.2)
        assertCollapsed(n)
    }

    func testSoleTabDroppedOnAnotherGroupThroughDefaultDelegate() {
        let n = makeNested()
        let group = tabGroups(in: n.window).first { $0.panel.id == n.a.id }!
        group.tabBar(DockTabBarView(), didReceiveDroppedTab: dragInfo(n.xp), at: 1)
        spin(0.2)
        assertCollapsed(n)
    }

    func testReorderedSplitChildrenAreReorderedInViews() {
        let ps = makePanels("a", "b", "c")
        let A = tabs([ps[0]]), B = tabs([ps[1]]), C = tabs([ps[2]])
        let root = topLevel(split(.horizontal, [A, B, C]))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        let w = window(containing: ps[0])!
        var reordered = root
        guard case .group(var g) = reordered.content else { return XCTFail() }
        g.children = [C, A, B]
        reordered.content = .group(g)
        manager.updateLayout(DockLayout(panels: [reordered]))
        spin(0.2)
        XCTAssertEqual(splitItemIds(w), [C.id, A.id, B.id])
        XCTAssertEqual(manager.getLayout().panels[0].group?.children.map(\.id), [C.id, A.id, B.id])
        assertConsistent()
    }

    func testPanelsSurviveStructuralChangeWithoutRecreation() {
        let n = makeNested()
        let rootSplit = n.window.rootViewController as! DockSplitViewController
        let groupA = tabGroup(containing: n.ap)!
        let rootId = ObjectIdentifier(rootSplit), aId = ObjectIdentifier(groupA)
        manager.updateLayout(manager.getLayout().movingChild(n.xp.panelId, toGroupId: n.a.id, at: 1))
        spin(0.2)
        XCTAssertEqual(ObjectIdentifier(n.window.rootViewController!), rootId)
        XCTAssertEqual(ObjectIdentifier(tabGroup(containing: n.xp)!), aId)
        for p in [n.ap, n.xp, n.yp] {
            XCTAssertTrue(p.panelViewController.view.window === n.window, "\(p.panelTitle) not in the window")
        }
        XCTAssertTrue(n.ap.panelViewController.parent === groupA)
        XCTAssertTrue(n.xp.panelViewController.parent === groupA)
        XCTAssertTrue(n.yp.panelViewController.parent === tabGroup(containing: n.yp))
        // Y's tab group is re-created when the inner split collapses into the root; its panel is not.
    }

    func testReorderKeepsModelProportionsMatchingViews() {
        let ps = makePanels("a", "b", "c")
        let A = tabs([ps[0]]), B = tabs([ps[1]]), C = tabs([ps[2]])
        var root = topLevel(split(.horizontal, [A, B, C]))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        let w = window(containing: ps[0])!
        let splitVC = w.rootViewController as! DockSplitViewController
        let total = splitVC.splitView.bounds.width
        splitVC.splitView.setPosition(0.2 * total, ofDividerAt: 0)
        splitVC.splitView.setPosition(0.5 * total, ofDividerAt: 1)
        spin(0.2)

        guard case .group(var g) = root.content else { return XCTFail() }
        g.children = [C, A, B]
        g.proportions = [0.5, 0.2, 0.3]
        root.content = .group(g)
        manager.updateLayout(DockLayout(panels: [root]))

        func check(_ when: String) {
            let model = splitVC.panel.group!.proportions
            let sum = splitVC.splitViewItems.map { $0.viewController.view.frame.width }.reduce(0, +)
            let views = splitVC.splitViewItems.map { $0.viewController.view.frame.width / sum }
            XCTAssertEqual(model.count, views.count, when)
            for (m, v) in zip(model, views) { XCTAssertEqual(m, v, accuracy: 0.01, "\(when): model \(model) views \(views)") }
        }
        check("after updateLayout")
        spin(0.2)
        check("after spin")
    }
}
