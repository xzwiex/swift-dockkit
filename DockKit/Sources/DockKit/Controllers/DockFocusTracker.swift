import AppKit

/// Works out which panel the person is working in, across tab groups and
/// windows, and reports it to its manager (`DockLayoutManager.focusedPanelId`).
///
/// The rules, in the order they were designed:
/// 1. A mouse down in a manager-owned window focuses the active tab of the
///    group under the pointer (applied after the event is dispatched, so a click
///    on a tab yields the tab it selected). Many panel bodies (SwiftUI) never
///    take first responder, so this cannot be left to rule 2.
/// 2. The first responder moving into a group's content focuses that tab.
/// 3. An active-tab change in the group holding the focus moves the focus.
/// 4. A manager-owned window becoming key focuses its last focused panel, or
///    the active tab of its first group.
/// 5. When the focused panel leaves every window, rule 4 applies to the key
///    window, else nothing is focused (`revalidate`).
/// 6. A panel moved between groups or windows keeps the focus.
/// 7. Keyboard focus follows rule 1: the panel's preferred first responder
///    takes it, or nobody does, so keys don't reach the previous panel.
@MainActor final class DockFocusTracker {
    weak var manager: DockLayoutManager?

    // nonisolated(unsafe): both tokens are only touched on the main actor, and by `deinit` when nothing else references the tracker.
    nonisolated(unsafe) private var mouseMonitor: Any?
    nonisolated(unsafe) private var notificationObservers: [NSObjectProtocol] = []
    private var responderObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    /// The panel last focused in each window, by window id.
    private var lastFocused: [UUID: UUID] = [:]

    /// The key window; tests replace it to drive rule 5's fallback.
    var keyWindowProvider: () -> NSWindow? = { NSApp.keyWindow }

    init() {
        // The monitor only watches: it hands the event back untouched.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            if let self = self, let window = event.window {
                let point = event.locationInWindow
                DispatchQueue.main.async { [weak self] in
                    self?.noteMouseDown(in: window, atWindowPoint: point)
                }
            }
            return event
        }
        let center = NotificationCenter.default
        notificationObservers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] note in
            // Cast outside: `Notification` is not Sendable, the window is.
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated { self?.windowDidBecomeKey(window) } // queue: .main
        })
        notificationObservers.append(center.addObserver(
            forName: .dockActiveTabDidChange, object: nil, queue: .main
        ) { [weak self] note in
            guard let group = note.object as? DockTabGroupViewController else { return }
            MainActor.assumeIsolated { self?.activeTabDidChange(in: group) } // queue: .main
        })
    }

    deinit {
        if let mouseMonitor = mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        for observer in notificationObservers { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: - Entry points

    /// Start watching a window the manager owns (rule 2).
    func attach(_ window: DockWindow) {
        responderObservations[ObjectIdentifier(window)] = window.observe(\.firstResponder, options: [.new]) { [weak self, weak window] _, _ in
            // KVO fires synchronously on the thread that changed the first responder: AppKit's main thread.
            MainActor.assumeIsolated {
                guard let self = self, let window = window else { return }
                self.firstResponderDidChange(in: window)
            }
        }
    }

    /// Stop watching a window that closed.
    func detach(_ window: DockWindow) {
        responderObservations.removeValue(forKey: ObjectIdentifier(window))
    }

    /// The panel last focused in a window, if it is still shown there.
    func lastFocusedPanel(in window: DockWindow) -> UUID? {
        guard let last = lastFocused[window.windowId],
              window.tabGroupControllers.contains(where: { $0.childPanels.contains { $0.id == last } }) else { return nil }
        return last
    }

    /// Rule 1, synchronously (the event monitor wraps it in `async`).
    func noteMouseDown(in window: NSWindow, atWindowPoint point: NSPoint) {
        guard let window = ownedWindow(window),
              let content = window.contentView, let frameView = content.superview else { return }
        var view = content.hitTest(frameView.convert(point, from: nil))
        while let current = view {
            if let root = current as? DockTabGroupRootView, let group = root.controller {
                // Groups outside the window's own tab groups (stage hosts) are not tracked.
                if window.tabGroupControllers.contains(where: { $0 === group }) { focus(group: group, in: window) }
                return
            }
            view = current.superview
        }
    }

    /// Rule 4.
    func windowDidBecomeKey(_ window: NSWindow) {
        guard let window = ownedWindow(window) else { return }
        if let panelId = panelToFocus(whenKey: window) { setFocus(panelId) }
    }

    /// Rules 5 and 6: after panels left or moved, keep a focus that still
    /// exists and replace one that does not.
    func revalidate() {
        guard let manager = manager else { return }
        let liveIds = Set(manager.windows.map(\.windowId))
        lastFocused = lastFocused.filter { liveIds.contains($0.key) }

        guard let focused = manager.focusedPanelId else { return }
        if let window = window(holding: focused) {
            // A panel reconciliation hid (moved in behind the active tab, or the
            // tab order changed under the active index) cannot keep the focus:
            // it moves to the group's active tab.
            var target = focused
            if let group = window.tabGroupControllers.first(where: { $0.childPanels.contains { $0.id == focused } }),
               let active = group.activeChild?.id, active != focused {
                target = active
            }
            lastFocused[window.windowId] = target
            if target != focused { setFocus(target) }
            return
        }
        if let key = ownedWindow(keyWindowProvider()), manager.windows.contains(where: { $0 === key }) {
            setFocus(panelToFocus(whenKey: key))
        } else {
            setFocus(nil)
        }
    }

    /// Focus a panel the manager just selected and made visible (`focusPanel`).
    func setFocus(_ panelId: UUID?) {
        if let panelId = panelId, let window = window(holding: panelId) {
            lastFocused[window.windowId] = panelId
        }
        manager?.setFocusedPanel(panelId)
    }

    // MARK: - Rules

    private func focus(group: DockTabGroupViewController, in window: DockWindow) {
        guard let panelId = group.activeChild?.id else { return }
        let changed = manager?.focusedPanelId != panelId
        setFocus(panelId)
        // A delegate may have moved the focus on meanwhile; keyboard follows the final focus, not this click.
        guard changed, manager?.focusedPanelId == panelId else { return }
        // Rule 7
        if group.holdsFirstResponder(window.firstResponder) { return }
        if let responder = manager?.panelProvider?(panelId)?.preferredFirstResponder, responder.acceptsFirstResponder {
            window.makeFirstResponder(responder)
        } else {
            window.makeFirstResponder(nil)
        }
    }

    private func firstResponderDidChange(in window: DockWindow) {
        guard let responder = window.firstResponder as? NSView else { return }
        var view: NSView? = responder
        while let current = view {
            if let root = current as? DockTabGroupRootView, let group = root.controller {
                if window.tabGroupControllers.contains(where: { $0 === group }),
                   let panelId = group.tabPanelId(containing: responder) { responderMoved(to: panelId, in: window) }
                return
            }
            view = current.superview
        }
    }

    /// Rule 2's focus change. A window the focus is not in (a background
    /// window's programmatic first-responder move) only updates its own last
    /// focus; its click or becoming key takes the global focus.
    private func responderMoved(to panelId: UUID, in window: DockWindow) {
        if let focused = manager?.focusedPanelId, self.window(holding: focused) !== window {
            lastFocused[window.windowId] = panelId
        } else {
            setFocus(panelId)
        }
    }

    private func activeTabDidChange(in group: DockTabGroupViewController) {
        guard let window = ownedWindow(group.view.window),
              window.tabGroupControllers.contains(where: { $0 === group }),
              let last = lastFocused[window.windowId],
              group.childPanels.contains(where: { $0.id == last }),
              let panelId = group.activeChild?.id else { return }
        // The window's last focus follows its group's active tab; the global
        // focus moves only when it was that panel (a background window's tab
        // switch must not take it).
        if manager?.focusedPanelId == last {
            setFocus(panelId)
        } else {
            lastFocused[window.windowId] = panelId
        }
    }

    /// The panel a window shows focus on when it becomes key.
    private func panelToFocus(whenKey window: DockWindow) -> UUID? {
        let groups = window.tabGroupControllers
        if let last = lastFocused[window.windowId],
           let group = groups.first(where: { $0.childPanels.contains { $0.id == last } }) {
            return group.activeChild?.id
        }
        return groups.first?.activeChild?.id
    }

    // MARK: - Lookup

    private func ownedWindow(_ window: NSWindow?) -> DockWindow? {
        guard let window = window as? DockWindow, let manager = manager, window.layoutManager === manager else { return nil }
        return window
    }

    private func window(holding panelId: UUID) -> DockWindow? {
        manager?.windows.first { window in
            window.tabGroupControllers.contains { $0.childPanels.contains { $0.id == panelId } }
        }
    }
}
