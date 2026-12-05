import XCTest
import AppKit
@testable import DockKit

/// A renderer that only sets the bar's height; its tabs are bare views.
private final class TallRenderer: DockTabRenderer {
    let height: CGFloat
    init(height: CGFloat) { self.height = height }
    var tabBarHeight: CGFloat { height }
    func createTabView(for panel: Panel, isSelected: Bool) -> DockTabView { BareTab() }
    /// The titles its tabs were updated to, in order.
    private(set) var updated: [String] = []
    func updateTabView(_ view: DockTabView, for panel: Panel, isSelected: Bool) { updated.append(panel.title ?? "") }
    func setFocused(_ focused: Bool, on view: DockTabView) {}
    func createAddButton(for action: PanelAddAction?) -> NSView? { nil }
}

private final class BareTab: NSView, DockTabView {
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var onDragBegan: ((NSEvent) -> Void)?
}

/// A container's tab bar in a view of the host's, its renderer per container.
@MainActor final class TabBarHostTests: XCTestCase {
    private var window: NSWindow!
    private var panels: [UUID: TestPanel] = [:]

    // XCTest's setUp/tearDown are nonisolated and run on the main thread, so assert the isolation.
    nonisolated override func setUpWithError() throws {
        // nonisolated(unsafe): XCTest calls this on the main thread, the isolation the closure asserts.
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
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    private func mainActorTearDown() {
        DockKit.customTabRenderer = nil
        window?.close()
        window = nil
        panels = [:]
    }

    /// A container showing `titles` as one tab group, laid out in the window
    /// under a 46 pt host strip of the test's own.
    private func make(_ titles: [String]) -> (container: DockContainerViewController, host: NSView) {
        let container = DockContainerViewController()
        let host = NSView()
        let content = window.contentView!
        host.translatesAutoresizingMaskIntoConstraints = false
        container.view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(host)
        content.addSubview(container.view)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: content.topAnchor), host.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: content.trailingAnchor), host.heightAnchor.constraint(equalToConstant: 46),
            container.view.topAnchor.constraint(equalTo: host.bottomAnchor), container.view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            container.view.trailingAnchor.constraint(equalTo: content.trailingAnchor), container.view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        for title in titles {
            let panel = TestPanel(title)
            panels[panel.panelId] = panel
            container.addPanel(panel, activate: false)
        }
        content.layoutSubtreeIfNeeded()
        return (container, host)
    }

    private func rootGroup(_ container: DockContainerViewController) -> DockTabGroupViewController? {
        container.children.first as? DockTabGroupViewController
    }

    private func bar(in view: NSView) -> DockTabBarView? {
        if let bar = view as? DockTabBarView { return bar }
        for sub in view.subviews { if let bar = bar(in: sub) { return bar } }
        return nil
    }

    func testRootTabBarLivesInTheHostAndSurvivesARebuild() throws {
        let (container, host) = make(["A", "B"])
        let group = try XCTUnwrap(rootGroup(container))
        XCTAssertTrue(group.tabBarSuperview === group.view, "without a host the bar is over the content")

        container.rootTabBarHost = host
        XCTAssertTrue(group.tabBarSuperview === host, "the bar moved into the host")
        window.contentView!.layoutSubtreeIfNeeded()
        let hosted = try XCTUnwrap(bar(in: host))
        XCTAssertEqual(hosted.frame.height, 46, accuracy: 0.5, "the bar fills the host")
        XCTAssertEqual(hosted.frame.width, 600, accuracy: 0.5)

        // Closing a tab rebuilds the root group: the new group's bar is in the host, the old one gone.
        let gone = try XCTUnwrap(panels.values.first { $0.panelTitle == "A" }).panelId
        container.removePanel(gone)
        let rebuilt = try XCTUnwrap(rootGroup(container))
        XCTAssertFalse(rebuilt === group)
        XCTAssertTrue(rebuilt.tabBarSuperview === host)
        XCTAssertEqual(host.subviews.filter { $0 is DockTabBarView }.count, 1, "one bar in the host")

        container.rootTabBarHost = nil
        XCTAssertTrue(rebuilt.tabBarSuperview === rebuilt.view, "nil puts the bar back over the content")
        XCTAssertNil(bar(in: host))
    }

    func testARendererSetsTheBarHeightAndIsPerContainer() throws {
        DockKit.customTabRenderer = TallRenderer(height: 40)
        let (plain, _) = make(["A"])
        let (own, _) = make(["B"])
        own.tabRenderer = TallRenderer(height: 32)
        window.contentView!.layoutSubtreeIfNeeded()
        let plainBar = try XCTUnwrap(bar(in: plain.view))
        let ownBar = try XCTUnwrap(bar(in: own.view))
        XCTAssertEqual(plainBar.frame.height, 40, accuracy: 0.5, "the process-wide renderer's height")
        XCTAssertEqual(ownBar.frame.height, 32, accuracy: 0.5, "the container's own renderer's height")
        XCTAssertTrue(ownBar.activeRenderer === own.tabRenderer)
        XCTAssertTrue(plainBar.activeRenderer === DockKit.customTabRenderer)

        DockKit.customTabRenderer = nil
        plain.rebuildLayout()
        window.contentView!.layoutSubtreeIfNeeded()
        XCTAssertEqual(try XCTUnwrap(bar(in: plain.view)).frame.height, 28, accuracy: 0.5, "no renderer: 28")
    }

    func testARenamedTabIsShownByTheRenderer() throws {
        let renderer = TallRenderer(height: 32)
        DockKit.customTabRenderer = renderer
        let (container, _) = make(["A", "B"])
        let group = try XCTUnwrap(rootGroup(container))
        let second = try XCTUnwrap(group.childPanels.last?.id)
        let before = renderer.updated.count
        XCTAssertTrue(group.setTitle("parrot", forChild: second))
        XCTAssertEqual(Array(renderer.updated.dropFirst(before)), ["parrot"], "the renderer's own tab view is told its new title")
        XCTAssertEqual(group.childPanels.last?.title, "parrot")
    }

    func testAddedPanelsAreInTheContainersModel() throws {
        let (container, _) = make(["A", "B", "C"])
        let ids = try XCTUnwrap(rootGroup(container)).childPanels.map(\.id)
        XCTAssertEqual(ids.count, 3)
        for id in ids { XCTAssertNotNil(container.rootPanel.findGroup(containingPanelId: id), "a panel added to the container is in its model") }
        try XCTUnwrap(rootGroup(container)).selectTab(at: 1)
        container.removePanel(ids[0])
        XCTAssertEqual(rootGroup(container)?.childPanels.map(\.id), [ids[1], ids[2]], "removing one panel keeps the others")
        XCTAssertEqual(rootGroup(container)?.activeTab?.id, ids[1], "and the tab that was selected")
    }

    func testAContainerRenamesATabInPlaceAndKeepsTheNameOverARebuild() throws {
        let renderer = TallRenderer(height: 32)
        let (container, _) = make(["A", "B", "C"])
        container.tabRenderer = renderer
        let ids = try XCTUnwrap(rootGroup(container)).childPanels.map(\.id)
        let before = renderer.updated.count
        XCTAssertTrue(container.setTitle("parrot", forPanel: ids[1]))
        XCTAssertEqual(Array(renderer.updated.dropFirst(before)), ["parrot"], "the tab shown is told its new title")
        XCTAssertFalse(container.setTitle("nobody", forPanel: UUID()))
        container.removePanel(ids[0])
        XCTAssertEqual(rootGroup(container)?.childPanels.map(\.title), ["parrot", "C"], "the name is in the model: a rebuild keeps it")
    }

    func testTheAddButtonCanBeTurnedOff() throws {
        let (container, _) = make(["A"])
        XCTAssertFalse(try XCTUnwrap(bar(in: container.view)).showAddButton == false)
        container.showsAddButton = false
        XCTAssertFalse(try XCTUnwrap(bar(in: container.view)).showAddButton)
    }

    /// A two-finger horizontal swipe handed to a tab group's view, as the
    /// trackpad sends one: began, moved `dx` points in steps, ended.
    private func swipe(_ container: DockContainerViewController, by dx: Int32) throws {
        let view = try XCTUnwrap(rootGroup(container)).view
        func send(_ phase: Int64, _ delta: Int32) throws {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: delta, wheel3: 0))
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cg)))
        }
        try send(1, dx / 8)                                 // began
        for _ in 0..<7 { try send(2, dx / 8) }              // changed
        try send(4, 0)                                      // ended
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    func testTheTabSwipeCanBeTurnedOff() throws {
        let (container, _) = make(["A", "B"])
        XCTAssertEqual(rootGroup(container)?.activeIndex, 0)
        try swipe(container, by: -480)
        XCTAssertEqual(rootGroup(container)?.activeIndex, 1, "a swipe over the group goes to the tab beside")

        // Each change of it makes the group again; the model follows the
        // person's tab, so the rebuilt group keeps it. Back to the first.
        container.swipesBetweenTabs = false
        window.contentView!.layoutSubtreeIfNeeded()
        XCTAssertEqual(rootGroup(container)?.activeIndex, 1)
        rootGroup(container)?.selectTab(at: 0)
        XCTAssertEqual(rootGroup(container)?.activeIndex, 0)
        try swipe(container, by: -480)
        XCTAssertEqual(rootGroup(container)?.activeIndex, 0, "turned off, a swipe changes no tab: it is the content's")

        container.swipesBetweenTabs = true
        window.contentView!.layoutSubtreeIfNeeded()
        try swipe(container, by: -480)
        XCTAssertEqual(rootGroup(container)?.activeIndex, 1, "and on again it does")
    }

    private func roots(in view: NSView) -> [DockTabGroupRootView] {
        if let root = view as? DockTabGroupRootView { return [root] }
        return view.subviews.flatMap { roots(in: $0) }
    }

    func testAPanelAddedBeforeTheViewLoadsLeavesOneTabGroup() throws {
        let container = DockContainerViewController()
        let early = TestPanel("A")
        panels[early.panelId] = early
        container.addPanel(early, activate: true)
        let content = window.contentView!
        container.view.frame = content.bounds
        content.addSubview(container.view)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(roots(in: content).count, 1, "the view's loading builds the layout once: no group's view is left behind under it")
        XCTAssertEqual(rootGroup(container)?.childPanels.map(\.title), ["A"])
    }

    func testTheBarDoesNotMoveTheWindow() {
        XCTAssertFalse(DockTabBarView().mouseDownCanMoveWindow)
    }
}
