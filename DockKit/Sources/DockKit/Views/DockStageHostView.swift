import AppKit

/// Delegate for stage host view events.
///
/// All `didRequest*` methods are **proposals**: DockKit detects a user gesture and asks the
/// delegate what to do. Default implementations apply the change directly.
@MainActor public protocol DockStageHostViewDelegate: AnyObject {
    /// Called when the active stage changes
    func stageHostView(_ view: DockStageHostView, didSwitchToStageAt index: Int)

    /// Called before a panel is torn off. Return false to prevent tearing.
    func stageHostView(_ view: DockStageHostView, willTearPanel panel: any DockablePanel, at screenPoint: NSPoint) -> Bool

    /// Called after a panel was torn off into a new window
    func stageHostView(_ view: DockStageHostView, didTearPanel panel: any DockablePanel, to newWindow: DockStageHostWindow)

    // MARK: - Proposals

    /// User dropped a tab into a group. The delegate should apply the move or ignore to cancel.
    func stageHostView(_ view: DockStageHostView, didRequestMovePanel panelId: UUID,
                       toGroup targetGroupId: UUID, at index: Int)

    /// User dropped a tab on a split zone. The delegate should apply the split or ignore to cancel.
    func stageHostView(_ view: DockStageHostView, didRequestSplit direction: DockSplitDirection,
                       withPanelId panelId: UUID, in groupId: UUID)

    /// User clicked the close button on a stage.
    func stageHostView(_ view: DockStageHostView, didRequestCloseStageAt index: Int)

    /// User clicked the close button on a tab.
    func stageHostView(_ view: DockStageHostView, didRequestClosePanel panelId: UUID)

    /// User clicked the "+" button on the stage header.
    func stageHostViewDidRequestNewStage(_ view: DockStageHostView)

    /// User clicked a "+" button in a tab bar.
    /// `actionId` identifies which `PanelAddAction` was tapped, or nil for the
    /// default single-button case.
    func stageHostView(_ view: DockStageHostView, didRequestNewPanelIn groupId: UUID, actionId: String?)

    /// Called during drag to check if a panel can be dropped in a target group/zone.
    func stageHostView(_ view: DockStageHostView, canMovePanel panelId: UUID,
                       toGroup targetGroupId: UUID, at zone: DockDropZone) -> Bool

    // MARK: - Legacy

    /// Called when a tab is received via drag. Deprecated — use didRequestMovePanel instead.
    func stageHostView(_ view: DockStageHostView, didReceiveTab tabInfo: DockTabDragInfo, in tabGroup: DockTabGroupViewController, at index: Int)

    /// Called when a split is requested. Deprecated — use didRequestSplit instead.
    func stageHostView(_ view: DockStageHostView, wantsToSplit direction: DockSplitDirection, withPanelId panelId: UUID, in tabGroup: DockTabGroupViewController)
}

/// Default implementations
public extension DockStageHostViewDelegate {
    func stageHostView(_ view: DockStageHostView, didSwitchToStageAt index: Int) {}
    func stageHostView(_ view: DockStageHostView, willTearPanel panel: any DockablePanel, at screenPoint: NSPoint) -> Bool { true }
    func stageHostView(_ view: DockStageHostView, didTearPanel panel: any DockablePanel, to newWindow: DockStageHostWindow) {}

    func stageHostView(_ view: DockStageHostView, didRequestMovePanel panelId: UUID, toGroup targetGroupId: UUID, at index: Int) {
        view.controller.handleChildReceived(panelId, in: targetGroupId, at: index)
    }

    func stageHostView(_ view: DockStageHostView, didRequestSplit direction: DockSplitDirection, withPanelId panelId: UUID, in groupId: UUID) {
        view.controller.handleSplit(groupId: groupId, direction: direction, withPanelId: panelId)
    }

    func stageHostView(_ view: DockStageHostView, didRequestCloseStageAt index: Int) {
        view.controller.removeStage(at: index)
    }

    func stageHostView(_ view: DockStageHostView, didRequestClosePanel panelId: UUID) {
        view.controller.handleChildClosed(panelId)
    }

    func stageHostViewDidRequestNewStage(_ view: DockStageHostView) {
        view.addNewStage()
    }

    func stageHostView(_ view: DockStageHostView, didRequestNewPanelIn groupId: UUID, actionId: String?) {}

    func stageHostView(_ view: DockStageHostView, canMovePanel panelId: UUID, toGroup targetGroupId: UUID, at zone: DockDropZone) -> Bool { true }

    // Legacy defaults
    func stageHostView(_ view: DockStageHostView, didReceiveTab tabInfo: DockTabDragInfo, in tabGroup: DockTabGroupViewController, at index: Int) {}
    func stageHostView(_ view: DockStageHostView, wantsToSplit direction: DockSplitDirection, withPanelId panelId: UUID, in tabGroup: DockTabGroupViewController) {}
}

/// A view that hosts multiple stages with swipe gesture navigation.
/// This is the view-based equivalent of DockStageHostWindow, allowing stage hosts
/// to be nested inside other layouts (Version 3 feature).
///
/// Structure:
/// ┌─────────────────────────────────────────┐
/// │  Stage Header (selection UI)          │  ← Fixed height, shows stage icons/titles
/// ├─────────────────────────────────────────┤
/// │                                         │
/// │       Stage Container                 │  ← Shows active stage's layout
/// │       (animated transitions)            │
/// │                                         │
/// └─────────────────────────────────────────┘
///
/// Accepts a `Panel` with `.group(PanelGroup)` content where `style == .stages`.
/// Each child of the group is a stage panel.
public class DockStageHostView: NSView {

    // MARK: - Properties

    /// Unique identifier for this host
    public let hostId: UUID

    /// Controller that manages state and operations
    public let controller: StageHostController

    /// Delegate for host view events
    public weak var delegate: DockStageHostViewDelegate?

    /// Delegate for bubbling swipe gestures to parent stage host
    public weak var swipeGestureDelegate: SwipeGestureDelegate? {
        didSet {
            containerView?.swipeGestureDelegate = swipeGestureDelegate
        }
    }

    // MARK: - Forwarding Properties

    /// The root panel (forwarded from controller)
    public var stageHostPanel: Panel { controller.panel }

    /// Panel provider for looking up panels by ID (forwarded to controller)
    public var panelProvider: ((UUID) -> (any DockablePanel)?)? {
        get { controller.panelProvider }
        set { controller.panelProvider = newValue }
    }

    /// Group style for tabs and stage indicators
    public var groupStyle: PanelGroupStyle {
        get { controller.groupStyle }
        set {
            controller.groupStyle = newValue
            headerView?.groupStyle = newValue
            containerView?.groupStyle = newValue
        }
    }

    /// Check if view is empty (all stages have no panels)
    public var isEmpty: Bool { controller.isEmpty }

    // MARK: - Views

    private var headerView: DockStageHeaderView!
    private var containerView: DockStageContainerView!
    private var headerHeightConstraint: NSLayoutConstraint!

    // MARK: - Initialization

    public init(
        id: UUID = UUID(),
        panel: Panel,
        panelProvider: ((UUID) -> (any DockablePanel)?)? = nil
    ) {
        self.hostId = id
        self.controller = StageHostController(panel: panel)

        super.init(frame: .zero)

        controller.panelProvider = panelProvider
        controller.delegate = self

        setupViews()
        loadStages()
    }

    /// Initialize with a controller (for shared controller scenarios)
    public init(id: UUID = UUID(), controller: StageHostController) {
        self.hostId = id
        self.controller = controller

        super.init(frame: .zero)

        controller.delegate = self

        setupViews()
        loadStages()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Setup

    private func setupViews() {
        wantsLayer = true

        headerView = DockStageHeaderView()
        headerView.delegate = self
        headerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerView)

        containerView = DockStageContainerView()
        containerView.delegate = self
        containerView.swipeGestureDelegate = swipeGestureDelegate
        containerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(containerView)

        headerHeightConstraint = headerView.heightAnchor.constraint(equalToConstant: DockStageHeaderView.headerHeight)

        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerView.topAnchor.constraint(equalTo: topAnchor),
            headerHeightConstraint,

            containerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            containerView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            containerView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func loadStages() {
        headerView.setStages(controller.stages, activeIndex: controller.activeStageIndex)
        containerView.setStages(controller.stages, activeIndex: controller.activeStageIndex)

        // Apply header style from model
        if controller.effectiveHeaderStyle == .thumbnails {
            let newHeight = headerView.setThumbnailMode(true)
            headerHeightConstraint.constant = newHeight
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self = self else { return }
            let thumbnails = self.containerView.captureStageThumbnails()
            self.headerView.setThumbnails(thumbnails)
        }
    }

    // MARK: - Public API

    /// Switch to a specific stage
    public func switchToStage(at index: Int, animated: Bool = true) {
        controller.switchToStage(at: index)
        containerView.switchToStage(at: index, animated: animated)
        headerView.setActiveIndex(index)
    }

    /// Update the root panel
    public func updateStageHostPanel(_ newPanel: Panel) {
        let stageCountChanged = controller.stages.count != (newPanel.group?.children.count ?? 0)
        controller.updatePanel(newPanel)

        if stageCountChanged && (newPanel.group?.style == .thumbnails) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self = self else { return }
                let thumbnails = self.containerView.captureStageThumbnails()
                self.headerView.setThumbnails(thumbnails)
            }
        }
    }

    /// Check if view contains a specific panel
    public func containsPanel(_ panelId: UUID) -> Bool {
        controller.containsPanel(panelId)
    }

    /// Add a new empty stage
    @discardableResult
    public func addNewStage(title: String? = nil, iconName: String? = nil) -> Panel {
        controller.addNewStage(title: title, iconName: iconName)
    }

    /// Remove a panel from any stage
    @discardableResult
    public func removePanel(_ panelId: UUID) -> Bool {
        controller.removePanel(panelId)
    }

    /// Toggle slow motion for debugging
    public var slowMotionEnabled: Bool {
        get { containerView.slowMotionEnabled }
        set { containerView.slowMotionEnabled = newValue }
    }

    /// Toggle thumbnail mode
    public var thumbnailModeEnabled: Bool {
        get { containerView.groupStyle == .thumbnails }
        set { containerView.groupStyle = newValue ? .thumbnails : .tabs }
    }

    /// Whether to show debug controls (Thumbs/Slow toggles) in the header
    public var showDebugControls: Bool {
        get { headerView?.showDebugControls ?? true }
        set { headerView?.showDebugControls = newValue }
    }

    /// Set custom trailing items (buttons/controls) in the stage header
    /// These appear to the right of the stage thumbnails/tabs
    public func setHeaderTrailingItems(_ views: [NSView]) {
        headerView?.setTrailingItems(views)
    }

    /// Add a single trailing item to the stage header
    public func addHeaderTrailingItem(_ view: NSView) {
        headerView?.addTrailingItem(view)
    }

    /// Remove all custom trailing items from the stage header
    public func clearHeaderTrailingItems() {
        headerView?.clearTrailingItems()
    }
}

// MARK: - StageHostControllerDelegate

extension DockStageHostView: StageHostControllerDelegate {
    public func controller(_ controller: StageHostController, didUpdateLayout layout: Panel, forStageAt index: Int) {
        containerView.updateStageLayout(layout, forStageAt: index)

        // Recapture thumbnails after layout changes
        if controller.groupStyle == .thumbnails {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self = self else { return }
                let thumbnails = self.containerView.captureStageThumbnails()
                self.headerView.setThumbnails(thumbnails)
            }
        }
    }

    public func controller(_ controller: StageHostController, didUpdateStages stages: [Panel], activeIndex: Int) {
        headerView.setStages(stages, activeIndex: activeIndex)
        containerView.setStages(stages, activeIndex: activeIndex)

        if controller.groupStyle == .thumbnails {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self = self else { return }
                let thumbnails = self.containerView.captureStageThumbnails()
                self.headerView.setThumbnails(thumbnails)
            }
        }
    }

    public func controller(_ controller: StageHostController, didSwitchToStage index: Int) {
        delegate?.stageHostView(self, didSwitchToStageAt: index)
    }

    public func controller(_ controller: StageHostController, didDetachPanel panel: any DockablePanel, at screenPoint: NSPoint) {
        let childWindow = DockStageHostWindow(
            singlePanel: panel,
            at: screenPoint,
            panelProvider: panelProvider
        )
        childWindow.makeKeyAndOrderFront(nil)
        panel.panelDidDock(at: .floating)
        delegate?.stageHostView(self, didTearPanel: panel, to: childWindow)
    }
}

// MARK: - DockStageHeaderViewDelegate

extension DockStageHostView: DockStageHeaderViewDelegate {
    public func stageHeader(_ header: DockStageHeaderView, didSelectStageAt index: Int) {
        switchToStage(at: index, animated: true)
        delegate?.stageHostView(self, didSwitchToStageAt: index)
    }

    public func stageHeader(_ header: DockStageHeaderView, didToggleSlowMotion enabled: Bool) {
        containerView.slowMotionEnabled = enabled
    }

    public func stageHeader(_ header: DockStageHeaderView, didToggleThumbnailMode enabled: Bool) {
        // Propagate to tab groups so they switch between text tabs and thumbnail buttons
        self.groupStyle = enabled ? .thumbnails : .tabs

        let newHeight = headerView.setThumbnailMode(enabled)

        if enabled {
            let thumbnails = containerView.captureStageThumbnails()
            headerView.setThumbnails(thumbnails)
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.allowsImplicitAnimation = true
            headerHeightConstraint.constant = newHeight
            self.layoutSubtreeIfNeeded()
        }
    }

    public func stageHeaderDidRequestNewStage(_ header: DockStageHeaderView) {
        delegate?.stageHostViewDidRequestNewStage(self)
    }

    public func stageHeader(_ header: DockStageHeaderView, didReceiveTab tabInfo: DockTabDragInfo, onStageAt targetIndex: Int) {
        controller.handleChildMovedToStage(tabInfo.tabId, targetStageIndex: targetIndex)
    }

    public func stageHeader(_ header: DockStageHeaderView, didCloseStageAt index: Int) {
        delegate?.stageHostView(self, didRequestCloseStageAt: index)
    }
}

// MARK: - DockStageContainerViewDelegate

extension DockStageHostView: DockStageContainerViewDelegate {
    public func stageContainerDidBeginSwipeGesture(_ container: DockStageContainerView) {
        // Optional: notify delegate
    }

    public func stageContainerDidEndSwipeGesture(_ container: DockStageContainerView) {
        // Optional: notify delegate
    }

    public func stageContainer(_ container: DockStageContainerView, didBeginSwipingTo index: Int) {
        headerView.highlightStage(at: index)
    }

    public func stageContainer(_ container: DockStageContainerView, didSwitchTo index: Int) {
        controller.completeStageSwitch(to: index)
        headerView.clearSwipeHighlight()
        headerView.setActiveIndex(index)
        delegate?.stageHostView(self, didSwitchToStageAt: index)
    }

    public func stageContainer(_ container: DockStageContainerView, panelForId id: UUID) -> (any DockablePanel)? {
        panelProvider?(id)
    }

    public func stageContainer(_ container: DockStageContainerView, didReceiveTab tabInfo: DockTabDragInfo, in tabGroup: DockTabGroupViewController, at index: Int) {
        // Route through proposal — delegate decides whether to apply
        if let delegate = delegate {
            delegate.stageHostView(self, didRequestMovePanel: tabInfo.tabId,
                                   toGroup: tabGroup.panel.id, at: index)
        } else {
            controller.handleChildReceived(tabInfo.tabId, title: tabInfo.title, iconName: tabInfo.iconName, in: tabGroup.panel.id, at: index)
        }
    }

    public func stageContainer(_ container: DockStageContainerView, wantsToDetachPanel panelId: UUID, from tabGroup: DockTabGroupViewController, at screenPoint: NSPoint) {
        guard let panel = panelProvider?(panelId) else { return }

        let allowTear = delegate?.stageHostView(self, willTearPanel: panel, at: screenPoint) ?? true
        guard allowTear else { return }

        controller.handleDetach(panelId: panelId, at: screenPoint)
    }

    public func stageContainer(_ container: DockStageContainerView, wantsToSplit direction: DockSplitDirection, withPanelId panelId: UUID, in tabGroup: DockTabGroupViewController) {
        // Route through proposal — delegate decides whether to apply
        if let delegate = delegate {
            delegate.stageHostView(self, didRequestSplit: direction,
                                   withPanelId: panelId, in: tabGroup.panel.id)
        } else {
            controller.handleSplit(groupId: tabGroup.panel.id, direction: direction, withPanelId: panelId)
        }
    }

    public func stageContainer(_ container: DockStageContainerView, didClosePanel panelId: UUID) {
        delegate?.stageHostView(self, didRequestClosePanel: panelId)
    }

    public func stageContainer(_ container: DockStageContainerView, didRequestNewPanelIn groupId: UUID, actionId: String?) {
        delegate?.stageHostView(self, didRequestNewPanelIn: groupId, actionId: actionId)
    }

    public func stageContainer(_ container: DockStageContainerView, canAcceptPanel panelId: UUID, in tabGroup: DockTabGroupViewController, at zone: DockDropZone) -> Bool {
        delegate?.stageHostView(self, canMovePanel: panelId, toGroup: tabGroup.panel.id, at: zone) ?? true
    }

    public func stageContainer(_ container: DockStageContainerView, didUpdateProportions proportions: [CGFloat], forGroup groupId: UUID) {
        controller.updateProportions(groupId: groupId, proportions: proportions)
    }
}
