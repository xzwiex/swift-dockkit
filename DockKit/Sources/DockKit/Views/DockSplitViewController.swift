import AppKit

// MARK: - Custom Split View with Visible Dividers

/// Custom NSSplitView that draws visible dividers with a gap and handle
public class DockSplitView: NSSplitView {
    /// The thickness of the divider gap
    public static let dividerGap: CGFloat = 6

    public override var dividerThickness: CGFloat {
        return Self.dividerGap
    }

    /// The controller that owns this view; the drag notifications come from it.
    weak var owner: DockSplitViewController?

    /// NSSplitView only gets a mouse down on a divider (or the gap beside it) and runs its
    /// tracking loop inside `super.mouseDown` until the mouse is released. Bracket that with
    /// begin/end notifications so hosts can throttle panels while a divider moves.
    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let owner = owner, let index = dividerIndex(at: point) else {
            super.mouseDown(with: event)
            return
        }
        let info: [String: Any] = ["groupId": owner.panel.id, "dividerIndex": index]
        NotificationCenter.default.post(name: .dockDividerDragDidBegin, object: owner, userInfo: info)
        super.mouseDown(with: event)
        NotificationCenter.default.post(name: .dockDividerDragDidEnd, object: owner, userInfo: info)
    }

    /// The divider whose gap holds `point`: the space between consecutive arranged subviews.
    private func dividerIndex(at point: NSPoint) -> Int? {
        let views = arrangedSubviews
        guard views.count > 1 else { return nil }
        for i in 0..<(views.count - 1) {
            let a = views[i].frame, b = views[i + 1].frame
            let gap = isVertical
                ? NSRect(x: a.maxX, y: bounds.minY, width: max(b.minX - a.maxX, 0), height: bounds.height)
                : NSRect(x: bounds.minX, y: a.maxY, width: bounds.width, height: max(b.minY - a.maxY, 0))
            // Closed-interval hit test, so a click on the gap's edge still counts.
            let isIn = isVertical ? (point.x >= gap.minX && point.x <= gap.maxX) : (point.y >= gap.minY && point.y <= gap.maxY)
            if isIn { return i }
        }
        return nil
    }

    public override func drawDivider(in rect: NSRect) {
        // Use windowBackgroundColor so the divider blends with the host
        // chrome in both light and dark mode (was hardcoded NSColor.black,
        // which left a black bar across the window in light mode).
        NSColor.windowBackgroundColor.setFill()
        rect.fill()

        // Centered handle line — use a translucent label tint so the same
        // colour reads as a soft dark line on light backgrounds and a soft
        // light line on dark backgrounds.
        NSColor.labelColor.withAlphaComponent(0.4).setFill()

        if isVertical {
            // Vertical divider (horizontal split) - draw vertical line
            let handleWidth: CGFloat = 1
            let handleHeight: CGFloat = min(40, rect.height * 0.4)
            let handleRect = NSRect(
                x: rect.midX - handleWidth / 2,
                y: rect.midY - handleHeight / 2,
                width: handleWidth,
                height: handleHeight
            )
            let path = NSBezierPath(roundedRect: handleRect, xRadius: handleWidth / 2, yRadius: handleWidth / 2)
            path.fill()
        } else {
            // Horizontal divider (vertical split) - draw horizontal line
            let handleWidth: CGFloat = min(40, rect.width * 0.4)
            let handleHeight: CGFloat = 1
            let handleRect = NSRect(
                x: rect.midX - handleWidth / 2,
                y: rect.midY - handleHeight / 2,
                width: handleWidth,
                height: handleHeight
            )
            let path = NSBezierPath(roundedRect: handleRect, xRadius: handleHeight / 2, yRadius: handleHeight / 2)
            path.fill()
        }
    }

}

/// Delegate for split view events
@MainActor public protocol DockSplitViewControllerDelegate: AnyObject {
    func splitViewController(_ controller: DockSplitViewController, didUpdateProportions proportions: [CGFloat])
    func splitViewController(_ controller: DockSplitViewController, childDidBecomeEmpty index: Int)
}

/// A split view controller that manages panel group children with split style
/// Handles the recursive structure of splits within splits
public class DockSplitViewController: NSSplitViewController, DockStageReconcilable {
    public weak var dockDelegate: DockSplitViewControllerDelegate?

    /// Delegate for child tab groups - passed down from container
    public weak var tabGroupDelegate: DockTabGroupViewControllerDelegate?

    /// Delegate for swipe gesture bubbling - passed down to nested stage hosts (Version 3)
    public weak var swipeGestureDelegate: SwipeGestureDelegate?

    /// Panel provider for resolving content panel IDs to DockablePanel instances
    public var panelProvider: ((UUID) -> (any DockablePanel)?)?

    /// The container's tab renderer, "+" policy, tab swipe and tab-switch
    /// animation, passed down to the splits and tab groups this split makes,
    /// including those it makes later (an insert, a replaced child).
    public var tabRenderer: DockTabRenderer?
    public var showsAddButton = true
    public var allowsTearOff = true
    public var singlePanelTitleBars = false
    public var swipesBetweenTabs = true
    public var animatesTabSwitch = true

    /// The panel this controller represents (must have content == .group with style == .split)
    public private(set) var panel: Panel

    /// Proportions the model holds that the views do not show yet, because the
    /// split had no usable size when they arrived. Applied by `viewDidLayout`
    /// once it has one. While set, the model is not overwritten from the views.
    private var pendingProportions: [CGFloat]?

    /// How firmly an item keeps its thickness against the split's resizing: the weakest there is.
    /// A split inside a split item holds its own items' thickness at their holding priority, as
    /// constraints on the nested view. At the default low priority (250) the two levels are equals:
    /// the outer split's `setPosition` cannot resize an item whose content is a split with pinned
    /// items, so a divider next to it stops at the nested split's minimum width and a neighbour
    /// gets the room (a middle column holding a pair of panes came out 286 wide instead of 833).
    /// At 1 the outer positions win.
    private static let itemHoldingPriority = NSLayoutConstraint.Priority(1)

    /// Whether proportions are waiting for the split to get a usable size.
    public var hasPendingProportions: Bool { pendingProportions != nil }

    /// Map of child view controllers to their panel IDs
    private var childNodeMap: [UUID: NSViewController] = [:]

    // MARK: - Computed Properties for Layout Extraction

    /// The ID of the panel
    public var nodeId: UUID {
        return panel.id
    }

    /// The panel group (convenience accessor)
    private var group: PanelGroup {
        get {
            guard case .group(let g) = panel.content else {
                DockLog.fault(.split, "DockSplitViewController requires a panel with .group content; using an empty split group")
                return PanelGroup(style: .split)
            }
            return g
        }
        set {
            // Never replace non-group content with a group: that would lose the original content.
            guard panel.group != nil else {
                DockLog.fault(.split, "DockSplitViewController: refusing to write a group into a panel without group content")
                return
            }
            panel.content = .group(newValue)
        }
    }

    /// Whether this split is vertical (i.e., children arranged horizontally)
    /// Note: NSSplitView.isVertical means dividers are vertical (children are horizontal)
    public var isVertical: Bool {
        return group.axis == .vertical
    }

    /// Get the current proportions from the split view
    public func getProportions() -> [CGFloat] {
        return group.proportions
    }

    public init(panel: Panel) {
        if panel.group?.style != .split {
            DockLog.fault(.split, "DockSplitViewController requires a panel with split group style")
        }
        self.panel = panel
        super.init(nibName: nil, bundle: nil)
    }

    public required init?(coder: NSCoder) {
        self.panel = Panel(
            content: .group(PanelGroup(style: .split))
        )
        super.init(coder: coder)
    }

    public override func loadView() {
        // Use custom DockSplitView instead of default NSSplitView
        let customSplitView = DockSplitView()
        customSplitView.isVertical = group.axis == .horizontal
        customSplitView.owner = self
        self.splitView = customSplitView
        self.view = customSplitView
    }

    public override func viewDidLoad() {
        // IMPORTANT: NSSplitViewController requires splitViewItems to be configured
        // BEFORE super.viewDidLoad() is called, otherwise it crashes trying to set up
        // constraints on an empty split view.
        buildChildren()
        super.viewDidLoad()
        setupSplitView()
    }

    // MARK: - Setup

    private func setupSplitView() {
        splitView.isVertical = group.axis == .horizontal
        splitView.dividerStyle = .thin
        splitView.delegate = self
    }

    /// Build child view controllers from the panel group.
    ///
    /// `preferredThicknessFraction` is set too, but NSSplitView does not lay
    /// out by it here, so the model's proportions are kept as pending and
    /// applied with `setPosition` once the split has a usable size
    /// (`viewDidLayout`). User drags flow back via
    /// `splitViewDidResizeSubviews` → `updateProportionsFromSplitView`.
    public func buildChildren() {
        for item in splitViewItems.reversed() {
            removeSplitViewItem(item)
        }
        childNodeMap.removeAll()

        for (index, childPanel) in group.children.enumerated() {
            let childVC = createViewController(for: childPanel)
            let item = NSSplitViewItem(viewController: childVC)
            item.canCollapse = false
            item.holdingPriority = Self.itemHoldingPriority
            item.minimumThickness = 100
            if index < group.proportions.count {
                item.preferredThicknessFraction = group.proportions[index]
            }
            addSplitViewItem(item)
            childNodeMap[childPanel.id] = childVC
        }
        pendingProportions = (group.children.count > 1 && group.proportions.count == group.children.count)
            ? group.proportions : nil
    }

    // MARK: - Child Management

    /// Create appropriate view controller for a child panel
    private func createViewController(for childPanel: Panel) -> NSViewController {
        switch childPanel.content {
        case .group(let childGroup):
            switch childGroup.style {
            case .split:
                let splitVC = DockSplitViewController(panel: childPanel)
                splitVC.dockDelegate = dockDelegate
                splitVC.tabGroupDelegate = tabGroupDelegate
                splitVC.panelProvider = panelProvider
                splitVC.swipeGestureDelegate = swipeGestureDelegate
                splitVC.tabRenderer = tabRenderer
                splitVC.showsAddButton = showsAddButton
                splitVC.allowsTearOff = allowsTearOff
                splitVC.singlePanelTitleBars = singlePanelTitleBars
                splitVC.swipesBetweenTabs = swipesBetweenTabs
                splitVC.animatesTabSwitch = animatesTabSwitch
                return splitVC

            case .tabs, .thumbnails:
                let tabGroupVC = DockTabGroupViewController(panel: childPanel)
                tabGroupVC.delegate = tabGroupDelegate
                tabGroupVC.panelProvider = panelProvider
                tabGroupVC.swipeGestureDelegate = swipeGestureDelegate
                tabGroupVC.tabRenderer = tabRenderer
                tabGroupVC.showsAddButton = showsAddButton
                tabGroupVC.allowsTearOff = allowsTearOff
                tabGroupVC.singlePanelTitleBars = singlePanelTitleBars
                tabGroupVC.swipesBetweenTabs = swipesBetweenTabs
                tabGroupVC.animatesTabSwitch = animatesTabSwitch
                return tabGroupVC

            case .stages:
                let hostVC = DockStageHostViewController(
                    panel: childPanel,
                    panelProvider: panelProvider
                )
                hostVC.swipeGestureDelegate = swipeGestureDelegate
                return hostVC
            }

        case .content:
            // Leaf content panels should not appear as direct children of a split;
            // they are managed by their parent tab group. Create a minimal wrapper.
            let vc = NSViewController()
            vc.view = NSView()
            return vc
        }
    }

    /// Get the view controller for a specific panel ID
    public func childViewController(for nodeId: UUID) -> NSViewController? {
        return childNodeMap[nodeId]
    }

    /// Insert a new child panel at the specified index
    public func insertChild(_ childPanel: Panel, at index: Int) {
        guard panel.group != nil else {
            DockLog.fault(.split, "insertChild: panel has no group content; ignoring")
            return
        }
        let insertIndex = max(0, min(index, group.children.count))

        // Update model
        var g = group
        g.children.insert(childPanel, at: insertIndex)
        let count = g.children.count
        g.proportions = Array(repeating: 1.0 / CGFloat(count), count: count)
        self.group = g

        // Create and insert view controller
        let childVC = createViewController(for: childPanel)
        let item = NSSplitViewItem(viewController: childVC)
        item.canCollapse = false
        item.holdingPriority = Self.itemHoldingPriority
        item.minimumThickness = 100
        item.preferredThicknessFraction = 1.0 / CGFloat(count)

        insertSplitViewItem(item, at: insertIndex)
        childNodeMap[childPanel.id] = childVC

        // Siblings share the new even distribution.
        for (i, sibling) in splitViewItems.enumerated() where i != insertIndex && i < g.proportions.count {
            sibling.preferredThicknessFraction = g.proportions[i]
        }
    }

    /// Move an existing child (same view controller, same model child) from
    /// one index to another. The matching proportion moves with the child (the
    /// view keeps its size when re-inserted), so the model keeps describing
    /// what is on screen. No-op for equal or out-of-range indices.
    public func moveChild(from sourceIndex: Int, to destinationIndex: Int) {
        let count = group.children.count
        guard sourceIndex != destinationIndex,
              sourceIndex >= 0, sourceIndex < count,
              destinationIndex >= 0, destinationIndex < count,
              splitViewItems.count == count else { return }

        // Update model: the proportion travels with its child
        var g = group
        let child = g.children.remove(at: sourceIndex)
        g.children.insert(child, at: destinationIndex)
        if g.proportions.count == count {
            let proportion = g.proportions.remove(at: sourceIndex)
            g.proportions.insert(proportion, at: destinationIndex)
        }
        self.group = g

        // Re-insert the same item so the view controller keeps its identity
        let item = splitViewItems[sourceIndex]
        removeSplitViewItem(item)
        insertSplitViewItem(item, at: destinationIndex)
        for (i, sibling) in splitViewItems.enumerated() where i < g.proportions.count {
            sibling.preferredThicknessFraction = g.proportions[i]
        }
    }

    /// Remove a child at the specified index (dock-specific, different from NSViewController)
    public func removeDockChild(at index: Int) {
        guard index >= 0 && index < group.children.count else { return }

        let panelId = group.children[index].id

        // Update model
        var g = group
        g.children.remove(at: index)
        let count = max(1, g.children.count)
        g.proportions = Array(repeating: 1.0 / CGFloat(count), count: count)
        self.group = g

        // Remove view controller
        if index < splitViewItems.count {
            removeSplitViewItem(splitViewItems[index])
        }
        childNodeMap.removeValue(forKey: panelId)

        // Notify delegate if we're now empty
        if group.children.isEmpty {
            dockDelegate?.splitViewController(self, childDidBecomeEmpty: 0)
        }
    }

    /// Replace a child panel with a new panel
    public func replaceChild(at index: Int, with newPanel: Panel) {
        guard index >= 0 && index < group.children.count else { return }

        let oldPanelId = group.children[index].id
        childNodeMap.removeValue(forKey: oldPanelId)

        var g = group
        g.children[index] = newPanel
        self.group = g

        let newVC = createViewController(for: newPanel)
        if index < splitViewItems.count {
            removeSplitViewItem(splitViewItems[index])
        }

        let item = NSSplitViewItem(viewController: newVC)
        item.canCollapse = false
        item.holdingPriority = Self.itemHoldingPriority
        item.minimumThickness = 100
        if index < group.proportions.count {
            item.preferredThicknessFraction = group.proportions[index]
        }
        insertSplitViewItem(item, at: index)

        childNodeMap[newPanel.id] = newVC
    }

    /// Split a child in a direction
    public func splitChild(at index: Int, direction: DockSplitDirection, withNewPanel newPanel: Panel) {
        guard index >= 0 && index < group.children.count else { return }

        let existingPanel = group.children[index]

        // Determine new split axis
        let newAxis: SplitAxis = (direction == .left || direction == .right) ? .horizontal : .vertical

        // Create new split panel containing existing and new
        let insertFirst = (direction == .left || direction == .top)
        let children = insertFirst ? [newPanel, existingPanel] : [existingPanel, newPanel]

        let newSplitPanel = Panel(
            content: .group(PanelGroup(
                children: children,
                axis: newAxis,
                style: .split
            ))
        )

        // Replace the child with the new split
        replaceChild(at: index, with: newSplitPanel)
    }

    // MARK: - Reconciliation Support

    /// Update the split axis (for reconciliation)
    public func updateAxis(_ axis: SplitAxis) {
        guard panel.group != nil else {
            DockLog.fault(.split, "updateAxis: panel has no group content; ignoring")
            return
        }
        var g = group
        g.axis = axis
        self.group = g
        splitView.isVertical = axis == .horizontal
    }

    /// Set the proportions for children (for reconciliation).
    /// Updates the model and each item's preferredThicknessFraction. On a
    /// split with a usable size the dividers move now; otherwise the
    /// proportions stay pending and `viewDidLayout` applies them.
    public func setProportions(_ proportions: [CGFloat]) {
        guard panel.group != nil, proportions.count == group.proportions.count else { return }
        var g = group
        g.proportions = proportions
        self.group = g
        for (index, proportion) in proportions.enumerated() where index < splitViewItems.count {
            splitViewItems[index].preferredThicknessFraction = proportion
        }
        guard proportions.count > 1, splitViewItems.count == proportions.count else {
            pendingProportions = nil
            return
        }
        pendingProportions = proportions
        if hasUsableSize {
            splitView.layoutSubtreeIfNeeded()
            applyPendingProportions(readBack: true)
        }
    }

    // MARK: - Applying proportions

    /// The split's length along its axis.
    private var axisLength: CGFloat {
        group.axis == .horizontal ? splitView.bounds.width : splitView.bounds.height
    }

    /// A split is usable once it is in a window and long enough for every
    /// item's minimum thickness plus the dividers between them.
    private var hasUsableSize: Bool {
        guard splitView.window != nil, splitViewItems.count > 1 else { return false }
        let dividers = splitView.dividerThickness * CGFloat(splitViewItems.count - 1)
        let minimum = splitViewItems.reduce(0) { $0 + $1.minimumThickness }
        return axisLength >= minimum + dividers
    }

    /// True while the item frames have not caught up with dividers just moved:
    /// during `setPosition`, and, when it ran inside a layout pass, until the
    /// next turn of the run loop. Resize notifications in that time would read
    /// transient frames and overwrite the proportions that were just applied.
    private var isMovingDividers = false

    /// Move the dividers to the pending proportions. The model already holds
    /// them. With `readBack`, run a layout pass and sync the model from the
    /// views once. Inside a layout pass (`viewDidLayout`) that is not possible
    /// (the item frames only follow in the next pass), so the sync waits for
    /// the next turn of the run loop.
    private func applyPendingProportions(readBack: Bool) {
        guard let proportions = pendingProportions,
              proportions.count == splitViewItems.count, hasUsableSize else { return }
        pendingProportions = nil
        isMovingDividers = true
        let thickness = splitView.dividerThickness
        let available = axisLength - thickness * CGFloat(proportions.count - 1)
        var targets: [CGFloat] = []
        var cumulative: CGFloat = 0
        for dividerIndex in 0..<(proportions.count - 1) {
            cumulative += proportions[dividerIndex]
            targets.append(available * cumulative + thickness * CGFloat(dividerIndex))
        }
        for _ in 0..<6 {
            let current = dividerPositions(thickness: thickness)
            if zip(current, targets).allSatisfy({ abs($0 - $1) < 0.5 }) { break }
            // A divider moves within the room its neighbours leave. Those that go left move
            // first, left to right; then those that go right, right to left: each move goes into
            // room an earlier one made. A layout pass after each makes the next one see it.
            let goingLeft = targets.indices.filter { targets[$0] < current[$0] }
            let goingRight = targets.indices.filter { targets[$0] >= current[$0] }.reversed()
            for dividerIndex in goingLeft + goingRight {
                splitView.setPosition(targets[dividerIndex], ofDividerAt: dividerIndex)
                if readBack { splitView.layoutSubtreeIfNeeded() }
            }
        }
        guard readBack else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isMovingDividers = false
                // Removed from its window meanwhile (a rebuilt layout): it is no longer in
                // the layout, and its proportions are nobody's to report.
                guard self.splitView.window != nil else { return }
                self.updateProportionsFromSplitView()
            }
            return
        }
        // The split is autolayout-driven: item frames follow the new divider
        // positions only after a layout pass.
        splitView.layoutSubtreeIfNeeded()
        isMovingDividers = false
        updateProportionsFromSplitView()
    }

    /// Where the dividers are now: the lengths of the items before each, and the dividers before it.
    private func dividerPositions(thickness: CGFloat) -> [CGFloat] {
        var positions: [CGFloat] = []
        var laidOut: CGFloat = 0
        for item in splitViewItems.dropLast() {
            let frame = item.viewController.view.frame
            laidOut += (group.axis == .horizontal ? frame.width : frame.height) + (positions.isEmpty ? 0 : thickness)
            positions.append(laidOut)
        }
        return positions
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        guard pendingProportions != nil, !applyIsScheduled else { return }
        applyIsScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyIsScheduled = false
            guard self.splitView.window != nil else { return }
            self.applyPendingProportions(readBack: true)
        }
    }
    private var applyIsScheduled = false

    /// Apply a new Panel in place. When child ids match old ids in the same
    /// order, recurses into existing child VCs via `DockStageReconcilable` and
    /// updates axis + proportions only. Structural changes fall back to
    /// `buildChildren` (which rebuilds split items; rare in the governor emit
    /// path). No-op for identical panels.
    public func reconcile(newPanel: Panel) {
        guard case .group(let newGroup) = newPanel.content, newGroup.style == .split else {
            return
        }
        let oldGroup = self.group
        let oldChildIds = oldGroup.children.map { $0.id }
        let newChildIds = newGroup.children.map { $0.id }

        if newGroup.axis != oldGroup.axis {
            updateAxis(newGroup.axis)
        }

        if oldChildIds == newChildIds {
            var g = self.group
            g.children = newGroup.children
            self.group = g

            for childPanel in newGroup.children {
                if let childVC = childNodeMap[childPanel.id] as? DockStageReconcilable {
                    childVC.reconcile(newPanel: childPanel)
                }
            }

            if newGroup.proportions.count == newGroup.children.count,
               newGroup.proportions != oldGroup.proportions {
                setProportions(newGroup.proportions)
            }
        } else {
            self.panel = newPanel
            buildChildren()
        }
    }
}

// MARK: - NSSplitViewDelegate

extension DockSplitViewController {
    public override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        updateProportionsFromSplitView()
    }

    /// Read current divider positions back into the model. Fires for every
    /// subview resize — user drag, window resize, layout pass. We just write
    /// what NSSplitView decided; no feedback, no corrections. If it's not
    /// what the user wanted, the governor re-sends via setProportions.
    private func updateProportionsFromSplitView() {
        guard splitViewItems.count > 1, pendingProportions == nil, !isMovingDividers else { return }

        let totalSize = group.axis == .horizontal ?
            splitView.bounds.width : splitView.bounds.height

        guard totalSize > 0 else { return }

        var proportions: [CGFloat] = []
        for item in splitViewItems {
            let itemSize = group.axis == .horizontal ?
                item.viewController.view.bounds.width :
                item.viewController.view.bounds.height
            proportions.append(itemSize / totalSize)
        }
        let sum = proportions.reduce(0, +)
        if sum > 0 {
            proportions = proportions.map { $0 / sum }
        }

        // Skip degenerate pre-layout reads that would flatten a pane to near-zero.
        if proportions.contains(where: { $0 < 0.01 }) { return }

        var g = group
        g.proportions = proportions
        self.group = g
        dockDelegate?.splitViewController(self, didUpdateProportions: proportions)
        // Notification fallback: the regular delegate chain doesn't bubble for
        // splits that live inside a nested stage host (DockStageHostView's
        // adapter is a dead-end by design). Host apps that want to persist
        // layout state can listen to this notification once and catch every
        // splitter change, no matter where it lives in the tree.
        NotificationCenter.default.post(
            name: .dockProportionsDidChange,
            object: self,
            userInfo: ["groupId": panel.id, "proportions": proportions]
        )
    }
}

public extension Notification.Name {
    /// Posted by `DockSplitViewController` when its proportions change. The
    /// userInfo carries `"groupId": UUID` and `"proportions": [CGFloat]`.
    /// This is a process-wide signal — host apps observe it once and don't
    /// need to walk the delegate chain (nested-stage paths don't bubble).
    static let dockProportionsDidChange = Notification.Name("DockKit.proportionsDidChange")

    /// Posted by `DockTabGroupViewController` when its active tab changes
    /// (user click or swipe). userInfo carries `"groupId": UUID` and
    /// `"activeIndex": Int`. Same rationale as `dockProportionsDidChange` —
    /// a single signal that doesn't depend on bubbling through nested stages.
    static let dockActiveTabDidChange = Notification.Name("DockKit.activeTabDidChange")

    /// Posted by `DockLayoutManager` when its focused panel changes (object:
    /// the manager). userInfo carries `"panelId": UUID` when a panel is focused.
    static let dockFocusedPanelDidChange = Notification.Name("DockKit.focusedPanelDidChange")

    /// Posted by `DockSplitViewController` when the person starts dragging one of
    /// its dividers (object: the controller). userInfo carries `"groupId": UUID`
    /// and `"dividerIndex": Int`. Always followed by `dockDividerDragDidEnd`.
    static let dockDividerDragDidBegin = Notification.Name("DockKit.dividerDragDidBegin")

    /// Posted when that drag ends (mouse up). Same object and userInfo as the begin.
    static let dockDividerDragDidEnd = Notification.Name("DockKit.dividerDragDidEnd")
}

// NOTE: Do NOT implement splitView(_:constrainMinCoordinate:ofSubviewAt:) or
// splitView(_:constrainMaxCoordinate:ofSubviewAt:) - they are incompatible with
// NSSplitViewController's autolayout. Use NSSplitViewItem.minimumThickness instead.

/// Sets the tab swipe and the tab-switch animation on every split and tab
/// group of the tree under `root`, in place: no controller is rebuilt and no
/// panel re-parented. Nested stage hosts are not followed.
@MainActor func applyTabSwitchSettings(to root: NSViewController?, swipesBetweenTabs: Bool, animatesTabSwitch: Bool) {
    if let group = root as? DockTabGroupViewController {
        group.swipesBetweenTabs = swipesBetweenTabs
        group.animatesTabSwitch = animatesTabSwitch
    } else if let split = root as? DockSplitViewController {
        split.swipesBetweenTabs = swipesBetweenTabs
        split.animatesTabSwitch = animatesTabSwitch
        for item in split.splitViewItems {
            applyTabSwitchSettings(to: item.viewController, swipesBetweenTabs: swipesBetweenTabs, animatesTabSwitch: animatesTabSwitch)
        }
    }
}
