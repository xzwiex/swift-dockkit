import AppKit

/// A screen as the placement rules see it (plain values, so they test without displays).
public struct DockScreenInfo: Equatable, Sendable {
    public var id: String?
    public var frame: CGRect
    public var visibleFrame: CGRect

    public init(id: String?, frame: CGRect, visibleFrame: CGRect) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

/// Where a restored window goes: its saved frame when that frame is reachable
/// on a live screen, otherwise the nearest live screen's visible area.
///
/// When this moves a window, `DockLayoutManager.getLayout()` reports the placed
/// frame afterwards, not the saved one: a host that keeps re-sending its saved
/// frame never gets an empty diff, so it should adopt `getLayout()` after
/// restoring.
public enum DockWindowPlacement {
    /// Pixels of the title-bar strip that must lie on some screen's visibleFrame for a frame to count as reachable.
    public static let minimumVisibleTitleBarWidth: CGFloat = 40
    public static let titleBarHeight: CGFloat = 24

    public static func placedFrame(for frame: CGRect, savedScreenId: String?, screens: [DockScreenInfo]) -> CGRect {
        guard let primary = screens.first else { return frame }

        if let savedScreenId, let saved = screens.first(where: { $0.id == savedScreenId }) {
            if screens.contains(where: { reachable(frame, on: $0) }) { return frame }
            return clamp(frame, onto: saved)
        }

        if savedScreenId != nil {
            if screens.contains(where: { $0.visibleFrame.contains(frame) }) { return frame }
        } else if screens.contains(where: { reachable(frame, on: $0) }) {
            return frame
        }

        var target = primary
        var bestArea: CGFloat = 0
        for screen in screens {
            let overlap = screen.visibleFrame.intersection(frame)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                target = screen
            }
        }
        return clamp(frame, onto: target)
    }

    private static func reachable(_ frame: CGRect, on screen: DockScreenInfo) -> Bool {
        let strip = CGRect(x: frame.minX, y: frame.maxY - titleBarHeight, width: frame.width, height: titleBarHeight)
        let overlap = strip.intersection(screen.visibleFrame)
        guard !overlap.isNull else { return false }
        return overlap.width >= min(minimumVisibleTitleBarWidth, frame.width) && overlap.height > 0
    }

    private static func clamp(_ frame: CGRect, onto screen: DockScreenInfo) -> CGRect {
        let vf = screen.visibleFrame
        let w = min(frame.width, vf.width)
        let h = min(frame.height, vf.height)
        let x = min(max(frame.minX, vf.minX), vf.maxX - w)
        let y = min(max(frame.minY, vf.minY), vf.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// The display's UUID, which survives reboots and reconnects (unlike its
    /// `CGDirectDisplayID` alone).
    @MainActor public static func identifier(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        let displayId = CGDirectDisplayID(number.uint32Value)
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayId)?.takeRetainedValue() else {
            return String(displayId)
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// The attached screens, primary first.
    @MainActor public static func liveScreens() -> [DockScreenInfo] {
        NSScreen.screens.map {
            DockScreenInfo(id: identifier(for: $0), frame: $0.frame, visibleFrame: $0.visibleFrame)
        }
    }
}
