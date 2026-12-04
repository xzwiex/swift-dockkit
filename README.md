# DockKit

A Swift framework for building VS Code-style dockable panel interfaces in macOS applications.

## Features

- **Tab Groups**: Group multiple panels into tabbed containers
- **Drag & Drop**: Drag tabs between groups and windows
- **Split Views**: Create horizontal and vertical splits by dropping tabs on edges
- **Floating Windows**: Tear off tabs into floating windows
- **Stage Hosts**: Multiple virtual workspaces in a single window with swipe navigation
- **Layout Persistence**: JSON-serializable layout state for save/restore
- **Automatic Reconciliation**: Efficient diffing and reconciliation of layout changes

## Requirements

- macOS 13.0+
- Swift 6.0+ (the package builds in Swift 6 language mode)

## Installation

### Swift Package Manager

Add DockKit to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/polyjuice/swift-dockkit.git", from: "1.0.0")
]
```

Or add it in Xcode via File > Add Package Dependencies.

## Usage

### 1. Implement DockablePanel

Create panels that conform to `DockablePanel`:

```swift
import DockKit

class MyPanel: NSViewController, DockablePanel {
    let panelId = UUID()
    var panelTitle: String { "My Panel" }
    var panelIcon: NSImage? { NSImage(systemSymbolName: "doc", accessibilityDescription: nil) }
    var panelViewController: NSViewController { self }

    func canDock(at position: DockPosition) -> Bool { true }
    func panelWillDetach() { }
    func panelDidDock(at position: DockPosition) { }
}
```

### 2. Create a DockContainerViewController

```swift
let container = DockContainerViewController()
window.contentViewController = container

// Add panels
let panel1 = MyPanel()
let panel2 = MyPanel()
container.addPanel(panel1)
container.addPanel(panel2)
```

### 3. Handle Layout Changes

```swift
// Save layout
let layout = container.currentLayout
let data = try JSONEncoder().encode(layout)

// Restore layout
let layout = try JSONDecoder().decode(DockLayout.self, from: data)
container.applyLayout(layout)
```

## Cargo System

Tabs can include a `cargo` object for panel-specific configuration:

```swift
let tab = TabLayoutState(
    id: UUID(),
    title: "Terminal",
    iconName: "terminal",
    cargo: [
        "type": AnyCodable("terminal"),
        "cwd": AnyCodable("/Users/jack/project")
    ]
)
```

Use `ReconciliationCommands` to process layout changes:

```swift
let commands = layoutManager.computeCommands(to: newLayout)

// Create new panels via factory
for cmd in commands.panelsToCreate {
    let panel = myFactory.create(id: cmd.tabId, cargo: cmd.cargo)
    panelRegistry[cmd.tabId] = panel
}

// Remove old panels
for tabId in commands.panelsToRemove {
    panelRegistry[tabId]?.cleanup()
    panelRegistry.removeValue(forKey: tabId)
}

// Apply layout
layoutManager.updateLayout(newLayout)
```

See [Layout Schema](DockKit/layout-schema.md) for detailed JSON structure.

## Panel Operations

DockKit supports three core panel operations:

**Docking** - Add tabs to existing groups:
```swift
let newLayout = layout.addingTab(tab, toGroupId: targetGroupId)
layoutManager.updateLayout(newLayout)
```

**Splitting** - Create new panes:
```swift
let newLayout = layout.splitting(groupId: groupId, direction: .right, withTab: tab)
layoutManager.updateLayout(newLayout)
```

**Tearing** - Detach into floating windows:
```swift
let newLayout = layout.removingTab(tabId)
// Tab is now in its own floating window
```

See [Panel Operations](docs/PANEL_OPERATIONS.md) for complete documentation.

## Tab Bars: Look and Place

A tab bar's look is a `DockTabRenderer` (each tab's view, the "+" button, the bar's height). Set one for the process, or one per container — the container's wins:

```swift
DockKit.customTabRenderer = MyTabRenderer()      // every bar
container.tabRenderer = MyOtherTabRenderer()     // this container's bars
container.showsAddButton = false                 // no "+" in this container
container.swipesBetweenTabs = false              // swipes reach the content (a web view's back and forward)
container.animatesTabSwitch = false              // a tab switch is instant (see Tab Switching)
```

A container's root tab group can keep its bar in a view of the host's instead of over its content — a window's own toolbar strip, say. The bar is the same view: tabs still drag, reorder, tear off and take drops.

```swift
container.rootTabBarHost = myToolbar.tabsSlot    // the bar fills that view
container.rootTabBarHost = nil                   // back over the content
```

The host is applied again after every rebuild of the layout while the root is one tab group; a root that is a split keeps its bars over the content. A bar under a window's title-bar strip never moves the window on mouse down. Two proposals are overridable on `DockContainerViewController` for this: `tabGroup(_:didRequestNewPanelIn:actionId:)` (what "+" means) and `tabGroup(_:canAcceptPanel:at:)` (refuse the zones that would split, to keep an area one group).

## Tab Switching and Panel Visibility

A panel hears `panelVisibilityDidChange(_:)` when its content is shown or hidden: a host pauses a hidden panel's live feed on `false` and resumes it on `true`. By default a tab click springs the carousel across, and every tab of the group is shown, so reports `true`, until the spring settles (about half a second later); then each hidden tab reports `false` again. To pause feeds reliably, make the switch instant:

```swift
layoutManager.animatesTabSwitch = false          // a click, focusPanel, updateLayout: instant
layoutManager.swipesBetweenTabs = false          // a physical swipe does not move the tabs either
```

With `animatesTabSwitch` off only the old tab reports `false` and only the new one `true`, once; tabs in between and the others report nothing. It governs every tab switch (a click, `selectTab`, an `updateLayout` that changes the selection, `focusPanel`, adding a tab with `activate`), not a physical swipe: `swipesBetweenTabs` governs that. Both default to `true`.

Both exist on `DockLayoutManager`, `DockWindow`, `DockContainerViewController` and `DockTabGroupViewController`. Setting one on a manager, window or container reaches every tab group it has, in place (nothing is rebuilt, no panel is re-parented), and every group it makes later: by a split, a drop, a reconcile, a rebuild or a torn-off window (a container also sets them on its floating windows). Nested stage hosts are not reached.

A reconcile (`updateLayout`) reports each group's panels once, at the end: the in-between states of removing, reordering and activating tabs are not reported. That holds per group. A visible panel that moves to another group, or leaves a group a split removes, is still reported hidden by the group it leaves, so it reports `[false, true]` when it lands in another group's active tab. Reports are only made by the group that holds a panel's content: a group whose panel another group has adopted stays silent about it.

Removing a tab before the selected one keeps the selection on the same panel, in the layout helpers (`removingChild`, `movingChild` out of the group) and in the tab group (`removeTab`). Inserting a tab at or before the selected one through the tab group (`insertTab`, `insertChildPanel`, `reconcileTabs`) keeps it too. Inserting through the layout helpers (`DockLayout.addingChild`, and the destination of `movingChild`, i.e. a drop) does not: the selection stays at the same index, so dropping a tab before another group's selected tab selects whichever tab lands at that index.

Turning `swipesBetweenTabs` off while a swipe is in progress ends that swipe: the group snaps to its selected tab.

## Stage Hosts

Stage hosts provide multiple virtual workspaces in a single window with swipe gesture navigation:

```swift
let codingStage = Stage(title: "Coding", iconName: "chevron.left.forwardslash.chevron.right", layout: codingLayout)
let designStage = Stage(title: "Design", iconName: "paintbrush.fill", layout: designLayout)

let state = StageHostWindowState(
    frame: NSRect(x: 100, y: 100, width: 1200, height: 800),
    stages: [codingStage, designStage]
)

let window = DockStageHostWindow(stageHostState: state, frame: state.frame)
window.panelProvider = { id in panelRegistry[id] }
```

Features:
- Swipe left/right to switch stages
- Header UI with stage icons and titles
- Apple-style spring physics and rubber band effect
- Independent layout tree per stage

See [Stage Hosts](docs/DESKTOP_HOSTS.md) for complete documentation.

## Architecture

DockKit uses a declarative layout model with automatic reconciliation:

- **DockLayout**: The complete layout state (windows, splits, tab groups)
- **DockNode**: Recursive tree structure (splits contain children, tab groups contain tabs)
- **DockLayoutManager**: Computes layout mutations (moving tabs, splitting, etc.)
- **DockLayoutReconciler**: Diffs layouts and applies minimal view hierarchy changes

See [ARCHITECTURE.md](ARCHITECTURE.md) for system overview.

## Documentation

- [Panel Operations](docs/PANEL_OPERATIONS.md) - Dock, split, and tear panels
- [Stage Hosts](docs/DESKTOP_HOSTS.md) - Multiple virtual workspaces
- [Layout Schema](DockKit/layout-schema.md) - JSON structure reference
- [Swipe Physics](docs/SWIPE_PHYSICS.md) - Gesture handling details
- [Architecture](ARCHITECTURE.md) - System overview

## License

MIT
