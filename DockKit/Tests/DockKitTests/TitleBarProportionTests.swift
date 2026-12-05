import XCTest
import AppKit
@testable import DockKit

/// A panel whose title bar carries an accessory with a fixed width, as the app's widgets do.
final class AccessoryPanel: DockablePanel {
    let panelId = UUID()
    let panelTitle: String
    var panelIcon: NSImage? { nil }
    let panelViewController: NSViewController = {
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        return controller
    }()
    let panelTitleBarAccessory: NSView? = {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 16))
        view.widthAnchor.constraint(equalToConstant: 40).isActive = true
        return view
    }()
    init(_ title: String) { panelTitle = title }
}

/// Panes with a title bar (`singlePanelTitleBars`) hold their proportions like plain panes: the
/// title truncates instead of keeping its pane wide.
@MainActor final class TitleBarProportionTests: XCTestCase {
    private var window: NSWindow!
    private var container: DockContainerViewController!
    private var panels: [UUID: AccessoryPanel] = [:]
    private let longTitle = String(repeating: "A panel title much longer than its pane ", count: 4)

    override func setUp() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("needs a screen") }
        window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 600),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    override func tearDown() async throws {
        window?.contentViewController = nil
        window?.close()
        window = nil
        container = nil
        panels = [:]
    }

    private func spin(_ seconds: TimeInterval = 0.3) {
        container.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        container.view.layoutSubtreeIfNeeded()
    }

    private func host(_ proportions: [CGFloat]) {
        let tabs = proportions.map { _ -> Panel in
            let panel = AccessoryPanel(longTitle)
            panels[panel.panelId] = panel
            return Panel(content: .group(PanelGroup(children: [Panel.contentPanel(id: panel.panelId, title: panel.panelTitle)], style: .tabs)))
        }
        let root = Panel(content: .group(PanelGroup(children: tabs, axis: .horizontal, proportions: proportions, style: .split)))
        container = DockContainerViewController(rootPanel: root)
        container.panelProvider = { [unowned self] id in panels[id] }
        container.singlePanelTitleBars = true
        container.showsAddButton = false
        window.contentViewController = container
        window.setContentSize(NSSize(width: 900, height: 600))
        spin()
    }

    private func rootSplit() -> DockSplitViewController {
        container.children.compactMap { $0 as? DockSplitViewController }.first!
    }

    private func widths() -> [CGFloat] {
        rootSplit().splitViewItems.map { $0.viewController.view.frame.width }
    }

    private func assertWidths(_ proportions: [CGFloat], of total: CGFloat, _ what: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        let available = total - 6 * CGFloat(proportions.count - 1)
        for (width, proportion) in zip(widths(), proportions) {
            XCTAssertEqual(width, available * proportion, accuracy: 3, what, file: file, line: line)
        }
    }

    func testATitledPaneCanBeSetNarrowerThanItsTitle() {
        host([0.2, 0.6, 0.2])
        assertWidths([0.2, 0.6, 0.2], of: 900, "as built")
        // The title is wider than the first pane, which still has its proportion.
        var layout = container.rootPanel
        guard case .group(var group) = layout.content else { return XCTFail() }
        group.proportions = [0.12, 0.68, 0.2]
        layout.content = .group(group)
        container.restoreLayout(DockLayout(panels: [layout]))
        spin()
        assertWidths([0.12, 0.68, 0.2], of: 900, "narrower than the title")
        XCTAssertLessThan(widths()[0], 120)
    }

    func testAWindowResizeKeepsTheProportionsWithTitleBars() {
        host([0.2, 0.6, 0.2])
        window.setContentSize(NSSize(width: 600, height: 600))
        spin()
        assertWidths([0.2, 0.6, 0.2], of: 600, "narrowed")
        window.setContentSize(NSSize(width: 1100, height: 600))
        spin()
        assertWidths([0.2, 0.6, 0.2], of: 1100, "widened")
    }

    func testASetPositionOnADividerMovesItWithTitleBars() {
        host([0.2, 0.6, 0.2])
        rootSplit().splitView.setPosition(110, ofDividerAt: 0)
        spin()
        XCTAssertEqual(widths()[0], 110, accuracy: 3)
    }
}
