import AppKit

/// The row that replaces a tab strip over a group of one panel: the panel's
/// title at the leading edge, the panel's own accessory view at the trailing
/// edge. Drawn by `DockTabBarView` when its `showsTitleBar` is on.
///
/// The title and every point not covered by the accessory are a drag handle:
/// a press there does nothing until the pointer drags, then `onDragBegan`
/// fires with the dragging event, the same hook a tab calls. A click without
/// a drag does nothing at all. Events inside the accessory reach the accessory.
@MainActor final class DockTitleBarView: NSView {
    /// Called once per drag, with the `mouseDragged` event that begins it.
    var onDragBegan: ((NSEvent) -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private var accessoryConstraints: [NSLayoutConstraint] = []
    private(set) weak var accessory: NSView?
    private var dragBegan = false

    /// The title text shown.
    var title: String {
        get { titleLabel.stringValue }
        set { titleLabel.stringValue = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.font = .systemFont(ofSize: 11)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        // Weaker than a split item's holding priority (`DockSplitViewController`), or the title would
        // keep its pane as wide as the text and the pane could not shrink with its split. It
        // truncates instead. The accessory's width (priority 750) is the one thing that does hold a
        // pane open: it must stay clickable.
        titleLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessory(nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// A bar in a window's title-bar strip must not move the window.
    override var mouseDownCanMoveWindow: Bool { false }

    /// Puts `view` at the trailing edge at its fitting width (nil: none).
    /// The same view again changes nothing.
    func setAccessory(_ view: NSView?) {
        if view === accessory, view?.superview === self { return }
        NSLayoutConstraint.deactivate(accessoryConstraints)
        accessoryConstraints = []
        accessory?.removeFromSuperview()
        accessory = view
        guard let view else {
            accessoryConstraints = [titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)]
            NSLayoutConstraint.activate(accessoryConstraints)
            return
        }
        let fitting = view.fittingSize.width
        let width = view.widthAnchor.constraint(equalToConstant: fitting > 0 ? fitting : view.frame.width)
        width.priority = .defaultHigh
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        accessoryConstraints = [
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            view.centerYAnchor.constraint(equalTo: centerYAnchor),
            view.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            view.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            width,
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.leadingAnchor, constant: -8),
        ]
        NSLayoutConstraint.activate(accessoryConstraints)
    }

    /// Everything outside the accessory is the bar itself, so the title text
    /// is the drag handle too.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if let accessory, hit === accessory || hit.isDescendant(of: accessory) { return hit }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        dragBegan = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragBegan else { return }
        dragBegan = true
        onDragBegan?(event)
    }
}
