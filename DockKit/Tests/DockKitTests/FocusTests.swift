import XCTest
import AppKit
@testable import DockKit

@MainActor final class FocusTests: DockKitTestCase {
    var a: TestPanel!, b: TestPanel!, c: TestPanel!
    var w1: DockWindow!
    var g1: DockTabGroupViewController!, g2: DockTabGroupViewController!

    /// W1: split[ G1 tabs[a, b] active b, G2 tabs[c] ]
    nonisolated override func setUpWithError() throws {
        try super.setUpWithError()
        // nonisolated(unsafe): XCTest calls this on the main thread, the isolation the closure asserts.
        nonisolated(unsafe) let test = self
        MainActor.assumeIsolated { test.openFirstWindow() }
    }

    private func openFirstWindow() {
        let ps = makePanels("a", "b", "c")
        a = ps[0]; b = ps[1]; c = ps[2]
        let g1Panel = Panel(content: .group(PanelGroup(children: [a.tab, b.tab], activeIndex: 1, style: .tabs)))
        let g2Panel = Panel(content: .group(PanelGroup(children: [c.tab], activeIndex: 0, style: .tabs)))
        let root = Panel(content: .group(PanelGroup(children: [g1Panel, g2Panel], activeIndex: 0, axis: .horizontal, proportions: [0.5, 0.5], style: .split)))
        w1 = manager.createWindow(rootPanel: root, frame: NSRect(x: screen.minX + 40, y: screen.minY + 40, width: 900, height: 600))
        spin()
        g1 = tabGroup(containing: a)
        g2 = tabGroup(containing: c)
        // A window coming up takes focus on its own (key, first responder); start from none.
        w1.makeFirstResponder(nil)
        spin()
        manager.focusTracker.setFocus(nil)
        delegate.focusChanges = []
    }

    /// Center of a panel's view, in its window's coordinates.
    func center(of panel: TestPanel) -> NSPoint {
        let view = panel.panelViewController.view
        return view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    func click(_ panel: TestPanel) {
        manager.focusTracker.noteMouseDown(in: panel.window!, atWindowPoint: center(of: panel))
    }

    func testClickInPanelBodyOfAnotherGroupFocusesThatPanel() {
        XCTAssertNil(manager.focusedPanelId)
        click(c)
        XCTAssertEqual(manager.focusedPanelId, c.panelId)
        XCTAssertEqual(delegate.focusChanges.count, 1)
        XCTAssertEqual(delegate.focusChanges.first?.0, c.panelId)
        XCTAssertNil(delegate.focusChanges.first?.1)
        click(b)
        XCTAssertEqual(delegate.focusChanges.last?.0, b.panelId)
        XCTAssertEqual(delegate.focusChanges.last?.1, c.panelId)
    }

    func testClickInPanelBodyThroughARealEvent() throws {
        let point = center(of: c)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w1.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        NSApp.sendEvent(try event(.leftMouseDown))
        NSApp.sendEvent(try event(.leftMouseUp))
        spin()
        XCTAssertEqual(manager.focusedPanelId, c.panelId)
    }

    func testTabSwitchInFocusedGroupMovesFocus() {
        click(b)
        XCTAssertEqual(manager.focusedPanelId, b.panelId)
        g1.tabBar(DockTabBarView(), didSelectTabAt: 0)
        // Before any run-loop turn: the async first-responder path must not be what moves focus
        XCTAssertEqual(manager.focusedPanelId, a.panelId)
    }

    func testTabSwitchInUnfocusedGroupDoesNotMoveFocus() {
        click(c)
        let calls = delegate.focusChanges.count
        g1.tabBar(DockTabBarView(), didSelectTabAt: 0)
        XCTAssertEqual(g1.activeChild?.id, a.panelId)
        XCTAssertEqual(manager.focusedPanelId, c.panelId)
        XCTAssertEqual(delegate.focusChanges.count, calls)
        spin()
        XCTAssertEqual(manager.focusedPanelId, c.panelId)
        XCTAssertEqual(delegate.focusChanges.count, calls)
    }

    func testAnotherWindowBecomingKeyFocusesItsLastFocusedPanel() {
        let ps = makePanels("d", "e")
        // d is the active tab: a click can only reach the active tab's body
        let w2 = openWindow(ps, slot: 4, active: 0)
        spin()
        click(ps[0])
        click(c)
        XCTAssertEqual(manager.focusedPanelId, c.panelId)
        manager.focusTracker.windowDidBecomeKey(w2)
        XCTAssertEqual(manager.focusedPanelId, ps[0].panelId)
        manager.focusTracker.windowDidBecomeKey(w1)
        XCTAssertEqual(manager.focusedPanelId, c.panelId)
    }

    func testWindowWithNoFocusHistoryFocusesItsFirstGroupsActiveTab() {
        let ps = makePanels("d", "e")
        let w2 = openWindow(ps, slot: 4, active: 1)
        spin()
        manager.focusTracker.windowDidBecomeKey(w2)
        XCTAssertEqual(manager.focusedPanelId, ps[1].panelId)
    }

    func testFocusedPanelRemovedFallsBackToKeyWindowPanel() {
        click(c)
        manager.removePanel(c.panelId)
        spin()
        XCTAssertNotEqual(manager.focusedPanelId, c.panelId)
        if let id = manager.focusedPanelId {
            XCTAssertTrue(manager.windows.contains { $0.containsPanel(id) })
        }
    }

    func testFirstResponderInsidePanelFocusesIt() {
        let field = NSTextField(frame: NSRect(x: 5, y: 5, width: 80, height: 20))
        c.panelViewController.view.addSubview(field)
        XCTAssertTrue(w1.makeFirstResponder(field))
        spin()
        XCTAssertEqual(manager.focusedPanelId, c.panelId)
    }

    func testFocusPanelSelectsTabAndFocuses() {
        manager.focusPanel(a.panelId)
        spin()
        XCTAssertEqual(g1.activeChild?.id, a.panelId)
        XCTAssertEqual(manager.focusedPanelId, a.panelId)
        XCTAssertEqual(delegate.focusChanges.count, 1)
    }

    func testNoDelegateCallWhenFocusDoesNotChange() {
        click(c)
        click(c)
        XCTAssertEqual(delegate.focusChanges.count, 1)
    }

    func testFocusedPanelMovedToAnotherGroupKeepsFocus() {
        click(b)
        manager.updateLayout(manager.getLayout().movingChild(b.panelId, toGroupId: g2.panel.id, at: 0))
        spin()
        XCTAssertEqual(manager.focusedPanelId, b.panelId)
        XCTAssertEqual(delegate.focusChanges.count, 1)
    }

    func testClickMovesKeyboardFocusOutOfThePreviousPanel() {
        let field = NSTextField(frame: NSRect(x: 5, y: 5, width: 80, height: 20))
        b.panelViewController.view.addSubview(field)
        XCTAssertTrue(w1.makeFirstResponder(field))
        spin()
        XCTAssertEqual(manager.focusedPanelId, b.panelId)
        click(c)
        XCTAssertEqual(manager.focusedPanelId, c.panelId)
        XCTAssertFalse((w1.firstResponder as? NSView)?.isDescendant(of: b.panelViewController.view) ?? false,
                       "keystrokes would still go to the previous panel's field")
    }

    // MARK: - Fix round 1

    func testFirstResponderInTornOffWindowFocusesIt() {
        let field = NSTextField(frame: NSRect(x: 5, y: 5, width: 80, height: 20))
        c.panelViewController.view.addSubview(field)
        let torn = manager.detachPanel(c, at: NSPoint(x: screen.midX, y: screen.midY))
        spin()
        XCTAssertTrue(c.window === torn)
        manager.focusTracker.setFocus(nil)
        XCTAssertTrue(torn.makeFirstResponder(field))
        spin()
        XCTAssertEqual(manager.focusedPanelId, c.panelId)
    }

    func testBackgroundTabSwitchThenKeyFocusesTheNewActiveTab() {
        click(b)
        let ps = makePanels("d", "e")
        let w2 = openWindow(ps, slot: 4, active: 0)
        spin()
        manager.focusTracker.windowDidBecomeKey(w2)
        g1.tabBar(DockTabBarView(), didSelectTabAt: 0) // W1 is in the background
        // No run-loop turn: the async first-responder path must not be what makes this pass
        XCTAssertEqual(manager.focusedPanelId, ps[0].panelId, "a background tab switch must not take the focus")
        manager.focusTracker.windowDidBecomeKey(w1)
        XCTAssertEqual(g1.activeChild?.id, a.panelId)
        XCTAssertEqual(manager.focusedPanelId, a.panelId)
    }

    func testBackgroundTabSwitchMovesThatWindowsKeyboardToTheNewTab() {
        let bField = NSTextField(frame: NSRect(x: 5, y: 5, width: 80, height: 20))
        b.panelViewController.view.addSubview(bField)
        XCTAssertTrue(w1.makeFirstResponder(bField))
        spin()
        let ps = makePanels("d")
        openWindow(ps, slot: 4)
        spin()
        click(ps[0])
        g1.tabBar(DockTabBarView(), didSelectTabAt: 0)
        spin()
        XCTAssertFalse((w1.firstResponder as? NSView)?.isDescendant(of: b.panelViewController.view) ?? false,
                       "W1's keyboard is still in the hidden tab")
        XCTAssertEqual(manager.focusedPanelId, ps[0].panelId)
    }

    func testClickInStageHostedGroupDoesNotChangeFocus() {
        let ps = makePanels("s1", "s2")
        let stage = Panel(title: "One", content: .group(PanelGroup(children: ps.map(\.tab), activeIndex: 0, style: .tabs)))
        let root = Panel(content: .group(PanelGroup(children: [stage], style: .stages)))
        let w = manager.createWindow(rootPanel: root, frame: frame(slot: 3))
        spin()
        manager.focusTracker.setFocus(nil)
        manager.focusTracker.noteMouseDown(in: w, atWindowPoint: center(of: ps[0]))
        XCTAssertNil(manager.focusedPanelId)
        click(c)
        manager.focusTracker.noteMouseDown(in: w, atWindowPoint: center(of: ps[0]))
        XCTAssertEqual(manager.focusedPanelId, c.panelId)
    }

    func testDelegateRedirectingFocusLeavesConsistentState() {
        let f = FieldPanel("f")
        let provider = manager.panelProvider
        manager.panelProvider = { id in id == f.panelId ? f : provider?(id) }
        manager.addPanel(f, to: w1.windowId, groupId: g1.panel.id, activate: false)
        spin()
        manager.focusTracker.setFocus(nil)
        w1.makeFirstResponder(nil)
        let redirect = RedirectDelegate(from: c.panelId, to: f.panelId)
        manager.delegate = redirect
        // nonisolated(unsafe): the observer runs synchronously on the main thread (posted there), the same thread that reads it.
        nonisolated(unsafe) var notified: [UUID?] = []
        let token = NotificationCenter.default.addObserver(forName: .dockFocusedPanelDidChange, object: manager, queue: nil) {
            notified.append($0.userInfo?["panelId"] as? UUID)
        }
        defer { NotificationCenter.default.removeObserver(token) }
        click(c)
        // Before any run-loop turn: the async focusPanelContent of f's group would hide a wrong rule 7
        XCTAssertEqual(manager.focusedPanelId, f.panelId)
        XCTAssertEqual(notified.last ?? nil, f.panelId)
        XCTAssertTrue((w1.firstResponder as? NSView)?.isDescendant(of: f.field) ?? false, "f's field should hold the keyboard")
    }

    func testUpdateLayoutDroppingFocusedPanelFallsBackToKeyWindowPanel() {
        click(c)
        manager.focusTracker.keyWindowProvider = { [unowned self] in self.w1 }
        manager.updateLayout(manager.getLayout().removingChild(c.panelId))
        XCTAssertEqual(manager.focusedPanelId, g1.activeChild?.id)
        XCTAssertNotNil(manager.focusedPanelId)
    }

    func testClosingTheFocusedWindowFallsBackToKeyWindowPanel() {
        let ps = makePanels("d")
        let w2 = openWindow(ps, slot: 4)
        spin()
        click(ps[0])
        manager.focusTracker.keyWindowProvider = { [unowned self] in self.w1 }
        manager.closeWindow(w2.windowId)
        XCTAssertEqual(manager.focusedPanelId, g1.activeChild?.id)
        XCTAssertNotNil(manager.focusedPanelId)
    }
}

/// A panel whose preferred first responder is a text field.
final class FieldPanel: DockablePanel {
    let panelId = UUID()
    let panelTitle: String
    var panelIcon: NSImage? { nil }
    let field = NSTextField(frame: NSRect(x: 5, y: 5, width: 80, height: 20))
    lazy var panelViewController: NSViewController = {
        let vc = NSViewController()
        vc.view = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        vc.view.addSubview(field)
        return vc
    }()
    var preferredFirstResponder: NSView? { field }
    init(_ title: String) { panelTitle = title }
}

/// Sends focus on to another panel as soon as it is told of one.
final class RedirectDelegate: DockLayoutManagerDelegate {
    let from: UUID, to: UUID
    init(from: UUID, to: UUID) { self.from = from; self.to = to }
    func layoutManager(_ manager: DockLayoutManager, didChangeFocusedPanel panelId: UUID?, previous: UUID?) {
        if panelId == from { manager.focusPanel(to) }
    }
}
