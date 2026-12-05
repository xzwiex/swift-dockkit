import XCTest
import AppKit
@testable import DockKit

/// A container that hosts a saved layout through its panel provider and
/// reports the changes the person makes (not the app's own).
@MainActor final class ContainerHostTests: XCTestCase {
    private var window: NSWindow!
    private var container: DockContainerViewController!
    private var panels: [UUID: TestPanel] = [:]
    private var asked: [UUID] = []
    private var reports = 0

    nonisolated override func setUpWithError() throws {
        nonisolated(unsafe) let test = self
        try MainActor.assumeIsolated { try test.mainActorSetUp() }
    }

    nonisolated override func tearDown() {
        nonisolated(unsafe) let test = self
        MainActor.assumeIsolated { test.mainActorTearDown() }
    }

    private func mainActorSetUp() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("needs a screen") }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    private func mainActorTearDown() {
        window?.contentViewController = nil
        window?.close()
        window = nil
        container = nil
        panels = [:]
        asked = []
        reports = 0
    }

    private func spin(_ seconds: TimeInterval = 0.05) {
        container.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        container.view.layoutSubtreeIfNeeded()
    }

    private func makePanel(_ title: String) -> TestPanel {
        let panel = TestPanel(title)
        panels[panel.panelId] = panel
        return panel
    }

    private func group(_ tabs: [TestPanel], active: Int = 0) -> Panel {
        Panel(content: .group(PanelGroup(children: tabs.map(\.tab), activeIndex: active, style: .tabs)))
    }

    private func split(_ children: [Panel], proportions: [CGFloat] = [0.5, 0.5], axis: SplitAxis = .horizontal) -> Panel {
        Panel(content: .group(PanelGroup(children: children, axis: axis, proportions: proportions, style: .split)))
    }

    /// A container showing `root` in the window, its panels known only to the provider.
    private func host(_ root: Panel) {
        container = DockContainerViewController(rootPanel: root)
        container.panelProvider = { [unowned self] id in
            asked.append(id)
            return panels[id]
        }
        window.contentViewController = container
        window.setContentSize(NSSize(width: 900, height: 600))
        spin()
        container.onLayoutChange = { [unowned self] _ in reports += 1 }
    }

    private func groupPanel(_ id: UUID) -> PanelGroup? { container.rootPanel.findGroupPanel(id)?.group }

    // MARK: Provider

    func testAContainerBuildsASavedTreeThroughItsProvider() {
        let a = makePanel("A"), b = makePanel("B")
        container = DockContainerViewController(rootPanel: split([group([a]), group([b])]))
        container.panelProvider = { [unowned self] id in asked.append(id); return panels[id] }
        window.contentViewController = container
        spin()
        for panel in [a, b] {
            XCTAssertTrue(panel.panelViewController.view.isDescendant(of: container.view), "\(panel.panelTitle) is in the container")
        }
        XCTAssertTrue(asked.contains(a.panelId))
        XCTAssertTrue(asked.contains(b.panelId))
    }

    func testAnEdgeDropFindsAProvidedPanel() throws {
        let a = makePanel("A"), b = makePanel("B")
        let groupA = group([a]), groupB = group([b])
        host(split([groupA, groupB]))
        let target = try XCTUnwrap(container.findTabGroupController(withId: groupB.id))
        container.tabGroup(target, wantsToSplit: .bottom, withPanelId: a.panelId)
        spin()
        let root = try XCTUnwrap(container.rootPanel.group)
        XCTAssertEqual(root.style, .split)
        XCTAssertEqual(root.axis, .vertical)
        XCTAssertEqual(root.children.count, 2)
        XCTAssertEqual(root.children[0].id, groupB.id)
        XCTAssertEqual(root.children[0].allContentIds(), [b.panelId])
        XCTAssertEqual(root.children[1].allContentIds(), [a.panelId])
        XCTAssertTrue(a.panelViewController.view.isDescendant(of: container.view))
    }

    // MARK: Model and reports

    func testADividerDragUpdatesTheModelAndIsReported() throws {
        let a = makePanel("A"), b = makePanel("B")
        let root = split([group([a]), group([b])])
        host(root)
        let splitVC = try XCTUnwrap(container.children.first as? DockSplitViewController)
        XCTAssertEqual(reports, 0)
        splitVC.splitView.setPosition(250, ofDividerAt: 0)
        spin()
        let views = splitVC.splitView.arrangedSubviews
        let expected = views[0].frame.width / (views[0].frame.width + views[1].frame.width)
        XCTAssertLessThan(expected, 0.4, "the divider moved")
        let proportions = try XCTUnwrap(container.rootPanel.group?.proportions)
        XCTAssertEqual(proportions.count, 2)
        XCTAssertEqual(proportions[0], expected, accuracy: 0.01)
        XCTAssertEqual(proportions[1], 1 - expected, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(reports, 1)
    }

    func testAnEdgeDropAndACloseAreEachReported() throws {
        let a = makePanel("A"), b = makePanel("B")
        let groupA = group([a]), groupB = group([b])
        host(split([groupA, groupB]))
        let target = try XCTUnwrap(container.findTabGroupController(withId: groupB.id))
        container.tabGroup(target, wantsToSplit: .bottom, withPanelId: a.panelId)
        XCTAssertEqual(reports, 1, "the drop reports once, with the model already holding it")
        spin()
        let afterDrop = reports

        let aGroup = try XCTUnwrap(container.rootPanel.findGroup(containingPanelId: a.panelId)).groupId
        let aController = try XCTUnwrap(container.findTabGroupController(withId: aGroup))
        // The close button's path: the delegate's proposal, whose default closes the tab.
        container.tabGroup(aController, didRequestClosePanel: a.panelId, at: 0)
        XCTAssertGreaterThan(reports, afterDrop)
        XCTAssertTrue(container.rootPanel.findGroup(containingPanelId: a.panelId) == nil, "A is out of the model")
        XCTAssertEqual(container.rootPanel.allContentIds(), [b.panelId])
        XCTAssertEqual(container.rootPanel.group?.style, .tabs, "the split collapsed to B's group")
    }

    func testAJoinByACentreDropIsReported() throws {
        let a = makePanel("A"), b = makePanel("B")
        let groupA = group([a]), groupB = group([b])
        host(split([groupA, groupB]))
        let target = try XCTUnwrap(container.findTabGroupController(withId: groupB.id))
        let info = DockTabDragInfo(tabId: a.panelId, sourceGroupId: groupA.id, title: "A", iconName: nil)
        container.tabGroup(target, didReceiveTab: info, at: 1)
        spin()
        XCTAssertGreaterThanOrEqual(reports, 1)
        XCTAssertEqual(container.rootPanel.allContentIds().sorted { $0.uuidString < $1.uuidString },
                       [a.panelId, b.panelId].sorted { $0.uuidString < $1.uuidString })
        XCTAssertEqual(container.rootPanel.group?.style, .tabs)
        XCTAssertEqual(container.rootPanel.group?.children.count, 2)
    }

    func testAnActiveTabChangeUpdatesTheModelAndIsReported() throws {
        let a = makePanel("A"), b = makePanel("B")
        let root = group([a, b])
        host(root)
        let controller = try XCTUnwrap(container.findTabGroupController(withId: root.id))
        XCTAssertEqual(container.rootPanel.group?.activeIndex, 0)
        controller.selectTab(at: 1)
        spin()
        XCTAssertEqual(container.rootPanel.group?.activeIndex, 1)
        XCTAssertGreaterThanOrEqual(reports, 1)
    }

    func testATabReorderUpdatesTheModelAndIsReported() throws {
        let a = makePanel("A"), b = makePanel("B")
        let root = group([a, b])
        host(root)
        let controller = try XCTUnwrap(container.findTabGroupController(withId: root.id))
        controller.tabBar(DockTabBarView(), didReorderTabFrom: 0, to: 1)
        spin()
        XCTAssertEqual(container.rootPanel.group?.children.map(\.id), [b.panelId, a.panelId])
        XCTAssertEqual(reports, 1)
    }

    func testATearOffIsReportedWithTheModelWithoutThePanel() throws {
        let a = makePanel("A"), b = makePanel("B")
        let root = group([a, b])
        host(root)
        let controller = try XCTUnwrap(container.findTabGroupController(withId: root.id))
        container.tabGroup(controller, didDetachPanel: a.panelId, at: NSPoint(x: 100, y: 100))
        defer { for w in NSApp.windows where w !== window && w is DockWindow { w.close() } }
        XCTAssertEqual(reports, 1)
        XCTAssertEqual(container.rootPanel.allContentIds(), [b.panelId])
    }

    func testAHiddenContainerResizedThenShownKeepsItsSavedProportions() throws {
        let a = makePanel("A"), b = makePanel("B")
        window.setContentSize(NSSize(width: 800, height: 600))
        host(split([group([a]), group([b])], proportions: [0.3, 0.7]))
        spin()
        let before = try XCTUnwrap(container.rootPanel.group?.proportions)
        XCTAssertEqual(before[0], 0.3, accuracy: 0.01, "built at 0.3")

        // Hidden: no layout pass runs. Resized, then restored through the app's own calls.
        container.view.isHidden = true
        window.setContentSize(NSSize(width: 1200, height: 600))
        container.restoreLayout(DockLayout(panels: [split([group([a]), group([b])], proportions: [0.3, 0.7])]))
        spin(0.3)
        container.view.isHidden = false
        spin(0.3)

        let proportions = try XCTUnwrap(container.rootPanel.group?.proportions)
        XCTAssertEqual(proportions.count, 2)
        XCTAssertEqual(proportions[0], 0.3, accuracy: 0.01, "showing at a new size keeps the saved proportions")
        XCTAssertEqual(proportions[1], 0.7, accuracy: 0.01)
        XCTAssertEqual(reports, 0, "no divider moved the person's way: nothing to report")
    }

    func testTheAppsOwnChangesAreNotReported() throws {
        let a = makePanel("A"), b = makePanel("B"), c = makePanel("C"), d = makePanel("D"), e = makePanel("E")
        host(split([group([a]), group([b])]))
        spin()
        XCTAssertEqual(reports, 0, "building reports nothing")

        let groupC = group([c, d])
        let restored = split([groupC, group([e])], proportions: [0.3, 0.7])
        container.restoreLayout(DockLayout(panels: [restored]))
        spin()
        XCTAssertEqual(reports, 0, "restoreLayout")

        let f = makePanel("F")
        container.addPanel(f, to: groupC.id)
        spin()
        XCTAssertEqual(reports, 0, "addPanel")

        XCTAssertTrue(container.setTitle("Renamed", forPanel: c.panelId))
        spin()
        XCTAssertEqual(reports, 0, "setTitle")

        container.removePanel(e.panelId)
        spin()
        XCTAssertEqual(reports, 0, "removePanel")

        container.rebuildLayout()
        spin()
        XCTAssertEqual(reports, 0, "rebuildLayout")
    }

    // MARK: A panel alone in its group

    func testADragFromAOnePanelGroupShowsNoOverlayOnThatGroup() throws {
        let a = makePanel("A"), b = makePanel("B"), c = makePanel("C")
        let groupA = group([a]), groupB = group([b, c])
        host(split([groupA, groupB]))
        let info = DockTabDragInfo(tabId: a.panelId, sourceGroupId: groupA.id, title: "A", iconName: nil)
        NotificationCenter.default.post(name: .dockDragBegan, object: nil, userInfo: ["dragInfo": info])
        let source = try XCTUnwrap(container.findTabGroupController(withId: groupA.id))
        let other = try XCTUnwrap(container.findTabGroupController(withId: groupB.id))
        XCTAssertFalse(source.isShowingDropOverlay, "no overlay on the group holding only the dragged panel")
        XCTAssertTrue(other.isShowingDropOverlay)
        NotificationCenter.default.post(name: .dockDragEnded, object: nil)
        XCTAssertFalse(other.isShowingDropOverlay)
    }

    func testASplitOfAOnePanelGroupWithItselfChangesAndReportsNothing() throws {
        let a = makePanel("A"), b = makePanel("B")
        let groupA = group([a]), groupB = group([b])
        host(split([groupA, groupB]))
        let before = container.rootPanel
        let own = try XCTUnwrap(container.findTabGroupController(withId: groupA.id))
        container.tabGroup(own, wantsToSplit: .right, withPanelId: a.panelId)
        spin()
        XCTAssertEqual(container.rootPanel, before, "rootPanel is unchanged")
        XCTAssertEqual(container.rootPanel.allContentIds().sorted { $0.uuidString < $1.uuidString },
                       [a.panelId, b.panelId].sorted { $0.uuidString < $1.uuidString })
        XCTAssertEqual(reports, 0)
    }
}
