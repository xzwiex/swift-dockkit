import AppKit

/// Global DockKit configuration namespace for custom renderers
///
/// Custom renderers allow host apps to completely customize the visual appearance
/// of DockKit's UI elements while keeping the underlying behavior intact.
///
/// ## Usage
/// ```swift
/// // Register custom renderers globally
/// DockKit.customTabRenderer = MyTabRenderer()
/// DockKit.customStageRenderer = MyStageRenderer()
/// DockKit.customDropZoneRenderer = MyDropZoneRenderer()
///
/// // Then set display mode to .custom on stage host windows
/// stageHostWindow.displayMode = .custom
/// ```
@MainActor public enum DockKit {
    /// Custom tab renderer for tab bars
    /// When set, windows with `.custom` display mode will use this renderer for tabs.
    /// If nil and `.custom` mode is selected, falls back to `.tabs` mode.
    public static var customTabRenderer: DockTabRenderer?

    /// How tab groups keep the content of inactive tabs. Each tab group starts
    /// with this value and can override it with `inactiveTabContent`.
    ///
    /// The value is read when a tab group is created; changing it later does not
    /// affect existing groups, which keep the value they started with (set a
    /// group's own `inactiveTabContent` to change one).
    public static var inactiveTabContent: DockInactiveTabContent = .hidden

    /// Custom stage indicator renderer for stage host window headers
    /// When set, windows with `.custom` display mode will use this renderer for stage indicators.
    /// If nil and `.custom` mode is selected, falls back to `.tabs` mode.
    public static var customStageRenderer: DockStageRenderer?

    /// Custom drop zone renderer for drag-and-drop overlays
    /// When set, all drop overlays will use this renderer for styling.
    /// This is global and not affected by display mode.
    public static var customDropZoneRenderer: DockDropZoneRenderer?
}

// StageDisplayMode and TabGroupDisplayMode are replaced by PanelGroupStyle in DockLayout.swift

/// How a tab group keeps the content of its inactive tabs.
public enum DockInactiveTabContent: Equatable, Sendable {
    /// Every tab's wrapper stays visible in the clipped strip (upstream behaviour).
    case live
    /// Inactive wrappers are hidden; view controllers stay children of the group.
    case hidden
    /// Inactive wrappers are removed from the content view; view controllers
    /// stay children of the group and views stay in their wrappers.
    case detached
}
