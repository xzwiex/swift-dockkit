import AppKit

/// Tells panels whether their content is shown (`panelVisibilityDidChange`).
/// Remembers the last value each panel was told, whichever tab group told it, so
/// a panel moved between groups is never told the same value twice in a row.
@MainActor enum PanelVisibilityReporter {
    /// Weak on the panel.
    private static let reported = NSMapTable<AnyObject, NSNumber>.weakToStrongObjects()

    static func report(_ isVisible: Bool, of dockablePanel: any DockablePanel) {
        let key = dockablePanel as AnyObject
        if let last = reported.object(forKey: key), last.boolValue == isVisible { return }
        reported.setObject(NSNumber(value: isVisible), forKey: key)
        dockablePanel.panelVisibilityDidChange(isVisible)
    }
}

/// Root NSView for DockTabGroupViewController. Installs a local scroll-event
/// monitor so plain two-finger horizontal swipes are intercepted before they
/// can be consumed by content subviews (webviews, terminals, scroll views),
/// mirroring the approach `DockStageContainerView` uses for Shift-swipes.
///
/// Shift-held swipes are always passed through so the enclosing stage
/// container can handle them. Events are also passed through when a nested
/// swipeable carousel (another tab group or stage container) sits under the
/// mouse, so the innermost carousel handles the gesture first and bubbles
/// up when it reaches its edge.
final class DockTabGroupRootView: NSView {
    weak var controller: DockTabGroupViewController?

    // nonisolated(unsafe): only touched on the main actor, and by `deinit` when nothing else references the view.
    nonisolated(unsafe) private var scrollEventMonitor: Any?
    /// True while this view's monitor owns a physical gesture and routes all its scroll events to the controller.
    var isInterceptingHorizontalGesture = false

    /// The group stops taking swipes: the pin goes too. The monitor returns early while swipes are off, so the
    /// gesture's end events would never clear it, and once swipes were turned back on it would route (and swallow)
    /// every scroll event until a trackpad gesture ended.
    func dropGesturePin() {
        isInterceptingHorizontalGesture = false
    }

    deinit {
        if let monitor = scrollEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            setupScrollEventMonitor()
        } else if let monitor = scrollEventMonitor {
            NSEvent.removeMonitor(monitor)
            scrollEventMonitor = nil
            isInterceptingHorizontalGesture = false
        }
    }

    private func setupScrollEventMonitor() {
        guard scrollEventMonitor == nil else { return }

        scrollEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self = self else { return event }

            // Window-scope guard — never react to events targeted at other windows.
            guard let eventWindow = event.window, eventWindow == self.window else { return event }

            // The host turned the tab swipe off, or the group is gone: the content under the cursor gets its scrolls.
            guard self.controller?.swipesBetweenTabs ?? false else { return event }

            // If we already own an in-progress gesture, route every subsequent event
            // to our controller regardless of where the cursor has moved, what
            // modifiers are held, or whether a nested swipeable now sits under the
            // cursor. The pin releases on .ended / .cancelled / momentum-end below.
            if self.isInterceptingHorizontalGesture {
                if let controller = self.controller {
                    _ = controller.handleCarouselScroll(event)
                }
                if event.phase == .ended || event.phase == .cancelled ||
                   event.momentumPhase == .ended || event.momentumPhase == .cancelled {
                    self.isInterceptingHorizontalGesture = false
                }
                return nil
            }

            // Capture-decision gates: only used to decide whether a *new* gesture
            // should be owned by this monitor. Once owned (above), they no longer apply.
            let locationInSelf = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(locationInSelf) else { return event }

            // Shift belongs to stage navigation — let it pass so the stage container's
            // monitor can handle it.
            if event.modifierFlags.contains(.shift) {
                return event
            }

            // If there's a nested swipeable carousel under the mouse, let it handle
            // first. The innermost carousel will bubble back up to us when at its edge.
            if self.hasNestedSwipeableAt(point: locationInSelf) {
                return event
            }

            // Only trackpad gesture events (ignore legacy mouse wheel ticks)
            let isGestureEvent = event.phase != [] || event.momentumPhase != []
            guard isGestureEvent else { return event }

            // Decide horizontal-dominance once per gesture at .began. Once set, the
            // short-circuit at the top of the closure takes over for the rest of
            // the gesture.
            if event.phase == .began {
                let isHorizontalDominant = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 0.5
                if isHorizontalDominant {
                    self.isInterceptingHorizontalGesture = true
                    if let controller = self.controller {
                        _ = controller.handleCarouselScroll(event)
                    }
                    return nil
                }
            }

            return event
        }
    }

    /// Returns true if there is a nested swipeable carousel (another tab group
    /// or a stage container) at the given point in our coordinates.
    private func hasNestedSwipeableAt(point: NSPoint) -> Bool {
        return findNestedSwipeableAt(point: point, in: self) != nil
    }

    private func findNestedSwipeableAt(point: NSPoint, in view: NSView) -> NSView? {
        for subview in view.subviews {
            let pointInSubview = subview.convert(point, from: self)
            guard subview.bounds.contains(pointInSubview) else { continue }

            if let nested = subview as? DockTabGroupRootView, nested !== self {
                return nested
            }
            if subview is DockStageContainerView {
                return subview
            }

            if let found = findNestedSwipeableAt(point: point, in: subview) {
                return found
            }
        }
        return nil
    }

    override func scrollWheel(with event: NSEvent) {
        // Fallback path — most plain swipes are caught by the monitor above.
        // This only fires for events that bypass the monitor (e.g., synthesized
        // events) or land here via responder chain propagation.
        if event.modifierFlags.contains(.shift) || controller?.swipesBetweenTabs == false {
            super.scrollWheel(with: event)
            return
        }
        if let controller = controller, controller.handleCarouselScroll(event) {
            return
        }
        super.scrollWheel(with: event)
    }
}

/// Delegate for tab group events
@MainActor public protocol DockTabGroupViewControllerDelegate: AnyObject {
    func tabGroup(_ tabGroup: DockTabGroupViewController, didDetachPanel panelId: UUID, at screenPoint: NSPoint)
    func tabGroup(_ tabGroup: DockTabGroupViewController, didReceiveTab tabInfo: DockTabDragInfo, at index: Int)
    func tabGroup(_ tabGroup: DockTabGroupViewController, didClosePanel panelId: UUID)
    func tabGroup(_ tabGroup: DockTabGroupViewController, didCloseLastPanel: Bool)
    func tabGroup(_ tabGroup: DockTabGroupViewController, wantsToSplit direction: DockSplitDirection, withPanelId panelId: UUID)
    func tabGroupDidRequestNewTab(_ tabGroup: DockTabGroupViewController)

    /// User clicked the close button on a tab. This is a **proposal** — the delegate
    /// decides whether to actually close. Default: calls removeTab on the tab group.
    func tabGroup(_ tabGroup: DockTabGroupViewController, didRequestClosePanel panelId: UUID, at index: Int)

    /// User clicked a "+" button. This is a **proposal** — the delegate decides
    /// whether to create a new panel. `actionId` identifies which `PanelAddAction`
    /// was tapped, or is nil for the default single-button case (no addActions).
    /// Default: no-op.
    func tabGroup(_ tabGroup: DockTabGroupViewController, didRequestNewPanelIn groupId: UUID, actionId: String?)

    /// During drag: can this panel be dropped in this group/zone?
    /// Must be fast (called on every mouse move). Return false to hide the drop zone.
    func tabGroup(_ tabGroup: DockTabGroupViewController, canAcceptPanel panelId: UUID, at zone: DockDropZone) -> Bool

    /// Tab was reordered within this group (drag within the same tab bar).
    func tabGroupDidReorderTab(_ tabGroup: DockTabGroupViewController)

    /// Active tab changed (user click or swipe). Group's `activeIndex` is already updated.
    func tabGroupDidChangeActiveTab(_ tabGroup: DockTabGroupViewController)
}

/// Optional delegate methods
public extension DockTabGroupViewControllerDelegate {
    func tabGroup(_ tabGroup: DockTabGroupViewController, didClosePanel panelId: UUID) {}
    func tabGroupDidRequestNewTab(_ tabGroup: DockTabGroupViewController) {}
    func tabGroup(_ tabGroup: DockTabGroupViewController, didRequestClosePanel panelId: UUID, at index: Int) {
        tabGroup.removeTab(at: index)
    }
    func tabGroup(_ tabGroup: DockTabGroupViewController, didRequestNewPanelIn groupId: UUID, actionId: String?) {}
    func tabGroup(_ tabGroup: DockTabGroupViewController, canAcceptPanel panelId: UUID, at zone: DockDropZone) -> Bool { true }
    func tabGroupDidReorderTab(_ tabGroup: DockTabGroupViewController) {}
    func tabGroupDidChangeActiveTab(_ tabGroup: DockTabGroupViewController) {}
}

/// A view controller that manages a tab bar and content area
/// This is the leaf node in the dock hierarchy.
///
/// Accepts a `Panel` with `.group(PanelGroup)` content where `style` is `.tabs` or `.thumbnails`.
/// Its children are `Panel` objects with `content: .content`.
///
/// Because `Panel` is a pure Codable struct with no DockablePanel reference,
/// this controller maintains its own mapping of panel ID → DockablePanel,
/// resolved via the `panelProvider` callback.
///
/// Tab contents are laid out side-by-side inside a clip view so that
/// two-finger horizontal swipes produce the same interactive carousel animation
/// as the stage container. At the edge, the swipe bubbles up to
/// `swipeGestureDelegate` (typically a parent stage container).
public class DockTabGroupViewController: NSViewController, DockStageReconcilable {
    public weak var delegate: DockTabGroupViewControllerDelegate?

    /// The panel group this controller represents (a Panel with .group content)
    public private(set) var panel: Panel

    /// Callback to resolve a panel ID to a DockablePanel instance
    /// The host app provides this to supply actual view controllers for content panels
    public var panelProvider: ((UUID) -> (any DockablePanel)?)? {
        didSet { tabBar?.panelProvider = panelProvider }
    }

    /// Parent swipeable carousel — receives bubbled events when this tab group
    /// reaches its edge. Typically set by the enclosing `DockStageContainerView`
    /// or `DockSplitViewController`.
    public weak var swipeGestureDelegate: SwipeGestureDelegate? {
        didSet { carousel.swipeGestureDelegate = swipeGestureDelegate }
    }

    /// Local cache of resolved DockablePanel instances, keyed by panel ID
    private var resolvedPanels: [UUID: any DockablePanel] = [:]

    /// The tab bar
    private var tabBar: DockTabBarView!

    /// Tab bar height constraint (varies based on group style)
    private var tabBarHeightConstraint: NSLayoutConstraint!

    /// The tab bar's place in this controller's view: over the content.
    /// Deactivated while the bar is hosted elsewhere (`tabBarHost`).
    private var tabBarInContentConstraints: [NSLayoutConstraint] = []
    /// The content's top at the bar's bottom; off while the bar is hosted
    /// elsewhere or hidden (a title-bar panel that shows none).
    private var clipBelowBarConstraint: NSLayoutConstraint!
    /// The content at the view's top while the bar is hosted elsewhere or hidden.
    private var contentToTopConstraint: NSLayoutConstraint!
    /// The bar's constraints in its host, while it has one.
    private var tabBarInHostConstraints: [NSLayoutConstraint] = []

    /// This group's tab renderer, over the process-wide one
    /// (`DockTabBarView.tabRenderer`); its `tabBarHeight` is the bar's.
    public var tabRenderer: DockTabRenderer? {
        didSet {
            tabBar?.tabRenderer = tabRenderer
            if tabBar != nil { updateTabBar() }
        }
    }

    /// The trailing "+" button(s) shown; a host with an add path of its own
    /// (or none) turns them off.
    public var showsAddButton: Bool = true {
        didSet { tabBar?.showAddButton = showsAddButton }
    }

    /// A drag of a tab (or title bar) released outside every window may tear
    /// the panel off into a floating window. Off, such a drag changes nothing.
    public var allowsTearOff: Bool = true {
        didSet { tabBar?.allowsTearOff = allowsTearOff }
    }

    /// While the group holds exactly one panel, one title-bar row replaces the
    /// tab strip (see `DockContainerViewController.singlePanelTitleBars`).
    public var singlePanelTitleBars: Bool = false {
        didSet {
            guard tabBar != nil else { return }
            tabBar.showsTitleBar = singlePanelTitleBars
            updateTabBar()
        }
    }

    /// A horizontal two-finger swipe over the group goes to the tab beside
    /// it; a host whose content takes such swipes itself turns it off, and
    /// they reach the content.
    public var swipesBetweenTabs: Bool = true {
        // Turned off in the middle of a swipe, the rest of the gesture (its end included) goes to the content: end it here.
        didSet {
            guard !swipesBetweenTabs else { return }
            carousel.abandonGesture()
            if isViewLoaded { (view as? DockTabGroupRootView)?.dropGesturePin() }
        }
    }

    /// Whether switching tabs animates. On (the default), a tab click or a
    /// programmatic switch springs the carousel across, and every tab of the
    /// group is shown, so reports `panelVisibilityDidChange(true)`, until it
    /// settles. Off, the switch is instant: only the old tab reports hidden
    /// and only the new one visible, once, and no other tab reports anything.
    /// A host that pauses a hidden panel's feed turns it off.
    ///
    /// It governs tab switches, clicks and programmatic ones alike
    /// (`selectTab(at:)`, `activateTab(at:)`, adding or inserting a tab with
    /// `activate`, a reconcile, `DockLayoutManager.focusPanel`), not a
    /// physical swipe: `swipesBetweenTabs` governs that, and a swipe always
    /// animates. Set it on a `DockWindow`, a `DockLayoutManager` or a
    /// `DockContainerViewController` to set it on every group they have and
    /// make.
    public var animatesTabSwitch: Bool = true

    /// A view of the host's where this group's tab bar lives instead of over
    /// its content (a window's own bar, say). The bar is the same view: its
    /// tabs still drag, reorder, tear off and take drops. Nil: the bar comes
    /// back over the content. A container sets it on its root group
    /// (`DockContainerViewController.rootTabBarHost`), and again after every
    /// rebuild; this controller takes the bar back out when it goes away.
    public var tabBarHost: NSView? {
        didSet {
            guard tabBarHost !== oldValue, tabBar != nil else { return }
            placeTabBar()
        }
    }

    /// Clip view that masks the sliding content.
    private var clipView: NSView!

    /// Sliding content view, width = clipView.width * tabCount.
    private var contentView: NSView!

    /// Leading constraint on contentView (animated by the swipe engine).
    private var contentLeadingConstraint: NSLayoutConstraint!

    /// Width constraint on contentView (multiplied by tab count).
    private var contentWidthConstraint: NSLayoutConstraint?

    /// Per-tab wrapper views laid out side-by-side inside `contentView`.
    private var tabContentViews: [UUID: NSView] = [:]

    /// Cached view controllers per tab panel ID.
    private var tabViewControllers: [UUID: NSViewController] = [:]

    /// Drop overlay for split drop zones
    private var dropOverlay: DockDropOverlayView?

    /// Whether drop overlay is visible
    /// Whether this group's drop overlay is shown (read by tests).
    private(set) var isShowingDropOverlay = false

    /// KVO observation for first responder changes
    private var firstResponderObservation: NSKeyValueObservation?

    /// Observers of key status and of the manager's focus, replaced (not added
    /// to) each time the view appears.
    // nonisolated(unsafe): only touched on the main actor, and by `deinit` when nothing else references the controller.
    nonisolated(unsafe) private var focusObservers: [NSObjectProtocol] = []

    /// The swipe carousel gesture engine.
    private let carousel = SwipeCarouselGesture()

    /// How the content of inactive tabs is kept. Starts as `DockKit.inactiveTabContent`.
    /// That is read once, when the tab group is created; existing groups keep their value.
    public var inactiveTabContent: DockInactiveTabContent = DockKit.inactiveTabContent {
        didSet {
            guard inactiveTabContent != oldValue else { return }
            applyTabVisibility()
        }
    }

    /// Whether the carousel is being dragged or springing.
    var isCarouselMoving: Bool { carousel.isMoving }

    /// True when the tab's wrapper is in the content view and not hidden.
    func isTabContentShown(_ panelId: UUID) -> Bool {
        guard let wrapper = tabContentViews[panelId] else { return false }
        return wrapper.superview === contentView && !wrapper.isHidden
    }

    /// The tab whose content holds `view` (a first responder, a hit view), if any.
    func tabPanelId(containing view: NSView) -> UUID? {
        var current: NSView? = view
        while let v = current {
            if let (id, _) = tabContentViews.first(where: { $0.value === v }) {
                return isTabContentShown(id) ? id : nil
            }
            if v === view.window?.contentView { break }
            current = v.superview
        }
        return nil
    }

    /// Whether the responder is a view in this group's content.
    func holdsFirstResponder(_ responder: NSResponder?) -> Bool {
        isFirstResponderInContent(responder)
    }

    public init(panel: Panel = Panel(content: .group(PanelGroup(style: .tabs)))) {
        self.panel = panel
        super.init(nibName: nil, bundle: nil)
    }

    public required init?(coder: NSCoder) {
        self.panel = Panel(content: .group(PanelGroup(style: .tabs)))
        super.init(coder: coder)
    }

    public override func loadView() {
        let root = DockTabGroupRootView()
        root.controller = self
        root.wantsLayer = true
        view = root
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        setupCarousel()
        setupDragNotifications()
        rebuildTabContent()
        updateTabBar()
    }

    private func setupDragNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDragBegan),
            name: .dockDragBegan,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDragEnded),
            name: .dockDragEnded,
            object: nil
        )
    }

    @objc private func handleDragBegan(_ notification: Notification) {
        if let dragInfo = notification.userInfo?["dragInfo"] as? DockTabDragInfo {
            if dragInfo.sourceGroupId == panel.id && childPanels.count == 1 {
                return
            }
        }
        showDropOverlay(true)
    }

    @objc private func handleDragEnded() {
        showDropOverlay(false)
    }

    deinit {
        firstResponderObservation?.invalidate()
        for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
        NotificationCenter.default.removeObserver(self)
        // A bar left in a host's view would outlive its group.
        // AppKit deallocates view controllers on the main thread, so the main-thread branch is the normal one;
        // `isolated deinit` needs a runtime newer than macOS 13, so the isolation is asserted only after checking the thread.
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                if let bar = tabBar, isViewLoaded, bar.superview !== view { bar.removeFromSuperview() }
            }
        }
        // Off-main (not expected): `tabBar` and the view state are main-actor isolated and can't be read
        // from here without asserting, so the bar is left to its host's own teardown.
    }

    /// The tab bar into its host, or back over the content.
    private func placeTabBar() {
        NSLayoutConstraint.deactivate(tabBarInHostConstraints)
        tabBarInHostConstraints = []
        if let host = tabBarHost {
            NSLayoutConstraint.deactivate(tabBarInContentConstraints)
            tabBar.removeFromSuperview()
            host.addSubview(tabBar)
            tabBarInHostConstraints = [
                tabBar.topAnchor.constraint(equalTo: host.topAnchor),
                tabBar.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                tabBar.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                tabBar.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            ]
            NSLayoutConstraint.activate(tabBarInHostConstraints)
            contentToTopConstraint.isActive = true
        } else {
            contentToTopConstraint.isActive = false
            tabBar.removeFromSuperview()
            view.addSubview(tabBar, positioned: .below, relativeTo: dropOverlay)
            NSLayoutConstraint.activate(tabBarInContentConstraints)
        }
        applyBarPresence()
    }

    /// Hides the bar and lets the content fill the group when the bar has
    /// nothing to show (a title-bar panel with `panelShowsTitleBar` false);
    /// shows it and puts the content below it otherwise.
    private func applyBarPresence() {
        let hidden = tabBar.hidesBar
        tabBar.isHidden = hidden
        if tabBarHost == nil {
            clipBelowBarConstraint.isActive = !hidden
            contentToTopConstraint.isActive = hidden
        }
    }

    /// Where the bar is now: the host, or this controller's view.
    public var tabBarSuperview: NSView? { tabBar?.superview }

    // MARK: - Convenience Accessors

    public var group: PanelGroup? {
        get { panel.group }
        set {
            if let newValue = newValue {
                panel.content = .group(newValue)
            }
        }
    }

    public var childPanels: [Panel] {
        get { group?.children ?? [] }
    }

    /// Rename a child's tab in place (its panel's title), without a rebuild.
    @discardableResult
    public func setTitle(_ title: String, forChild panelId: UUID) -> Bool {
        guard case .group(var group) = panel.content,
              let index = group.children.firstIndex(where: { $0.id == panelId }) else { return false }
        group.children[index].title = title
        panel.content = .group(group)
        tabBar?.updateTab(at: index, title: title)
        return true
    }

    public var activeIndex: Int {
        get { group?.activeIndex ?? 0 }
        set {
            guard case .group(var g) = panel.content else { return }
            g.activeIndex = newValue
            panel.content = .group(g)
        }
    }

    public var activeChild: Panel? {
        group?.activeChild
    }

    public var groupStyle: PanelGroupStyle {
        get { group?.style ?? .tabs }
        set {
            guard case .group(var g) = panel.content else { return }
            g.style = newValue
            panel.content = .group(g)
        }
    }

    // MARK: - Setup

    private func setupUI() {
        // Tab bar at top
        tabBar = DockTabBarView()
        tabBar.groupId = panel.id
        tabBar.delegate = self
        tabBar.panelProvider = panelProvider
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tabBar)

        // Clip view below tab bar masks the sliding content
        clipView = NSView()
        clipView.wantsLayer = true
        clipView.layer?.masksToBounds = true
        clipView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(clipView)

        // Sliding content view inside the clip view
        contentView = NSView()
        contentView.wantsLayer = true
        contentView.translatesAutoresizingMaskIntoConstraints = false
        clipView.addSubview(contentView)

        contentLeadingConstraint = contentView.leadingAnchor.constraint(equalTo: clipView.leadingAnchor)

        tabBarHeightConstraint = tabBar.heightAnchor.constraint(equalToConstant: heightForGroupStyle(groupStyle))
        tabBar.tabRenderer = tabRenderer
        tabBar.showAddButton = showsAddButton
        tabBar.allowsTearOff = allowsTearOff
        tabBar.showsTitleBar = singlePanelTitleBars
        clipBelowBarConstraint = clipView.topAnchor.constraint(equalTo: tabBar.bottomAnchor)

        tabBarInContentConstraints = [
            tabBar.topAnchor.constraint(equalTo: view.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabBarHeightConstraint,
            clipBelowBarConstraint,
        ]
        contentToTopConstraint = clipView.topAnchor.constraint(equalTo: view.topAnchor)
        NSLayoutConstraint.activate(tabBarInContentConstraints)

        NSLayoutConstraint.activate([
            clipView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            clipView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            clipView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentView.topAnchor.constraint(equalTo: clipView.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: clipView.bottomAnchor),
            contentView.heightAnchor.constraint(equalTo: clipView.heightAnchor),
            contentLeadingConstraint
        ])

        // Setup drop overlay
        dropOverlay = DockDropOverlayView()
        dropOverlay?.delegate = self
        dropOverlay?.canAcceptPanel = { [weak self] panelId, zone in
            guard let self = self else { return true }
            return self.delegate?.tabGroup(self, canAcceptPanel: panelId, at: zone) ?? true
        }
        dropOverlay?.translatesAutoresizingMaskIntoConstraints = false
        dropOverlay?.isHidden = true
        if let overlay = dropOverlay {
            view.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.topAnchor.constraint(equalTo: clipView.topAnchor),
                overlay.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
                overlay.bottomAnchor.constraint(equalTo: clipView.bottomAnchor)
            ])
        }
    }

    private func setupCarousel() {
        carousel.clipView = clipView
        carousel.contentView = contentView
        carousel.leadingConstraint = contentLeadingConstraint
        carousel.source = view
        carousel.positionCount = { [weak self] in self?.childPanels.count ?? 0 }
        carousel.activePosition = { [weak self] in self?.activeIndex ?? 0 }
        carousel.didCommitPosition = { [weak self] newIndex in
            self?.commitActiveIndex(newIndex)
        }
        carousel.didBeginGesture = { [weak self] in
            self?.applyTabVisibility()
        }
        carousel.didBeginAnimation = { [weak self] in
            self?.applyTabVisibility()
        }
        carousel.didEndGesture = { [weak self] in
            self?.applyTabVisibility()
        }
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        setupFocusTracking()
        focusPanelContent()
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        layoutTabContentViews()
    }

    // MARK: - Focus Management

    public func focusPanelContent() {
        guard let window = view.window,
              let activeChild = activeChild,
              let dockablePanel = resolvePanel(for: activeChild.id),
              let responder = dockablePanel.preferredFirstResponder else {
            return
        }
        let panelId = activeChild.id
        DispatchQueue.main.async { [weak self] in
            // The tab may have been switched away since: its field is hidden now.
            guard self?.activeChild?.id == panelId else { return }
            // The window's focus is in another group: a tab change here must not take its keyboard.
            if let self = self, let dockWindow = window as? DockWindow, let manager = dockWindow.layoutManager,
               let last = manager.focusTracker.lastFocusedPanel(in: dockWindow),
               !self.childPanels.contains(where: { $0.id == last }) { return }
            window.makeFirstResponder(responder)
        }
    }

    private func setupFocusTracking() {
        firstResponderObservation?.invalidate()
        firstResponderObservation = nil
        for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
        focusObservers = []

        guard let window = view.window else {
            tabBar.setFocused(false)
            return
        }

        firstResponderObservation = window.observe(\.firstResponder, options: [.new, .initial]) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.updateFocusIndicator() }
            }
        }

        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            focusObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateFocusIndicator() } // queue: .main
            })
        }
        focusObservers.append(center.addObserver(forName: .dockFocusedPanelDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateFocusIndicator() } // queue: .main
        })
    }

    private func updateFocusIndicator() {
        guard let window = view.window else {
            tabBar.setFocused(false)
            return
        }
        if let dockWindow = window as? DockWindow, let manager = dockWindow.layoutManager,
           dockWindow.tabGroupControllers.contains(where: { $0 === self }) {
            // In a manager's window the dot follows the manager's focused panel.
            let activeId = activeChild?.id
            tabBar.setFocused(window.isKeyWindow && activeId != nil && activeId == manager.focusedPanelId)
            return
        }
        tabBar.setFocused(window.isKeyWindow && isFirstResponderInContent(window.firstResponder))
    }

    private func isFirstResponderInContent(_ responder: NSResponder?) -> Bool {
        guard let responderView = responder as? NSView else { return false }
        var current: NSView? = responderView
        while let v = current {
            if v === clipView { return true }
            current = v.superview
        }
        return false
    }

    // MARK: - Panel Resolution

    private func resolvePanel(for panelId: UUID) -> (any DockablePanel)? {
        if let cached = resolvedPanels[panelId] {
            return cached
        }
        if let resolved = panelProvider?(panelId) {
            resolvedPanels[panelId] = resolved
            return resolved
        }
        return nil
    }

    private func evictPanel(for panelId: UUID) {
        resolvedPanels.removeValue(forKey: panelId)
    }

    // MARK: - Public API

    public func addTab(from dockablePanel: any DockablePanel, activate: Bool = true) {
        let childPanel = Panel(
            id: dockablePanel.panelId,
            title: dockablePanel.panelTitle,
            iconName: nil,
            content: .content
        )
        resolvedPanels[dockablePanel.panelId] = dockablePanel

        guard case .group(var g) = panel.content else { return }
        g.children.append(childPanel)
        panel.content = .group(g)

        rebuildTabContent()
        updateTabBar()
        if activate {
            selectTab(at: childPanels.count - 1)
        }
    }

    public func insertTab(from dockablePanel: any DockablePanel, at index: Int, activate: Bool = true) {
        let childPanel = Panel(
            id: dockablePanel.panelId,
            title: dockablePanel.panelTitle,
            iconName: nil,
            content: .content
        )
        resolvedPanels[dockablePanel.panelId] = dockablePanel

        guard case .group(var g) = panel.content else { return }
        let clampedIndex = max(0, min(index, g.children.count))
        // A tab inserted at or before the active one: the selection stays on the same panel.
        if !g.children.isEmpty, clampedIndex <= g.activeIndex { g.activeIndex += 1 }
        g.children.insert(childPanel, at: clampedIndex)
        panel.content = .group(g)

        rebuildTabContent()
        updateTabBar()
        if activate {
            selectTab(at: clampedIndex)
        }
    }

    @discardableResult
    public func removeTab(at index: Int) -> Panel? {
        guard case .group(var g) = panel.content,
              index >= 0 && index < g.children.count else { return nil }

        let removedChild = g.children.remove(at: index)

        // A tab before the active one went: the selection stays on the same
        // panel, one place down, instead of moving on to its neighbour.
        if index < g.activeIndex { g.activeIndex -= 1 }
        if g.activeIndex >= g.children.count {
            g.activeIndex = max(0, g.children.count - 1)
        }
        panel.content = .group(g)

        delegate?.tabGroup(self, didClosePanel: removedChild.id)
        let removedPanel = resolvePanel(for: removedChild.id)
        removedPanel?.panelDidResignActive()
        evictPanel(for: removedChild.id)
        // Told while it is still ours: a panel already adopted by another group is that group's to report.
        if let removedPanel = removedPanel, tabViewControllers[removedChild.id]?.parent === self {
            PanelVisibilityReporter.report(false, of: removedPanel)
        }

        rebuildTabContent()
        updateTabBar()

        if childPanels.isEmpty {
            delegate?.tabGroup(self, didCloseLastPanel: true)
        }

        return removedChild
    }

    @discardableResult
    public func removeTab(withId id: UUID) -> Panel? {
        guard let index = childPanels.firstIndex(where: { $0.id == id }) else { return nil }
        return removeTab(at: index)
    }

    /// Select a tab by index. Animates the carousel to the new position, or
    /// snaps to it when `animatesTabSwitch` is off; model and tab-bar state
    /// are updated by `commitActiveIndex` via the engine callback either way.
    public func selectTab(at index: Int) {
        guard index >= 0, index < childPanels.count else { return }
        guard index != activeIndex else { return }
        if animatesTabSwitch {
            carousel.animateToPosition(index)
        } else {
            carousel.setActivePositionImmediate(index)
        }
    }

    public var activeTab: Panel? {
        activeChild
    }

    public func showDropOverlay(_ show: Bool) {
        isShowingDropOverlay = show
        dropOverlay?.isHidden = !show
    }

    // MARK: - Scroll Routing

    /// Called by the root view's scrollWheel override.
    ///
    /// Always forwarded to the carousel engine — even for a single-tab group.
    /// With only one position the engine treats any swipe as "past the edge"
    /// and bubbles to `swipeGestureDelegate` (typically the enclosing stage
    /// container), so a lone tab still rolls directly into a stage swipe.
    @discardableResult
    func handleCarouselScroll(_ event: NSEvent) -> Bool {
        return carousel.handleScrollWheel(event)
    }

    // MARK: - Carousel callbacks

    private func commitActiveIndex(_ newIndex: Int) {
        guard case .group(var g) = panel.content,
              newIndex >= 0 && newIndex < g.children.count else { return }

        // If called from a swipe (not explicit selectTab), notify old tab
        let oldIndex = g.activeIndex
        if oldIndex != newIndex, let oldChild = g.activeChild {
            resolvePanel(for: oldChild.id)?.panelDidResignActive()
        }

        g.activeIndex = newIndex
        panel.content = .group(g)
        tabBar.selectTab(at: newIndex)

        if let newChild = group?.activeChild {
            resolvePanel(for: newChild.id)?.panelDidBecomeActive()
        }
        focusPanelContent()
        applyTabVisibility()

        if oldIndex != newIndex {
            delegate?.tabGroupDidChangeActiveTab(self)
            // Notification fallback: regular delegate chain doesn't bubble
            // through nested stage hosts (DockStageHostView). Host apps that
            // want to persist tab selection can listen to this notification
            // once and catch every tab-active change, regardless of nesting.
            NotificationCenter.default.post(
                name: .dockActiveTabDidChange,
                object: self,
                userInfo: ["groupId": panel.id, "activeIndex": newIndex]
            )
        }
    }

    // MARK: - Reconciliation Support

    /// Apply a new Panel in place. Keeps wrapper views + content VCs; only
    /// diffs the tab children, style, and active index. No-op for identical
    /// panels. See `DockStageReconcilable`.
    public func reconcile(newPanel: Panel) {
        guard case .group(let newGroup) = newPanel.content else { return }

        holdingVisibilityReports {
            reconcileTabs(with: newGroup.children, panelProvider: { [weak self] id in
                self?.panelProvider?(id)
            })

            if newGroup.style != self.groupStyle {
                setGroupStyle(newGroup.style)
            }

            let targetIndex = newGroup.activeIndex
            if targetIndex >= 0, targetIndex < childPanels.count, targetIndex != activeIndex {
                selectTab(at: targetIndex)
            }
        }
    }

    /// Depth of `holdingVisibilityReports` calls in progress.
    private var visibilityReportsHeld = 0

    /// Runs `body` without this group telling its panels whether they are
    /// shown, and tells them once at the end, where the reporter's dedupe
    /// delivers only what changed overall. A reconcile removes, reorders and
    /// activates tabs in steps, and a step's in-between state (the tab that
    /// took the removed one's place, shown for an instant) is not something a
    /// panel should hear. Holds nest. This is per group: a visible panel that
    /// leaves this group is still reported hidden as it goes, so one that
    /// lands in another group's active tab reports `[false, true]`.
    func holdingVisibilityReports(_ body: () -> Void) {
        visibilityReportsHeld += 1
        body()
        visibilityReportsHeld -= 1
        if visibilityReportsHeld == 0 { reportTabVisibility() }
    }

    /// Makes the group's tabs `targetChildren`: removes, adds and reorders in
    /// place. The selection stays on the same panel if it survives; if it was
    /// removed, the index is left where the removal put it (the caller picks
    /// the new selection). Panels are told once, at the end, whether they are
    /// shown: a tab that takes the removed one's place for a moment is not
    /// reported.
    public func reconcileTabs(with targetChildren: [Panel], panelProvider: ((UUID) -> (any DockablePanel)?)?) {
        holdingVisibilityReports {
            reconcileTabsBody(with: targetChildren, panelProvider: panelProvider)
        }
    }

    private func reconcileTabsBody(with targetChildren: [Panel], panelProvider: ((UUID) -> (any DockablePanel)?)?) {
        guard case .group(let g) = panel.content else { return }
        let activeIdBefore = g.activeChild?.id

        let currentIds = Set(g.children.map { $0.id })
        let targetIds = Set(targetChildren.map { $0.id })

        let toRemove = currentIds.subtracting(targetIds)
        for panelId in toRemove {
            _ = removeTab(withId: panelId)
        }

        guard case .group(var g2) = panel.content else { return }

        for (targetIndex, targetChild) in targetChildren.enumerated() {
            if let existingIndex = g2.children.firstIndex(where: { $0.id == targetChild.id }) {
                if existingIndex != targetIndex && targetIndex < g2.children.count {
                    let moved = g2.children.remove(at: existingIndex)
                    g2.children.insert(moved, at: targetIndex)
                }
                let actualIndex = min(targetIndex, g2.children.count - 1)
                if actualIndex >= 0 && actualIndex < g2.children.count {
                    g2.children[actualIndex].title = targetChild.title
                    g2.children[actualIndex].iconName = targetChild.iconName
                    g2.children[actualIndex].cargo = targetChild.cargo
                }
            } else {
                var newChild = targetChild
                if case .content = newChild.content {} else {
                    newChild.content = .content
                }
                let clampedIndex = min(targetIndex, g2.children.count)
                g2.children.insert(newChild, at: clampedIndex)

                if let resolved = panelProvider?(targetChild.id) {
                    resolvedPanels[targetChild.id] = resolved
                }
            }
        }

        // The selection stays on the same panel wherever the reorder put it.
        if let activeId = activeIdBefore, let kept = g2.children.firstIndex(where: { $0.id == activeId }) {
            g2.activeIndex = kept
        }
        panel.content = .group(g2)
        rebuildTabContent()
        updateTabBar()
    }

    public func insertChildPanel(_ childPanel: Panel, at index: Int, dockablePanel: (any DockablePanel)? = nil, activate: Bool = true) {
        guard case .group(var g) = panel.content else { return }

        let clampedIndex = max(0, min(index, g.children.count))
        if !g.children.isEmpty, clampedIndex <= g.activeIndex { g.activeIndex += 1 }
        g.children.insert(childPanel, at: clampedIndex)
        panel.content = .group(g)

        if let dp = dockablePanel {
            resolvedPanels[childPanel.id] = dp
        }

        rebuildTabContent()
        updateTabBar()
        if activate {
            selectTab(at: min(clampedIndex, childPanels.count - 1))
        }
    }

    public func activateTab(at index: Int) {
        selectTab(at: index)
    }

    public func setGroupStyle(_ style: PanelGroupStyle) {
        guard case .group(var g) = panel.content else { return }
        g.style = style
        panel.content = .group(g)
        updateTabBar()
    }

    // MARK: - Tab Content Layout

    /// Rebuild the side-by-side layout of per-tab content views and VCs.
    /// Called on initial load and whenever the tab set changes.
    private func rebuildTabContent() {
        let children = childPanels
        let presentIds = Set(children.map { $0.id })

        // Remove VCs/views for panels no longer present. A panel that moved to
        // another tab group (another window, during a cross-window move or a
        // tear-off) may already have been adopted there: only take back a view
        // that is still ours, or we would blank the panel in its new home.
        for (id, vc) in tabViewControllers where !presentIds.contains(id) {
            if vc.parent === self {
                vc.view.removeFromSuperview()
                vc.removeFromParent()
                // Still ours, so nobody has adopted it: it is not shown. An adopted one is its new group's to report.
                if let dockablePanel = resolvePanel(for: id) { PanelVisibilityReporter.report(false, of: dockablePanel) }
            }
            tabViewControllers.removeValue(forKey: id)
        }
        for (id, wrapper) in tabContentViews where !presentIds.contains(id) {
            wrapper.removeFromSuperview()
            tabContentViews.removeValue(forKey: id)
        }

        // Ensure a wrapper + VC exists for each current panel
        for childPanel in children {
            if tabContentViews[childPanel.id] == nil {
                let wrapper = NSView()
                wrapper.wantsLayer = true
                wrapper.translatesAutoresizingMaskIntoConstraints = true
                contentView.addSubview(wrapper)
                tabContentViews[childPanel.id] = wrapper
            }
            if tabViewControllers[childPanel.id] == nil,
               let wrapper = tabContentViews[childPanel.id],
               let dockablePanel = resolvePanel(for: childPanel.id) {
                let vc = dockablePanel.panelViewController

                // Detach from any previous parent
                if vc.parent != nil {
                    vc.view.removeFromSuperview()
                    vc.removeFromParent()
                }
                addChild(vc)
                vc.view.translatesAutoresizingMaskIntoConstraints = false
                wrapper.addSubview(vc.view)
                NSLayoutConstraint.activate([
                    vc.view.topAnchor.constraint(equalTo: wrapper.topAnchor),
                    vc.view.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
                    vc.view.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
                    vc.view.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor)
                ])
                tabViewControllers[childPanel.id] = vc
            }
        }

        // Content view width = N * clip width
        contentWidthConstraint?.isActive = false
        contentWidthConstraint = nil
        if !children.isEmpty {
            contentWidthConstraint = contentView.widthAnchor.constraint(
                equalTo: clipView.widthAnchor,
                multiplier: CGFloat(max(1, children.count))
            )
            contentWidthConstraint?.isActive = true
        }

        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        layoutTabContentViews()
        applyTabVisibility()
    }

    /// Show every wrapper while the carousel moves; otherwise only the active
    /// one (per `inactiveTabContent`). Panels' view controllers stay children
    /// and their views stay in their wrappers in every mode.
    private func applyTabVisibility() {
        let activeId = activeChild?.id
        let showAll = inactiveTabContent == .live || carousel.isMoving
        for (index, child) in childPanels.enumerated() {
            guard let wrapper = tabContentViews[child.id] else { continue }
            let visible = showAll || child.id == activeId
            if inactiveTabContent == .detached {
                if visible {
                    if wrapper.superview !== contentView {
                        wrapper.frame = tabFrame(at: index, current: wrapper.frame)
                        contentView.addSubview(wrapper)
                    }
                } else if wrapper.superview != nil {
                    wrapper.removeFromSuperview()
                }
                wrapper.isHidden = false
            } else {
                // Layout passes skip wrappers that are not shown: bring this one to the current size
                // before it shows, whether it was hidden or detached.
                if visible && (wrapper.isHidden || wrapper.superview !== contentView) {
                    wrapper.frame = tabFrame(at: index, current: wrapper.frame)
                }
                if wrapper.superview !== contentView { contentView.addSubview(wrapper) }
                wrapper.isHidden = !visible
            }
        }
        reportTabVisibility()
    }

    /// The group is leaving its window for good: its panels are hidden. A panel
    /// another group has adopted meanwhile is that group's to report.
    func reportContentHidden() {
        for child in childPanels {
            guard tabViewControllers[child.id]?.parent === self, let dockablePanel = resolvePanel(for: child.id) else { continue }
            PanelVisibilityReporter.report(false, of: dockablePanel)
        }
    }

    /// Tell each panel whose content is attached here whether it is shown now.
    private func reportTabVisibility() {
        guard visibilityReportsHeld == 0 else { return }
        // Only panels whose content is still attached here: one another group has adopted is that group's to report.
        for child in childPanels where tabViewControllers[child.id]?.parent === self {
            guard let dockablePanel = resolvePanel(for: child.id) else { continue }
            PanelVisibilityReporter.report(isTabContentShown(child.id), of: dockablePanel)
        }
    }

    /// The frame of the tab at `index` in the content view; `current` when the group has no size yet.
    private func tabFrame(at index: Int, current: NSRect) -> NSRect {
        let width = clipView.bounds.width
        let height = clipView.bounds.height
        guard width > 0, height > 0 else { return current }
        return NSRect(x: CGFloat(index) * width, y: 0, width: width, height: height)
    }

    /// Position tab wrapper views inside contentView (frame-based horizontal stack).
    private func layoutTabContentViews() {
        let children = childPanels
        let width = clipView.bounds.width
        let height = clipView.bounds.height
        guard width > 0, height > 0 else { return }

        // Only shown wrappers are sized: a hidden or detached one is brought to the
        // current size when it is shown (`applyTabVisibility`), and resizing it
        // meanwhile (every divider-drag frame) is work for nobody to see.
        for (index, child) in children.enumerated() {
            guard let wrapper = tabContentViews[child.id], isTabContentShown(child.id) else { continue }
            wrapper.frame = NSRect(x: CGFloat(index) * width, y: 0, width: width, height: height)
        }

        // Re-anchor leading constraint if not actively animating
        carousel.updateContentPositionIfNeeded()

        // Re-assert the rule; it follows `carousel.isMoving` only.
        if !carousel.isMoving { applyTabVisibility() }
    }

    // MARK: - Private

    private func updateTabBar() {
        let tabPanels = childPanels
        let currentActiveIndex = activeIndex
        let style = groupStyle
        let addActions = panel.group?.addActions ?? []
        tabBar.setTabs(tabPanels, selectedIndex: currentActiveIndex, groupStyle: style, addActions: addActions)
        applyBarPresence()

        let newHeight = heightForGroupStyle(style)
        if tabBarHeightConstraint.constant != newHeight {
            tabBarHeightConstraint.constant = newHeight
            view.layoutSubtreeIfNeeded()
        }
    }

    /// The bar's height: the renderer's (this group's, else the process-wide
    /// one) for tabs; 28 without one; thumbnails are 80 regardless.
    private func heightForGroupStyle(_ style: PanelGroupStyle) -> CGFloat {
        switch style {
        case .tabs, .stages, .split:
            return (tabRenderer ?? DockKit.customTabRenderer)?.tabBarHeight ?? 28
        case .thumbnails:
            return 80
        }
    }
}

// MARK: - SwipeGestureDelegate (to forward bubbled events from nested carousels)

extension DockTabGroupViewController: SwipeGestureDelegate {
    public func handleBubbledScrollEvent(_ event: NSEvent, from source: NSView) -> Bool {
        return carousel.handleBubbledScrollEvent(event)
    }

    public func nestedContainerDidEndGesture(_ source: NSView) {
        carousel.nestedDidEnd()
    }
}

// MARK: - DockTabBarViewDelegate

extension DockTabGroupViewController: DockTabBarViewDelegate {
    public func tabBar(_ tabBar: DockTabBarView, didSelectTabAt index: Int) {
        selectTab(at: index)
    }

    public func tabBar(_ tabBar: DockTabBarView, didCloseTabAt index: Int) {
        guard case .group(let g) = panel.content,
              index >= 0 && index < g.children.count else { return }
        let panelId = g.children[index].id
        delegate?.tabGroup(self, didRequestClosePanel: panelId, at: index)
    }

    public func tabBar(_ tabBar: DockTabBarView, didReorderTabFrom fromIndex: Int, to toIndex: Int) {
        guard case .group(var g) = panel.content,
              fromIndex >= 0 && fromIndex < g.children.count,
              toIndex >= 0 && toIndex <= g.children.count else { return }

        // `toIndex` is the tab's final index: DockTabBarView already turned
        // the drop's insertion point into it (insertion - 1 when moving right).
        let child = g.children.remove(at: fromIndex)
        let insertIndex = min(toIndex, g.children.count)
        g.children.insert(child, at: insertIndex)

        if g.activeIndex == fromIndex {
            g.activeIndex = insertIndex
        } else if fromIndex < g.activeIndex && insertIndex >= g.activeIndex {
            g.activeIndex -= 1
        } else if fromIndex > g.activeIndex && insertIndex <= g.activeIndex {
            g.activeIndex += 1
        }

        panel.content = .group(g)
        rebuildTabContent()
        updateTabBar()
        delegate?.tabGroupDidReorderTab(self)
    }

    public func tabBar(_ tabBar: DockTabBarView, didInitiateTearOff tabIndex: Int, at screenPoint: NSPoint) {
        guard let child = childPanels[safe: tabIndex] else { return }
        delegate?.tabGroup(self, didDetachPanel: child.id, at: screenPoint)
    }

    public func tabBar(_ tabBar: DockTabBarView, canAcceptDroppedTab tabInfo: DockTabDragInfo) -> Bool {
        delegate?.tabGroup(self, canAcceptPanel: tabInfo.tabId, at: .center) ?? true
    }

    public func tabBar(_ tabBar: DockTabBarView, didReceiveDroppedTab tabInfo: DockTabDragInfo, at index: Int) {
        delegate?.tabGroup(self, didReceiveTab: tabInfo, at: index)
    }

    public func tabBar(_ tabBar: DockTabBarView, didRequestNewTabWith actionId: String?) {
        delegate?.tabGroup(self, didRequestNewPanelIn: panel.id, actionId: actionId)
    }
}

// MARK: - DockDropOverlayViewDelegate

extension DockTabGroupViewController: DockDropOverlayViewDelegate {
    public func dropOverlay(_ overlay: DockDropOverlayView, didSelectZone zone: DockDropZone, withTab tabInfo: DockTabDragInfo) {
        switch zone {
        case .center:
            delegate?.tabGroup(self, didReceiveTab: tabInfo, at: childPanels.count)

        case .left:
            let panelId = findChildId(byId: tabInfo.tabId) ?? tabInfo.tabId
            delegate?.tabGroup(self, wantsToSplit: .left, withPanelId: panelId)

        case .right:
            let panelId = findChildId(byId: tabInfo.tabId) ?? tabInfo.tabId
            delegate?.tabGroup(self, wantsToSplit: .right, withPanelId: panelId)

        case .top:
            let panelId = findChildId(byId: tabInfo.tabId) ?? tabInfo.tabId
            delegate?.tabGroup(self, wantsToSplit: .top, withPanelId: panelId)

        case .bottom:
            let panelId = findChildId(byId: tabInfo.tabId) ?? tabInfo.tabId
            delegate?.tabGroup(self, wantsToSplit: .bottom, withPanelId: panelId)
        }
    }

    private func findChildId(byId id: UUID) -> UUID? {
        if childPanels.contains(where: { $0.id == id }) {
            return id
        }
        return nil
    }
}

// MARK: - Array Extension

private extension Array {
    subscript(safe index: Int) -> Element? {
        return indices.contains(index) ? self[index] : nil
    }
}
