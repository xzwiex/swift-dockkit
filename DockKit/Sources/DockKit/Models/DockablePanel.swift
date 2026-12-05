import AppKit

/// Protocol for panels that can be docked in the docking system
@MainActor public protocol DockablePanel: AnyObject {
    /// Unique identifier for this panel instance
    var panelId: UUID { get }

    /// Display title for the panel tab
    var panelTitle: String { get }

    /// Icon shown in the tab (optional)
    var panelIcon: NSImage? { get }

    /// The view controller that provides the panel's content
    var panelViewController: NSViewController { get }

    /// The view that should receive keyboard focus when this panel is activated.
    /// Default implementation returns the panel's view.
    var preferredFirstResponder: NSView? { get }

    /// Whether the panel can be docked at the given position
    /// Default implementation returns true for all positions
    func canDock(at position: DockPosition) -> Bool

    /// Called when the panel is about to be detached (tear-off).
    /// Fires for both terminal removal AND reparenting (drag between windows),
    /// so panels that own external resources (CEF browsers, processes) must
    /// NOT dispose them here — use `panelWillBeDestroyed()` instead.
    func panelWillDetach()

    /// Called when the host has decided this panel is gone for good and will
    /// not be reparented. This is the place to dispose external resources
    /// (close CEF browsers, kill child processes, cancel in-flight Tasks).
    /// Called before `panelWillDetach()` during terminal cleanup. Not called
    /// during reparenting.
    func panelWillBeDestroyed()

    /// Called when the panel is docked into a new location
    func panelDidDock(at position: DockPosition)

    /// Called when the panel becomes the active tab in its group
    func panelDidBecomeActive()

    /// Called when another tab becomes active (this panel goes to background)
    func panelDidResignActive()

    /// Called whenever whether the panel's content is shown changes, per its tab
    /// group's rule for inactive tabs (`DockKit.inactiveTabContent`): `true` when
    /// the content is in the window and not hidden, `false` when it is hidden or
    /// detached (or the panel left its tab group).
    ///
    /// Unlike `panelDidBecomeActive` / `panelDidResignActive`, this also reports
    /// the initial state (the first time the panel's content is attached in a
    /// tab group, `false` for an inactive tab), the neighbours that show while a
    /// swipe or tab switch moves the carousel and hide again afterwards, moves
    /// between groups and windows, and changes of `inactiveTabContent`. It is
    /// never called twice in a row with the same value. Under `.live`, docked
    /// panels report `true`.
    ///
    /// SwiftUI keeps processing model updates in views that are hidden or
    /// detached, so a panel with a streaming feed should pause its updates
    /// while this is `false`. Default implementation does nothing.
    func panelVisibilityDidChange(_ isVisible: Bool)

    /// A view the panel shows at the trailing edge of its title bar (its own
    /// controls), when its group draws one (`DockContainerViewController.singlePanelTitleBars`).
    /// DockKit reads it when it builds the bar and may keep it, so return the
    /// same view every time; DockKit places it at its fitting width and
    /// delivers clicks inside it to it. Default: nil.
    var panelTitleBarAccessory: NSView? { get }

    /// Whether the panel's group draws a title bar over it when title bars are
    /// on. `false`: no bar at all and the content fills the group. Default: true.
    var panelShowsTitleBar: Bool { get }

    /// Update the panel's display title
    /// Implementations should update their internal title state.
    /// The docking system will re-read panelTitle after calling this.
    func updateTitle(_ newTitle: String)
}

/// Default implementations for optional protocol methods
public extension DockablePanel {
    var preferredFirstResponder: NSView? { panelViewController.view }
    func canDock(at position: DockPosition) -> Bool { true }
    func panelWillDetach() {}
    func panelWillBeDestroyed() {}
    func panelDidDock(at position: DockPosition) {}
    func panelDidBecomeActive() {}
    func panelDidResignActive() {}
    func panelVisibilityDidChange(_ isVisible: Bool) {}
    func updateTitle(_ newTitle: String) {}
    var panelTitleBarAccessory: NSView? { nil }
    var panelShowsTitleBar: Bool { true }
}

/// Positions where a panel can be docked
public enum DockPosition: Equatable, Codable, Sendable {
    case left
    case right
    case top
    case bottom
    case center
    case floating
}

/// Direction for splitting a dock area
public enum DockSplitDirection: String, Codable, Sendable {
    case left
    case right
    case top
    case bottom
}
