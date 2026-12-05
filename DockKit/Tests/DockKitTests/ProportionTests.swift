import XCTest
import AppKit
@testable import DockKit

@MainActor final class ProportionTests: DockKitTestCase {
    private func tabs(_ p: TestPanel) -> Panel {
        Panel(content: .group(PanelGroup(children: [p.tab], style: .tabs)))
    }

    private func split(_ axis: SplitAxis, _ children: [Panel], _ proportions: [CGFloat]) -> Panel {
        Panel(content: .group(PanelGroup(children: children, axis: axis, proportions: proportions, style: .split)))
    }

    private func topLevel(_ root: Panel, size: NSSize) -> Panel {
        var r = root
        r.isTopLevelWindow = true
        r.frame = frame(slot: 1, size: size)
        return r
    }

    private func rootSplit(_ window: DockWindow) -> DockSplitViewController {
        window.rootViewController as! DockSplitViewController
    }

    /// Item sizes along the split's axis as fractions of their sum.
    private func viewFractions(_ split: DockSplitViewController) -> [CGFloat] {
        let sizes = split.splitViewItems.map { item -> CGFloat in
            let f = item.viewController.view.frame
            return split.isVertical ? f.height : f.width
        }
        // isVertical is true for a .vertical axis (children stacked)
        let sum = sizes.reduce(0, +)
        return sizes.map { $0 / sum }
    }

    private func assertFractions(_ actual: [CGFloat], _ expected: [CGFloat], accuracy: CGFloat = 0.01,
                                 _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, what, file: file, line: line)
        for (a, e) in zip(actual, expected) {
            XCTAssertEqual(a, e, accuracy: accuracy, what, file: file, line: line)
        }
    }

    private func restoreTwo(_ proportions: [CGFloat] = [0.3, 0.7]) -> (window: DockWindow, panels: [TestPanel], root: Panel) {
        let p = makePanels("A", "B")
        let root = topLevel(split(.horizontal, [tabs(p[0]), tabs(p[1])], proportions), size: NSSize(width: 900, height: 500))
        manager.updateLayout(DockLayout(panels: [root]))
        return (window(containing: p[0])!, p, root)
    }

    func testRestoredProportionsReachModelAndViews() {
        let r = restoreTwo()
        spin(0.2)
        let model = manager.getLayout().panels[0].group!.proportions
        assertFractions(model, [0.3, 0.7], "model")
        assertFractions(viewFractions(rootSplit(r.window)), [0.3, 0.7], "views")
    }

    func testGetLayoutImmediatelyAfterUpdateLayoutReportsRequestedProportions() {
        _ = restoreTwo()
        assertFractions(manager.getLayout().panels[0].group!.proportions, [0.3, 0.7], accuracy: 0.001, "before spin")
        spin(0.2)
        assertFractions(manager.getLayout().panels[0].group!.proportions, [0.3, 0.7], "after spin")
    }

    func testRestoredNestedSplitProportions() {
        let p = makePanels("A", "B", "C")
        let inner = split(.vertical, [tabs(p[1]), tabs(p[2])], [0.6, 0.4])
        let root = topLevel(split(.horizontal, [tabs(p[0]), inner], [0.25, 0.75]), size: NSSize(width: 1000, height: 700))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.3)
        let w = window(containing: p[0])!
        let outer = rootSplit(w)
        let innerVC = outer.splitViewItems[1].viewController as! DockSplitViewController
        let model = manager.getLayout().panels[0].group!
        assertFractions(model.proportions, [0.25, 0.75], "outer model")
        assertFractions(model.children[1].group!.proportions, [0.6, 0.4], "inner model")
        assertFractions(viewFractions(outer), [0.25, 0.75], "outer views")
        assertFractions(viewFractions(innerVC), [0.6, 0.4], "inner views")
    }

    func testProportionsArrivingWithNewChildrenAreApplied() {
        let p = makePanels("A", "B", "C")
        let A = tabs(p[0]), B = tabs(p[1]), C = tabs(p[2])
        var root = topLevel(split(.horizontal, [A, B], [0.5, 0.5]), size: NSSize(width: 900, height: 500))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        root.content = split(.horizontal, [A, B, C], [0.2, 0.3, 0.5]).content
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.3)
        let w = window(containing: p[0])!
        assertFractions(manager.getLayout().panels[0].group!.proportions, [0.2, 0.3, 0.5], "model")
        assertFractions(viewFractions(rootSplit(w)), [0.2, 0.3, 0.5], "views")
    }

    func testSetProportionsOnLiveSplitMovesDividers() {
        let r = restoreTwo([0.5, 0.5])
        spin(0.2)
        var root = r.root
        root.content = split(.horizontal, [r.root.group!.children[0], r.root.group!.children[1]], [0.7, 0.3]).content
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        assertFractions(manager.getLayout().panels[0].group!.proportions, [0.7, 0.3], "model")
        assertFractions(viewFractions(rootSplit(r.window)), [0.7, 0.3], "views")
    }

    func testUpdateLayoutWithOwnLayoutRightAfterRestoreIsNoOp() {
        let p = makePanels("A", "B", "C")
        let inner = split(.vertical, [tabs(p[1]), tabs(p[2])], [0.6, 0.4])
        let root = topLevel(split(.horizontal, [tabs(p[0]), inner], [0.25, 0.75]), size: NSSize(width: 1000, height: 700))
        manager.updateLayout(DockLayout(panels: [root]))
        // Before any spin: the proportions are still pending.
        let w = window(containing: p[0])!
        func controllers() -> [ObjectIdentifier] {
            let outer = rootSplit(w)
            var ids = outer.splitViewItems.map { ObjectIdentifier($0.viewController) }
            if let i = outer.splitViewItems[1].viewController as? DockSplitViewController {
                ids += i.splitViewItems.map { ObjectIdentifier($0.viewController) }
            }
            return ids
        }
        let ids = controllers()
        manager.updateLayout(manager.getLayout())
        spin(0.3)
        XCTAssertEqual(controllers(), ids)
        let model = manager.getLayout().panels[0].group!
        assertFractions(model.proportions, [0.25, 0.75], "outer model")
        assertFractions(model.children[1].group!.proportions, [0.6, 0.4], "inner model")
        assertFractions(viewFractions(rootSplit(w)), [0.25, 0.75], "outer views")
        let innerVC = rootSplit(w).splitViewItems[1].viewController as! DockSplitViewController
        assertFractions(viewFractions(innerVC), [0.6, 0.4], "inner views")
    }

    func testEvenTargetAfterAddingAChildIsApplied() {
        let p = makePanels("A", "B", "C")
        let A = tabs(p[0]), B = tabs(p[1]), C = tabs(p[2])
        var root = topLevel(split(.horizontal, [A, B], [0.3, 0.7]), size: NSSize(width: 900, height: 500))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        root.content = split(.horizontal, [A, B, C], [1.0 / 3, 1.0 / 3, 1.0 / 3]).content
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.3)
        let third = CGFloat(1.0 / 3)
        assertFractions(manager.getLayout().panels[0].group!.proportions, [third, third, third], "model")
        assertFractions(viewFractions(rootSplit(window(containing: p[0])!)), [third, third, third], "views")
    }

    func testEvenTargetAfterRemovingAChildIsApplied() {
        let p = makePanels("A", "B", "C")
        let A = tabs(p[0]), B = tabs(p[1]), C = tabs(p[2])
        var root = topLevel(split(.horizontal, [A, B, C], [0.2, 0.3, 0.5]), size: NSSize(width: 900, height: 500))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        root.content = split(.horizontal, [A, B], [0.5, 0.5]).content
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.3)
        assertFractions(manager.getLayout().panels[0].group!.proportions, [0.5, 0.5], "model")
        assertFractions(viewFractions(rootSplit(window(containing: p[0])!)), [0.5, 0.5], "views")
    }

    /// A rebuilt tree whose middle pane holds a split inside a split: the outer dividers still land
    /// on the model's proportions. At the default low holding priority the nested split's own
    /// items held their thickness as an equal and the outer `setPosition` lost: the middle column
    /// stayed at the nested pair's width and the first pane took the room.
    func testRebuiltLayoutWithANestedSplitInTheMiddleKeepsItsOuterProportions() {
        let p = makePanels("A", "B", "C", "D", "E")
        let before = topLevel(
            split(.horizontal, [tabs(p[0]), split(.vertical, [tabs(p[1]), tabs(p[2])], [0.6, 0.4]), tabs(p[3])],
                  [0.2, 0.6, 0.2]),
            size: NSSize(width: 1400, height: 700))
        manager.updateLayout(DockLayout(panels: [before]))
        spin(0.3)
        let pair = split(.horizontal, [tabs(p[2]), tabs(p[4])], [0.5, 0.5])
        let after = topLevel(
            split(.horizontal, [tabs(p[0]), split(.vertical, [tabs(p[1]), pair], [0.6, 0.4]), tabs(p[3])],
                  [0.2, 0.6, 0.2]),
            size: NSSize(width: 1400, height: 700))
        manager.updateLayout(DockLayout(panels: [after]))
        spin(0.4)
        let outer = rootSplit(window(containing: p[0])!)
        assertFractions(viewFractions(outer), [0.2, 0.6, 0.2], accuracy: 0.02, "outer views")
        assertFractions(manager.getLayout().panels[0].group!.proportions, [0.2, 0.6, 0.2], accuracy: 0.02, "outer model")
    }
}
