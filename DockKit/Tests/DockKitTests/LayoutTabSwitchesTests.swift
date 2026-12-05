import XCTest
import AppKit
@testable import DockKit

/// A panel that overrides both title-bar requirements, so a test sees DockKit
/// reach the conformer's own implementation through `any DockablePanel`.
final class BarPanel: DockablePanel {
    let panelId = UUID()
    var panelTitle: String
    var panelIcon: NSImage? { nil }
    var showsBar = true
    let accessory = NSButton(title: "Menu", target: nil, action: nil)
    lazy var panelViewController: NSViewController = {
        let vc = NSViewController()
        vc.view = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        return vc
    }()
    init(_ title: String) { panelTitle = title }
    var panelTitleBarAccessory: NSView? { accessory }
    var panelShowsTitleBar: Bool { showsBar }
    func updateTitle(_ newTitle: String) { panelTitle = newTitle }
    var tab: Panel { Panel.contentPanel(id: panelId, title: panelTitle, cargo: [:]) }
}

/// A panel with no override of either: the protocol's defaults.
final class PlainPanel: DockablePanel {
    let panelId = UUID()
    let panelTitle = "Plain"
    var panelIcon: NSImage? { nil }
    let panelViewController = NSViewController()
}

/// Counts `.dockDragBegan` posts (posted on the main thread, from a bar's drag start).
final class Counter: @unchecked Sendable { var count = 0 }

@MainActor final class LayoutTabSwitchesTests: XCTestCase {
    private var window: NSWindow!
    private var container: DockContainerViewController!
    private var panels: [UUID: BarPanel] = [:]
    private var reports = 0
    private let counter = Counter()
    private var dragBegan: Int { counter.count }
    private var observer: NSObjectProtocol?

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
        let counter = counter
        observer = NotificationCenter.default.addObserver(forName: .dockDragBegan, object: nil, queue: nil) { _ in
            counter.count += 1
        }
    }

    private func mainActorTearDown() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        window?.contentViewController = nil
        window?.close()
        window = nil
        container = nil
        panels = [:]
        reports = 0
        counter.count = 0
    }

    private func spin(_ seconds: TimeInterval = 0.05) {
        container.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        container.view.layoutSubtreeIfNeeded()
    }

    private func makePanel(_ title: String) -> BarPanel {
        let panel = BarPanel(title)
        panels[panel.panelId] = panel
        return panel
    }

    private func group(_ tabs: [BarPanel]) -> Panel {
        Panel(content: .group(PanelGroup(children: tabs.map(\.tab), activeIndex: 0, style: .tabs)))
    }

    private func split(_ children: [Panel]) -> Panel {
        Panel(content: .group(PanelGroup(children: children, axis: .horizontal, proportions: children.map { _ in 1 / CGFloat(children.count) }, style: .split)))
    }

    /// A container showing `root` in the window, its panels known only to the provider.
    private func host(_ root: Panel, tearOff: Bool = true, titleBars: Bool = false) {
        container = DockContainerViewController(rootPanel: root)
        container.panelProvider = { [unowned self] id in panels[id] }
        container.allowsTearOff = tearOff
        container.singlePanelTitleBars = titleBars
        window.contentViewController = container
        window.setContentSize(NSSize(width: 900, height: 600))
        spin()
        container.onLayoutChange = { [unowned self] _ in reports += 1 }
    }

    private func bar(of group: Panel) throws -> DockTabBarView {
        let controller = try XCTUnwrap(container.findTabGroupController(withId: group.id))
        return try sessionless(controller)
    }

    private func sessionless(_ controller: DockTabGroupViewController) throws -> DockTabBarView {
        let bar = try XCTUnwrap(descendants(of: controller.view).compactMap { $0 as? DockTabBarView }.first)
        bar.beginsDraggingSessions = false
        return bar
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// Drags the bar's first tab button far below its start and releases with nothing accepting it.
    private func dragOutAndRelease(_ bar: DockTabBarView) throws {
        let button = try XCTUnwrap(descendants(of: bar).compactMap { $0 as? DockTabButton }.first)
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        button.mouseDragged(with: try mouse(.leftMouseDragged, at: center))
        let start = window.convertPoint(toScreen: center)
        _ = bar.dragMoved(to: NSPoint(x: start.x, y: start.y - 300))
        bar.dragEnded(at: NSPoint(x: start.x, y: start.y - 300), operation: [])
    }

    // MARK: Tear-off

    func testTearOffOffMakesADragOutOfTheWindowLeaveThePanelDocked() throws {
        let a = makePanel("A"), b = makePanel("B")
        let groupA = group([a])
        host(split([groupA, group([b])]), tearOff: false)
        let before = container.rootPanel
        let windows = NSApp.windows.count
        let tabBar = try bar(of: groupA)
        try dragOutAndRelease(tabBar)
        spin()
        XCTAssertFalse(tabBar.isDragOut)
        XCTAssertEqual(NSApp.windows.count, windows, "no floating window")
        XCTAssertNotNil(container.rootPanel.findGroup(containingPanelId: a.panelId), "A is still docked")
        XCTAssertEqual(container.rootPanel.allContentIds(), before.allContentIds())
        XCTAssertEqual(container.rootPanel.findGroup(containingPanelId: a.panelId)?.groupId, groupA.id)
        XCTAssertEqual(reports, 0, "nothing reported")
    }

    func testTearOffOnStillDetaches() throws {
        let a = makePanel("A"), b = makePanel("B")
        let groupA = group([a])
        host(split([groupA, group([b])]))
        let windows = NSApp.windows.count
        try dragOutAndRelease(try bar(of: groupA))
        spin()
        XCTAssertEqual(NSApp.windows.count, windows + 1, "a floating window")
        XCTAssertGreaterThanOrEqual(reports, 1)
        XCTAssertEqual(container.rootPanel.allContentIds(), [b.panelId], "A left the container's layout")
        for window in NSApp.windows where window !== self.window && window.title.isEmpty { window.close() }
    }

    func testTearOffOffReachesGroupsBuiltLater() throws {
        let a = makePanel("A"), b = makePanel("B")
        let groupA = group([a]), groupB = group([b])
        host(split([groupA, groupB]), tearOff: false)
        let target = try XCTUnwrap(container.findTabGroupController(withId: groupB.id))
        container.tabGroup(target, wantsToSplit: .bottom, withPanelId: a.panelId)
        spin()
        let aGroup = try XCTUnwrap(container.rootPanel.findGroup(containingPanelId: a.panelId)).groupId
        XCTAssertNotEqual(aGroup, groupA.id, "A's group was rebuilt by the drop")
        let reportsAfterDrop = reports
        let windows = NSApp.windows.count
        let controller = try XCTUnwrap(container.findTabGroupController(withId: aGroup))
        let tabBar = try sessionless(controller)
        try dragOutAndRelease(tabBar)
        spin()
        XCTAssertEqual(NSApp.windows.count, windows)
        XCTAssertEqual(reports, reportsAfterDrop)
        XCTAssertNotNil(container.rootPanel.findGroup(containingPanelId: a.panelId))
    }

    // MARK: Title bars

    func testOnePanelGroupDrawsATitleBarWithThePanelsAccessory() throws {
        let a = makePanel("Alpha")
        let groupA = group([a])
        host(groupA, titleBars: true)
        let controller = try XCTUnwrap(container.findTabGroupController(withId: groupA.id))
        XCTAssertTrue(a.accessory.isDescendant(of: controller.view))
        let tabBar = try bar(of: groupA)
        XCTAssertEqual(tabBar.titleBarText, "Alpha")
        XCTAssertTrue(a.accessory.isDescendant(of: tabBar.titleBarView))
        XCTAssertTrue(a.accessory.superview === tabBar.titleBarView)
        XCTAssertFalse(a.accessory.isHidden)
        XCTAssertGreaterThan(a.accessory.frame.width, 0)
        XCTAssertEqual(a.accessory.frame.maxX, tabBar.titleBarView.bounds.maxX - 8, accuracy: 1, "at the trailing edge")
        XCTAssertFalse(descendants(of: tabBar).contains { $0 is DockTabButton && !$0.isHiddenOrHasHiddenAncestor }, "no tab chrome is visible")
        XCTAssertTrue(tabBar.titleBarView.subviews.allSatisfy { !($0 is NSButton) || $0 === a.accessory }, "no close button in the bar")
        XCTAssertEqual(tabBar.frame.height, 28, accuracy: 0.5, "the strip's height")
    }

    func testDraggingTheTitleBarStartsAPanelDrag() throws {
        let a = makePanel("Alpha"), b = makePanel("B")
        let groupA = group([a])
        host(split([groupA, group([b])]), titleBars: true)
        let tabBar = try bar(of: groupA)
        let titleBar = tabBar.titleBarView
        // A point on the title text, found through hit testing from the window's content.
        let point = titleBar.convert(NSPoint(x: 12, y: titleBar.bounds.midY), to: nil)
        let hit = try XCTUnwrap(window.contentView?.hitTest(window.contentView!.convert(point, from: nil)))
        XCTAssertTrue(hit === titleBar, "the title text is the bar's own drag handle")
        hit.mouseDown(with: try mouse(.leftMouseDown, at: point))
        XCTAssertEqual(dragBegan, 0, "a press alone starts nothing")
        hit.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: point.x + 30, y: point.y)))
        XCTAssertEqual(dragBegan, 1, "the drag began")
        tabBar.dragEnded(at: .zero, operation: [.move])
    }

    func testAClickOnTheTitleBarDoesNothing() throws {
        let a = makePanel("Alpha"), b = makePanel("B")
        let groupA = group([a])
        host(split([groupA, group([b])]), titleBars: true)
        let titleBar = try bar(of: groupA).titleBarView
        let point = titleBar.convert(NSPoint(x: 12, y: titleBar.bounds.midY), to: nil)
        titleBar.mouseDown(with: try mouse(.leftMouseDown, at: point))
        titleBar.mouseUp(with: try mouse(.leftMouseUp, at: point))
        XCTAssertEqual(dragBegan, 0)
        XCTAssertEqual(reports, 0)
    }

    func testClicksInsideTheAccessoryGoToTheAccessory() throws {
        let a = makePanel("Alpha")
        let groupA = group([a])
        host(groupA, titleBars: true)
        let tabBar = try bar(of: groupA)
        let point = a.accessory.convert(NSPoint(x: a.accessory.bounds.midX, y: a.accessory.bounds.midY), to: nil)
        let hit = window.contentView?.hitTest(window.contentView!.convert(point, from: nil))
        XCTAssertTrue(hit === a.accessory || hit?.isDescendant(of: a.accessory) == true)
        _ = tabBar
    }

    func testAPanelThatShowsNoTitleBarHasNone() throws {
        let a = makePanel("Alpha")
        a.showsBar = false
        let groupA = group([a])
        host(groupA, titleBars: true)
        let controller = try XCTUnwrap(container.findTabGroupController(withId: groupA.id))
        let tabBar = try bar(of: groupA)
        XCTAssertTrue(tabBar.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(a.accessory.isDescendant(of: controller.view) && !a.accessory.isHiddenOrHasHiddenAncestor)
        let content = a.panelViewController.view
        XCTAssertEqual(content.convert(content.bounds, to: controller.view).minY, controller.view.bounds.minY, accuracy: 1)
        XCTAssertEqual(content.convert(content.bounds, to: controller.view).maxY, controller.view.bounds.maxY, accuracy: 1, "the content reaches the group's top")
    }

    func testTwoPanelGroupKeepsItsTabStrip() throws {
        let a = makePanel("A"), b = makePanel("B")
        let groupAB = group([a, b])
        host(groupAB, titleBars: true)
        let tabBar = try bar(of: groupAB)
        XCTAssertNil(tabBar.titleBarText)
        XCTAssertTrue(tabBar.titleBarView.isHidden)
        XCTAssertEqual(descendants(of: tabBar).compactMap { $0 as? DockTabButton }.count, 2)
        XCTAssertFalse(a.accessory.isDescendant(of: tabBar))
    }

    func testSwitchOffKeepsTabStrips() throws {
        let a = makePanel("A")
        let groupA = group([a])
        host(groupA)
        let tabBar = try bar(of: groupA)
        XCTAssertNil(tabBar.titleBarText)
        XCTAssertEqual(descendants(of: tabBar).compactMap { $0 as? DockTabButton }.filter { !$0.isHiddenOrHasHiddenAncestor }.count, 1)
        XCTAssertFalse(a.accessory.isDescendant(of: tabBar))
    }

    func testTitleBarsReachGroupsBuiltLater() throws {
        let a = makePanel("A"), b = makePanel("B")
        let groupA = group([a]), groupB = group([b])
        host(split([groupA, groupB]), titleBars: true)
        let target = try XCTUnwrap(container.findTabGroupController(withId: groupB.id))
        container.tabGroup(target, wantsToSplit: .bottom, withPanelId: a.panelId)
        spin()
        let aGroup = try XCTUnwrap(container.rootPanel.findGroup(containingPanelId: a.panelId)).groupId
        XCTAssertNotEqual(aGroup, groupA.id)
        let controller = try XCTUnwrap(container.findTabGroupController(withId: aGroup))
        let tabBar = try XCTUnwrap(descendants(of: controller.view).compactMap { $0 as? DockTabBarView }.first)
        XCTAssertEqual(tabBar.titleBarText, "A")
        XCTAssertTrue(a.accessory.isDescendant(of: tabBar.titleBarView))
    }

    func testTheTitleFollowsSetTitle() throws {
        let a = makePanel("Alpha")
        let groupA = group([a])
        host(groupA, titleBars: true)
        let tabBar = try bar(of: groupA)
        XCTAssertEqual(tabBar.titleBarText, "Alpha")
        _ = container.setTitle("Beta", forPanel: a.panelId)
        XCTAssertEqual(tabBar.titleBarText, "Beta")
    }

    // MARK: Joins by a drop on a bar

    private func dropInfo(of panel: BarPanel, from group: Panel) -> DockTabDragInfo {
        DockTabDragInfo(tabId: panel.panelId, sourceGroupId: group.id, title: panel.panelTitle, iconName: nil)
    }

    func testARefusedCentreAlsoRefusesADropOnTheBar() throws {
        let a = makePanel("A"), b = makePanel("B")
        let groupA = group([a]), groupB = group([b])
        container = RefusingCentreContainer(rootPanel: split([groupA, groupB]))
        container.panelProvider = { [unowned self] id in panels[id] }
        container.singlePanelTitleBars = true
        window.contentViewController = container
        window.setContentSize(NSSize(width: 900, height: 600))
        spin()
        container.onLayoutChange = { [unowned self] _ in reports += 1 }
        let before = container.rootPanel
        let target = try bar(of: groupB)
        let info = dropInfo(of: a, from: groupA)
        XCTAssertEqual(target.dragUpdated(with: info, at: NSPoint(x: 10, y: 10)), [], "no drop operation")
        XCTAssertTrue(target.dropIndicatorIsHidden, "no indicator")
        XCTAssertFalse(target.performDrop(of: info))
        spin()
        XCTAssertEqual(reports, 0)
        XCTAssertEqual(container.rootPanel.allContentIds(), before.allContentIds())
        XCTAssertEqual(container.rootPanel.findGroup(containingPanelId: a.panelId)?.groupId, groupA.id)
        XCTAssertEqual(container.rootPanel.findGroup(containingPanelId: b.panelId)?.groupId, groupB.id)
        XCTAssertEqual(container.rootPanel.findGroupPanel(groupA.id)?.group?.children.count, 1)
        XCTAssertEqual(container.rootPanel.findGroupPanel(groupB.id)?.group?.children.count, 1)
    }

    func testAnAcceptedCentreLetsADropOnTheBarJoin() throws {
        let a = makePanel("A"), b = makePanel("B")
        let groupA = group([a]), groupB = group([b])
        host(split([groupA, groupB]), titleBars: true)
        let target = try bar(of: groupB)
        let info = dropInfo(of: a, from: groupA)
        XCTAssertEqual(target.dragUpdated(with: info, at: NSPoint(x: 10, y: 10)), .move)
        XCTAssertTrue(target.performDrop(of: info))
        spin()
        XCTAssertEqual(container.rootPanel.findGroup(containingPanelId: a.panelId)?.groupId, groupB.id, "A joined B's group")
    }

    // MARK: Protocol dispatch

    func testDockKitCallsAConformersOwnTitleBarMembers() {
        let panel: any DockablePanel = BarPanel("X")
        XCTAssertNotNil(panel.panelTitleBarAccessory, "the override, not the default nil")
        (panel as? BarPanel)?.showsBar = false
        XCTAssertFalse(panel.panelShowsTitleBar, "the override, not the default true")
    }

    func testThePlainDefaultsAreNoAccessoryAndABar() {
        let panel: any DockablePanel = PlainPanel()
        XCTAssertNil(panel.panelTitleBarAccessory)
        XCTAssertTrue(panel.panelShowsTitleBar)
    }
}

/// A container whose centre zones (and so bar drops) take nothing.
final class RefusingCentreContainer: DockContainerViewController {
    override func tabGroup(_ tabGroup: DockTabGroupViewController, canAcceptPanel panelId: UUID, at zone: DockDropZone) -> Bool {
        zone != .center
    }
}
