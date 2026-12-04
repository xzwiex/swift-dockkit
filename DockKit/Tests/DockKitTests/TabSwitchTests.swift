import XCTest
import AppKit
@testable import DockKit

/// `animatesTabSwitch`: with it off a tab switch is instant, so a hidden tab
/// is never reported visible on the way, and the switch reaches every tab
/// group a manager, window or container has (and makes later).
@MainActor final class TabSwitchTests: DockKitTestCase {

    // MARK: - Helpers

    /// What the host app sets: instant switches, no swipe between tabs.
    private func setInstant() {
        manager.animatesTabSwitch = false
        manager.swipesBetweenTabs = false
    }

    /// One window with a tab group of `count` tabs, `active` selected, switches off unless `instant` is false.
    private func open(_ count: Int, active: Int, instant: Bool = true) -> (ps: [TestPanel], group: DockTabGroupViewController) {
        if instant { setInstant() }
        let ps = (0..<count).map { makePanels("t\($0)")[0] }
        openWindow(ps, slot: 0, active: active)
        spin(0.2)
        return (ps, tabGroup(containing: ps[0])!)
    }

    /// A window with two tab groups side by side.
    @discardableResult
    private func openSplit(_ left: [TestPanel], _ right: [TestPanel], slot: Int = 1,
                           activeLeft: Int = 0, activeRight: Int = 0) -> (left: Panel, right: Panel) {
        let l = tabGroupRoot(left, active: activeLeft), r = tabGroupRoot(right, active: activeRight)
        var root = Panel(content: .group(PanelGroup(
            children: [l, r], activeIndex: 0, axis: .horizontal, proportions: [0.5, 0.5], style: .split)))
        root.isTopLevelWindow = true
        root.frame = frame(slot: slot, size: NSSize(width: 900, height: 600))
        manager.updateLayout(DockLayout(panels: [root]))
        spin(0.2)
        return (l, r)
    }

    private func click(_ group: DockTabGroupViewController, _ index: Int) {
        group.tabBar(DockTabBarView(), didSelectTabAt: index)
    }

    private func visibility(_ ps: [TestPanel]) -> [[Bool]] { ps.map(\.visibility) }

    /// The exact reports, right now and again after the spring would have settled.
    private func assertReports(_ ps: [TestPanel], _ expected: [[Bool]], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(visibility(ps), expected, "visibility reports", file: file, line: line)
        spin(0.7)
        XCTAssertEqual(visibility(ps), expected, "visibility reports after the spring would have settled", file: file, line: line)
    }

    /// The panel's content really is in the group's window, shown, and at the group's left edge.
    private func assertShown(_ p: TestPanel, in group: DockTabGroupViewController, file: StaticString = #filePath, line: UInt = #line) {
        group.view.layoutSubtreeIfNeeded()
        let v = p.panelViewController.view
        XCTAssertNotNil(v.window, "\(p.panelTitle) is in no window", file: file, line: line)
        XCTAssertFalse(v.isHiddenOrHasHiddenAncestor, "\(p.panelTitle) is hidden", file: file, line: line)
        XCTAssertEqual(v.convert(v.bounds, to: group.view).minX, 0, accuracy: 1, "\(p.panelTitle) is not at the group's left edge", file: file, line: line)
    }

    private func splitControllers(in window: DockWindow) -> [DockSplitViewController] {
        func collect(_ vc: NSViewController?) -> [DockSplitViewController] {
            guard let split = vc as? DockSplitViewController else { return [] }
            return [split] + split.splitViewItems.flatMap { collect($0.viewController) }
        }
        return collect(window.rootViewController)
    }

    /// Every group and split of every window the manager has: both switches off.
    private func assertSwitchesOff(expectingGroups: Int? = nil, file: StaticString = #filePath, line: UInt = #line) {
        var groups = 0
        for window in manager.windows {
            XCTAssertFalse(window.animatesTabSwitch, "window animatesTabSwitch", file: file, line: line)
            XCTAssertFalse(window.swipesBetweenTabs, "window swipesBetweenTabs", file: file, line: line)
            for group in tabGroups(in: window) {
                groups += 1
                XCTAssertFalse(group.animatesTabSwitch, "group animatesTabSwitch", file: file, line: line)
                XCTAssertFalse(group.swipesBetweenTabs, "group swipesBetweenTabs", file: file, line: line)
            }
            for split in splitControllers(in: window) {
                XCTAssertFalse(split.animatesTabSwitch, "split animatesTabSwitch", file: file, line: line)
                XCTAssertFalse(split.swipesBetweenTabs, "split swipesBetweenTabs", file: file, line: line)
            }
        }
        XCTAssertGreaterThan(groups, 0, file: file, line: line)
        if let expectingGroups { XCTAssertEqual(groups, expectingGroups, file: file, line: line) }
    }

    /// A click on `index` of a group with at least two tabs is instant.
    private func assertClickIsInstant(_ group: DockTabGroupViewController, file: StaticString = #filePath, line: UInt = #line) {
        let target = group.activeIndex == 0 ? 1 : 0
        click(group, target)
        XCTAssertFalse(group.isCarouselMoving, "the click started the carousel", file: file, line: line)
        XCTAssertEqual(group.activeIndex, target, file: file, line: line)
    }

    private func extraTab(_ title: String = "extra") -> TestPanel { makePanels(title)[0] }

    // MARK: - The switch

    func testAClickOnAFourTabGroupSwitchesInstantly() {
        let (ps, group) = open(4, active: 1)
        assertReports(ps, [[false], [true], [false], [false]])
        click(group, 2)
        XCTAssertFalse(group.isCarouselMoving)
        XCTAssertEqual(group.activeIndex, 2)
        assertShown(ps[2], in: group)
        assertReports(ps, [[false], [true, false], [false, true], [false]])
    }

    func testAJumpOverIntermediateTabsReportsNothingForThem() {
        let (ps, group) = open(5, active: 0)
        click(group, 4)
        XCTAssertFalse(group.isCarouselMoving)
        XCTAssertEqual(group.activeIndex, 4)
        assertShown(ps[4], in: group)
        assertReports(ps, [[true, false], [false], [false], [false], [false, true]])
    }

    func testFocusingAHiddenTabSwitchesInstantly() {
        let (ps, group) = open(4, active: 0)
        manager.focusPanel(ps[2].panelId)
        XCTAssertFalse(group.isCarouselMoving)
        XCTAssertEqual(group.activeIndex, 2)
        assertShown(ps[2], in: group)
        assertReports(ps, [[true, false], [false], [false, true], [false]])
    }

    func testUpdateLayoutSettingTheActiveTabSwitchesInstantly() {
        let (ps, group) = open(4, active: 0)
        manager.updateLayout(manager.getLayout().settingActiveChild(in: group.panel.id, to: 3))
        XCTAssertFalse(group.isCarouselMoving)
        XCTAssertEqual(group.activeIndex, 3)
        assertShown(ps[3], in: group)
        assertReports(ps, [[true, false], [false], [false], [false, true]])
    }

    func testAddingAPanelWithActivateSwitchesInstantly() {
        let (ps, group) = open(3, active: 1)
        let new = extraTab()
        manager.addPanel(new, to: manager.windows[0].windowId, groupId: group.panel.id, activate: true)
        XCTAssertFalse(group.isCarouselMoving)
        XCTAssertEqual(group.activeIndex, 3)
        assertShown(new, in: group)
        assertReports(ps + [new], [[false], [true, false], [false], [false, true]])
    }

    func testAddTabInsertTabAndInsertChildPanelWithActivateSwitchInstantly() {
        let (ps, group) = open(3, active: 0)
        let a = extraTab("a"), b = extraTab("b"), c = extraTab("c")
        group.addTab(from: a, activate: true)
        XCTAssertFalse(group.isCarouselMoving)
        XCTAssertEqual(group.activeIndex, 3)
        group.insertTab(from: b, at: 1, activate: true)
        XCTAssertFalse(group.isCarouselMoving)
        XCTAssertEqual(group.activeIndex, 1)
        group.insertChildPanel(Panel.contentPanel(id: c.panelId, title: "c"), at: 2, dockablePanel: c, activate: true)
        XCTAssertFalse(group.isCarouselMoving)
        XCTAssertEqual(group.activeIndex, 2)
        assertShown(c, in: group)
        assertReports(ps + [a, b, c],
                      [[true, false], [false], [false], [false, true, false], [false, true, false], [false, true]])
    }

    func testRemovingTheActiveTabThroughTheManagerActivatesTheNextOneInstantly() {
        let (ps, group) = open(4, active: 1)
        manager.removePanel(ps[1].panelId)
        spin(0.05)
        let rebuilt = tabGroup(containing: ps[2])!
        XCTAssertFalse(rebuilt.isCarouselMoving)
        XCTAssertEqual(rebuilt.activeChild?.id, ps[2].panelId)
        assertShown(ps[2], in: rebuilt)
        assertReports(ps, [[false], [true, false], [false, true], [false]])
        _ = group
    }

    func testRemovingTheActiveTabFromTheGroupActivatesTheNextOneInstantly() {
        let (ps, group) = open(4, active: 1)
        _ = group.removeTab(at: 1)
        XCTAssertFalse(group.isCarouselMoving)
        XCTAssertEqual(group.activeChild?.id, ps[2].panelId)
        assertShown(ps[2], in: group)
        assertReports(ps, [[false], [true, false], [false, true], [false]])
    }

    // MARK: - Propagation

    func testSwitchesSetBeforeTheWindowsOpenReachEveryGroup() {
        setInstant()
        let ps = makePanels("a", "b", "c", "d", "e")
        openSplit([ps[0], ps[1]], [ps[2], ps[3]])
        openWindow([ps[4], extraTab()], slot: 2)
        spin(0.1)
        assertSwitchesOff(expectingGroups: 3)
        let group = tabGroup(containing: ps[2])!
        assertClickIsInstant(group)
        XCTAssertEqual(ps[2].visibility, [true, false])
        XCTAssertEqual(ps[3].visibility, [false, true])
    }

    func testSwitchesSetAfterTheWindowsExistApplyInPlace() {
        let ps = makePanels("a", "b", "c", "d", "e")
        openSplit([ps[0], ps[1]], [ps[2], ps[3]])
        openWindow([ps[4], extraTab()], slot: 2)
        spin(0.1)
        let groupsBefore = manager.windows.flatMap { tabGroups(in: $0) }.map(ObjectIdentifier.init)
        let rootsBefore = manager.windows.map { ObjectIdentifier($0.rootViewController!) }
        let reportsBefore = visibility(ps)
        XCTAssertEqual(groupsBefore.count, 3)
        for window in manager.windows { XCTAssertTrue(window.animatesTabSwitch); XCTAssertTrue(window.swipesBetweenTabs) }

        setInstant()
        spin(0.1)

        XCTAssertEqual(manager.windows.flatMap { tabGroups(in: $0) }.map(ObjectIdentifier.init), groupsBefore, "the groups were rebuilt")
        XCTAssertEqual(manager.windows.map { ObjectIdentifier($0.rootViewController!) }, rootsBefore, "a window was rebuilt")
        XCTAssertEqual(visibility(ps), reportsBefore, "setting the switches reported visibility")
        assertSwitchesOff(expectingGroups: 3)
        assertClickIsInstant(tabGroup(containing: ps[0])!)
    }

    func testSettingTheSwitchesOnOneWindowAppliesToItsWholeTreeOnly() {
        let ps = makePanels("a", "b", "c", "d", "e")
        let first = openWindow([ps[0], ps[1]], slot: 0)
        let second = openWindow([ps[2], ps[3]], slot: 1)
        spin(0.1)
        let group = tabGroups(in: first)[0]
        first.animatesTabSwitch = false
        first.swipesBetweenTabs = false
        XCTAssertFalse(group.animatesTabSwitch)
        XCTAssertFalse(group.swipesBetweenTabs)
        XCTAssertTrue(tabGroups(in: second)[0].animatesTabSwitch)
        XCTAssertTrue(tabGroups(in: second)[0].swipesBetweenTabs)
        XCTAssertTrue(group === tabGroups(in: first)[0], "the window was rebuilt")
        assertClickIsInstant(group)
    }

    func testAGroupMadeLaterByASplitHasTheSwitches() {
        setInstant()
        let ps = makePanels("a", "b", "c")
        openWindow(ps, slot: 0)
        spin(0.2)
        let source = tabGroup(containing: ps[0])!
        let layout = manager.getLayout()
        manager.updateLayout(layout.splitting(groupId: source.panel.id, direction: .right, withChild: layout.findChild(ps[2].panelId)!.panel))
        spin(0.2)
        assertSwitchesOff(expectingGroups: 2)
        let made = tabGroup(containing: ps[2])!
        XCTAssertFalse(made === tabGroup(containing: ps[0]))
        let extra = extraTab()
        made.addTab(from: extra, activate: false)
        assertClickIsInstant(made)
    }

    func testAGroupMadeLaterByTheWindowsSplitGestureHasTheSwitches() {
        setInstant()
        let ps = makePanels("a", "b", "c")
        let window = openWindow(ps, slot: 0)
        spin(0.2)
        let source = tabGroup(containing: ps[0])!
        manager.dockWindow(window, wantsToSplit: .bottom, withPanelId: ps[2].panelId, in: source)
        spin(0.2)
        assertSwitchesOff(expectingGroups: 2)
        let made = tabGroup(containing: ps[2])!
        made.addTab(from: extraTab(), activate: false)
        assertClickIsInstant(made)
    }

    func testAGroupAddedToASplitByAReconcileHasTheSwitches() {
        setInstant()
        let ps = makePanels("a", "b", "c", "d", "e")
        openSplit([ps[0], ps[1]], [ps[2]])
        var layout = manager.getLayout()
        guard case .group(var root) = layout.panels[0].content else { return XCTFail("no split") }
        root.children.append(tabGroupRoot([ps[3], ps[4]]))
        root.proportions = [0.3, 0.3, 0.4]
        layout.panels[0].content = .group(root)
        manager.updateLayout(layout)
        spin(0.2)
        assertSwitchesOff(expectingGroups: 3)
        assertClickIsInstant(tabGroup(containing: ps[3])!)
    }

    func testAWindowAddedByAReconcileHasTheSwitches() {
        setInstant()
        let ps = makePanels("a", "b", "c", "d")
        openWindow([ps[0], ps[1]], slot: 0)
        var root = tabGroupRoot([ps[2], ps[3]])
        root.isTopLevelWindow = true
        root.frame = frame(slot: 2)
        manager.updateLayout(manager.getLayout().addingPanel(root))
        spin(0.2)
        XCTAssertEqual(manager.windows.count, 2)
        assertSwitchesOff(expectingGroups: 2)
        assertClickIsInstant(tabGroup(containing: ps[2])!)
    }

    func testATornOffWindowHasTheSwitches() {
        setInstant()
        let ps = makePanels("a", "b", "c")
        openWindow(ps, slot: 0)
        spin(0.2)
        let torn = manager.detachPanel(ps[1], at: NSPoint(x: frame(slot: 3).midX, y: frame(slot: 3).midY))
        spin(0.2)
        XCTAssertEqual(manager.windows.count, 2)
        XCTAssertTrue(torn.containsPanel(ps[1].panelId))
        assertSwitchesOff(expectingGroups: 2)
        let group = tabGroup(containing: ps[1])!
        group.addTab(from: extraTab(), activate: false)
        assertClickIsInstant(group)
    }

    func testAWindowRebuiltByRemovingAPanelKeepsTheSwitches() {
        setInstant()
        let ps = makePanels("a", "b", "c", "d", "e")
        openSplit([ps[0], ps[1], ps[2]], [ps[3], ps[4]])
        let oldRoot = manager.windows[0].rootViewController
        manager.removePanel(ps[0].panelId)
        spin(0.2)
        XCTAssertFalse(oldRoot === manager.windows[0].rootViewController, "no rebuild happened")
        assertSwitchesOff(expectingGroups: 2)
        assertClickIsInstant(tabGroup(containing: ps[1])!)
    }

    func testSwipesBetweenTabsCanBeTurnedOffThroughTheManager() throws {
        let (ps, group) = open(3, active: 1)
        func scroll(_ phase: Int64, _ delta: Int32) throws {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: delta, wheel3: 0))
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            group.view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cg)))
        }
        try scroll(1, -4)
        try scroll(2, -40)
        XCTAssertFalse(group.isCarouselMoving, "a swipe moved the carousel")
        try scroll(4, 0)
        spin(0.7)
        XCTAssertEqual(group.activeIndex, 1)
        XCTAssertEqual(visibility(ps), [[false], [true], [false]])
    }

    func testANewManagerWindowAndGroupAnimateAndSwipeByDefault() {
        XCTAssertTrue(DockLayoutManager().animatesTabSwitch)
        XCTAssertTrue(DockLayoutManager().swipesBetweenTabs)
        let ps = makePanels("a", "b")
        let window = DockWindow(rootPanel: tabGroupRoot(ps), frame: frame(slot: 0), panelProvider: { [unowned self] in self.panels[$0] })
        defer { window.close() }
        XCTAssertTrue(window.animatesTabSwitch)
        XCTAssertTrue(window.swipesBetweenTabs)
        XCTAssertTrue(tabGroups(in: window)[0].animatesTabSwitch)
        XCTAssertTrue(DockContainerViewController().animatesTabSwitch)
        XCTAssertTrue(DockContainerViewController().swipesBetweenTabs)
        XCTAssertTrue(DockSplitViewController(panel: tabGroupRoot(ps)).animatesTabSwitch)
        let group = DockTabGroupViewController(panel: tabGroupRoot(ps))
        XCTAssertTrue(group.animatesTabSwitch)
        XCTAssertTrue(group.swipesBetweenTabs)
    }

    func testTheDefaultSwitchStillAnimates() {
        let (_, group) = open(3, active: 0, instant: false)
        click(group, 2)
        XCTAssertTrue(group.isCarouselMoving)
    }

    // MARK: - Containers

    private func hostContainer(_ container: DockContainerViewController) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = window.contentView!
        container.view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(container.view)
        NSLayoutConstraint.activate([
            container.view.topAnchor.constraint(equalTo: content.topAnchor), container.view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            container.view.trailingAnchor.constraint(equalTo: content.trailingAnchor), container.view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        content.layoutSubtreeIfNeeded()
        let w = window
        addTeardownBlock { MainActor.assumeIsolated { w.close() } }
        return window
    }

    private func closeLater(_ window: NSWindow) {
        let w = window
        addTeardownBlock { MainActor.assumeIsolated { w.close() } }
    }

    private func containerGroups(_ container: DockContainerViewController) -> [DockTabGroupViewController] {
        func collect(_ vc: NSViewController?) -> [DockTabGroupViewController] {
            if let group = vc as? DockTabGroupViewController { return [group] }
            if let split = vc as? DockSplitViewController { return split.splitViewItems.flatMap { collect($0.viewController) } }
            return []
        }
        return collect(container.children.first)
    }

    func testAContainersRootGroupSwitchesInstantlyWhenItIsSetBeforeTheViewLoads() {
        let container = DockContainerViewController()
        container.animatesTabSwitch = false
        let ps = makePanels("a", "b", "c")
        for p in ps { container.addPanel(p, activate: false) }
        _ = hostContainer(container)
        let groups = containerGroups(container)
        XCTAssertEqual(groups.count, 1)
        XCTAssertFalse(groups[0].animatesTabSwitch)
        assertClickIsInstant(groups[0])
    }

    func testAContainersSplitGroupsHaveTheSwitchWhetherItIsSetBeforeOrAfter() {
        for setBefore in [true, false] {
            let left = Panel(content: .group(PanelGroup(style: .tabs)))
            let right = Panel(content: .group(PanelGroup(style: .tabs)))
            let root = Panel(content: .group(PanelGroup(children: [left, right], activeIndex: 0, axis: .horizontal,
                                                        proportions: [0.5, 0.5], style: .split)))
            let container = DockContainerViewController(rootPanel: root)
            if setBefore { container.animatesTabSwitch = false }
            let window = hostContainer(container)
            let ps = makePanels("a", "b", "c", "d")
            container.addPanel(ps[0], to: left.id, activate: false)
            container.addPanel(ps[1], to: left.id, activate: false)
            container.addPanel(ps[2], to: right.id, activate: false)
            container.addPanel(ps[3], to: right.id, activate: false)
            let groupsBefore = containerGroups(container).map(ObjectIdentifier.init)
            if !setBefore { container.animatesTabSwitch = false }
            window.contentView?.layoutSubtreeIfNeeded()
            let groups = containerGroups(container)
            XCTAssertEqual(groups.count, 2)
            if !setBefore {
                XCTAssertEqual(groups.map(ObjectIdentifier.init), groupsBefore, "setting the switch rebuilt the container")
            }
            for group in groups {
                XCTAssertFalse(group.animatesTabSwitch, "setBefore: \(setBefore)")
                assertClickIsInstant(group)
            }
        }
    }

    func testAContainersTornOffWindowHasTheSwitches() {
        let container = DockContainerViewController()
        container.animatesTabSwitch = false
        container.swipesBetweenTabs = false
        let ps = makePanels("a", "b", "c")
        for p in ps { container.addPanel(p, activate: false) }
        _ = hostContainer(container)
        let floating = container.detachPanel(extraTab("torn"), at: NSPoint(x: 300, y: 300))
        closeLater(floating)
        XCTAssertFalse(floating.animatesTabSwitch)
        XCTAssertFalse(floating.swipesBetweenTabs)
        let group = tabGroups(in: floating)[0]
        XCTAssertFalse(group.animatesTabSwitch)
        XCTAssertFalse(group.swipesBetweenTabs)
        group.addTab(from: extraTab("second"), activate: false)
        assertClickIsInstant(group)
    }

    func testAContainersSwitchesSetLaterReachItsExistingFloatingWindows() {
        let container = DockContainerViewController()
        _ = hostContainer(container)
        container.addPanel(extraTab("main"))
        let floating = container.detachPanel(extraTab("torn"), at: NSPoint(x: 300, y: 300))
        closeLater(floating)
        let group = tabGroups(in: floating)[0]
        XCTAssertTrue(group.animatesTabSwitch)

        container.animatesTabSwitch = false
        XCTAssertFalse(floating.animatesTabSwitch)
        XCTAssertTrue(group === tabGroups(in: floating)[0], "the floating window was rebuilt")
        XCTAssertFalse(group.animatesTabSwitch)

        container.swipesBetweenTabs = false
        XCTAssertFalse(floating.swipesBetweenTabs)
        XCTAssertFalse(tabGroups(in: floating)[0].swipesBetweenTabs)
    }

    func testARestoredFloatingWindowHasTheContainersSwitches() throws {
        let container = DockContainerViewController()
        container.animatesTabSwitch = false
        container.swipesBetweenTabs = false
        _ = hostContainer(container)
        let ps = makePanels("a", "b", "c", "d")
        let main = tabGroupRoot([ps[0], ps[1]])
        var floatingRoot = tabGroupRoot([ps[2], ps[3]])
        floatingRoot.frame = frame(slot: 4)
        container.restoreLayout(DockLayout(panels: [main, floatingRoot]))
        let floating = try XCTUnwrap(NSApp.windows.compactMap { $0 as? DockWindow }.first { $0.windowId == floatingRoot.id })
        closeLater(floating)
        XCTAssertFalse(floating.animatesTabSwitch)
        XCTAssertFalse(floating.swipesBetweenTabs)
        let group = tabGroups(in: floating)[0]
        XCTAssertFalse(group.animatesTabSwitch)
        XCTAssertFalse(group.swipesBetweenTabs)
        assertClickIsInstant(group)
    }

    // MARK: - Reports with both switches off

    /// `layout` with the group `groupId` holding `ids` in that order and `active` selected.
    private func reshaping(_ layout: DockLayout, group groupId: UUID, ids: [UUID], active: Int) -> DockLayout {
        func walk(_ panel: Panel) -> Panel {
            guard case .group(var g) = panel.content else { return panel }
            if panel.id == groupId {
                g.children = ids.map { id in g.children.first { $0.id == id } ?? panels[id]!.tab }
                g.activeIndex = active
            } else {
                g.children = g.children.map(walk)
            }
            var p = panel
            p.content = .group(g)
            return p
        }
        return DockLayout(panels: layout.panels.map(walk))
    }

    func testReorderingATabGroupThroughUpdateLayoutReportsNothing() {
        let (ps, group) = open(3, active: 0)
        let layout = reshaping(manager.getLayout(), group: group.panel.id, ids: [ps[2], ps[1], ps[0]].map(\.panelId), active: 2)
        manager.updateLayout(layout)
        spin(0.1)
        XCTAssertEqual(tabGroup(containing: ps[0])!.childPanels.map(\.id), [ps[2], ps[1], ps[0]].map(\.panelId))
        XCTAssertEqual(tabGroup(containing: ps[0])!.activeChild?.id, ps[0].panelId)
        assertReports(ps, [[true], [false], [false]])
    }

    func testRemovingTheActiveTabAndActivatingANonAdjacentOneReportsOnlyTheNetChange() {
        let (ps, group) = open(4, active: 1)
        let layout = reshaping(manager.getLayout(), group: group.panel.id,
                               ids: [ps[0], ps[2], ps[3]].map(\.panelId), active: 2)
        manager.updateLayout(layout)
        spin(0.1)
        XCTAssertEqual(tabGroup(containing: ps[0])!.activeChild?.id, ps[3].panelId)
        assertReports(ps, [[false], [true, false], [false], [false, true]])
    }

    func testRemovingAnInactiveTabAndActivatingAnotherReportsOnlyTheNetChange() {
        let (ps, group) = open(4, active: 0)
        let layout = reshaping(manager.getLayout(), group: group.panel.id,
                               ids: [ps[0], ps[1], ps[2]].map(\.panelId), active: 2)
        manager.updateLayout(layout)
        spin(0.1)
        assertReports(ps, [[true, false], [false], [false, true], [false]])
    }

    func testRemovingTheActiveTabAndActivatingAnExistingOneWhileOthersMoveReportsOnlyTheNetChange() {
        let (ps, group) = open(4, active: 0)
        let layout = reshaping(manager.getLayout(), group: group.panel.id,
                               ids: [ps[3], ps[1], ps[2]].map(\.panelId), active: 1)
        manager.updateLayout(layout)
        spin(0.1)
        XCTAssertEqual(tabGroup(containing: ps[1])!.activeChild?.id, ps[1].panelId)
        assertReports(ps, [[true, false], [false, true], [false], [false]])
    }

    func testReconcilingAGroupInPlaceReportsOnlyTheNetChange() {
        let (ps, group) = open(4, active: 1)
        var target = group.panel
        guard case .group(var g) = target.content else { return XCTFail("no group") }
        g.children = [ps[0], ps[2], ps[3]].map(\.tab)
        g.activeIndex = 2
        target.content = .group(g)
        group.reconcile(newPanel: target)
        XCTAssertEqual(group.activeChild?.id, ps[3].panelId)
        assertReports(ps, [[false], [true, false], [false], [false, true]])
    }

    func testRemovingATabBeforeTheActiveOneThroughTheManagerKeepsTheSelection() {
        let (ps, _) = open(4, active: 2)
        manager.removePanel(ps[0].panelId)
        spin(0.1)
        XCTAssertEqual(tabGroup(containing: ps[2])!.activeChild?.id, ps[2].panelId)
        assertReports(ps, [[false], [false], [true], [false]])
    }

    func testRemovingATabBeforeTheActiveOneThroughUpdateLayoutKeepsTheSelection() {
        let (ps, _) = open(4, active: 2)
        manager.updateLayout(manager.getLayout().removingChild(ps[0].panelId))
        spin(0.1)
        XCTAssertEqual(tabGroup(containing: ps[2])!.activeChild?.id, ps[2].panelId)
        assertReports(ps, [[false], [false], [true], [false]])
    }

    func testRemovingATabBeforeTheActiveOneFromTheGroupKeepsTheSelection() {
        let (ps, group) = open(4, active: 2)
        _ = group.removeTab(at: 0)
        XCTAssertEqual(group.activeChild?.id, ps[2].panelId)
        assertReports(ps, [[false], [false], [true], [false]])
    }

    func testInsertingATabBeforeTheActiveOneWithoutActivatingKeepsTheSelection() {
        let (ps, group) = open(3, active: 1)
        let new = extraTab()
        group.insertTab(from: new, at: 0, activate: false)
        XCTAssertEqual(group.activeChild?.id, ps[1].panelId)
        assertReports(ps + [new], [[false], [true], [false], [false]])
    }

    func testInsertingAChildPanelBeforeTheActiveOneWithoutActivatingKeepsTheSelection() {
        let (ps, group) = open(3, active: 1)
        let new = extraTab()
        group.insertChildPanel(Panel.contentPanel(id: new.panelId, title: "extra"), at: 1, dockablePanel: new, activate: false)
        XCTAssertEqual(group.activeChild?.id, ps[1].panelId)
        assertReports(ps + [new], [[false], [true], [false], [false]])
    }

    func testReorderingTheTabsOfAGroupKeepsTheSelectionOnTheSamePanel() {
        let (ps, group) = open(3, active: 0)
        group.reconcileTabs(with: [ps[2], ps[1], ps[0]].map(\.tab), panelProvider: { [unowned self] in self.panels[$0] })
        XCTAssertEqual(group.childPanels.map(\.id), [ps[2], ps[1], ps[0]].map(\.panelId))
        XCTAssertEqual(group.activeChild?.id, ps[0].panelId)
        assertReports(ps, [[true], [false], [false]])
    }

    func testMovingATabBeforeTheActiveOneToAnotherGroupKeepsTheSelection() {
        let ps = makePanels("a", "b", "c", "d", "e")
        let (left, right) = openSplit([ps[0], ps[1], ps[2], ps[3]], [ps[4]], activeLeft: 2)
        manager.updateLayout(manager.getLayout().movingChild(ps[0].panelId, toGroupId: right.id, at: 1))
        spin(0.1)
        XCTAssertEqual(tabGroup(containing: ps[2])!.activeChild?.id, ps[2].panelId)
        XCTAssertEqual(ps[2].visibility, [true], "the active tab changed")
        XCTAssertEqual(ps[3].visibility, [false])
        _ = left
    }

    func testLayoutPassesAfterAnInstantSwitchReportNothingNew() {
        let (ps, group) = open(4, active: 0)
        click(group, 2)
        let window = manager.windows[0]
        window.setFrame(window.frame.insetBy(dx: -40, dy: -30), display: true)
        spin(0.1)
        group.view.needsLayout = true
        group.view.layoutSubtreeIfNeeded()
        group.viewDidLayout()
        assertReports(ps, [[true, false], [false], [false, true], [false]])
    }
}
