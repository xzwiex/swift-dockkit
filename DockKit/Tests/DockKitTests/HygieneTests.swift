import XCTest
import Foundation
@testable import DockKit

final class HygieneTests: XCTestCase {
    /// Scans production sources for stdout prints and crash sites.
    func testSourcesHaveNoPrintsOrForcedCrashes() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/DockKit")
        let patterns: [(String, NSRegularExpression)] = try [
            ("print(", #"\bprint\("#),
            ("try!", #"try!"#),
            ("as!", #"as!"#),
            ("fatalError(", #"fatalError\("#),
            ("NSLog(", #"\bNSLog\("#),
            ("debugPrint(", #"\bdebugPrint\("#),
            ("dump(", #"(^|[^\w\.])dump\("#),
            ("standardError", #"FileHandle\.standardError"#),
            ("os_log(", #"\bos_log\("#),
            ("force-unwrap", #"[\w\)\]]!\s*(\.|\)|,|\[|$)"#),
        ].map { ($0.0, try NSRegularExpression(pattern: $0.1)) }

        // Implicitly unwrapped stored-property declarations (`var x: T!`) are allowed; uses are not.
        let iuoDeclaration = try NSRegularExpression(pattern: #"^\s*(@\w+\s+)?((private|fileprivate|internal|public|open|static|weak|lazy|final)\s+)*(var|let)\s+\w+\s*:\s*[\w\.<>\[\]]+!\s*(=.*)?$"#)

        var violations: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for (i, rawLine) in text.components(separatedBy: "\n").enumerated() {
                var line = rawLine
                if let r = line.range(of: "//") { line = String(line[..<r.lowerBound]) }
                let range = NSRange(line.startIndex..., in: line)
                if iuoDeclaration.firstMatch(in: line, range: range) != nil { continue }
                for (name, re) in patterns where re.firstMatch(in: line, range: range) != nil {
                    if name == "fatalError(" && line.contains("init(coder:) has not been implemented") { continue }
                    violations.append("\(url.path.replacingOccurrences(of: root.path + "/", with: "")):\(i + 1): \(name): \(rawLine.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        XCTAssertTrue(violations.isEmpty, "\(violations.count) violation(s):\n" + violations.joined(separator: "\n"))
    }

    func testLayoutWarningsAreSilentByDefault() throws {
        fflush(stdout)
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&fds), 0)
        let saved = dup(STDOUT_FILENO)
        dup2(fds[1], STDOUT_FILENO)

        _ = DockLayout(panels: []).movingChild(UUID(), toGroupId: UUID(), at: 0)
        fflush(stdout)

        dup2(saved, STDOUT_FILENO)
        close(saved)
        close(fds[1])
        let flags = fcntl(fds[0], F_GETFL)
        _ = fcntl(fds[0], F_SETFL, flags | O_NONBLOCK)
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(fds[0], &buf, buf.count)
        close(fds[0])
        let output = n > 0 ? String(decoding: buf[..<n], as: UTF8.self) : ""
        XCTAssertEqual(output, "", "DockKit wrote to stdout")
    }
}

@MainActor final class DockLogBehaviourTests: DockKitTestCase {
    func testDebugMessageIsNotEvaluatedWhenLoggingIsDisabled() {
        let saved = DockLog.isEnabled
        defer { DockLog.isEnabled = saved }
        var evaluations = 0
        func message() -> String { evaluations += 1; return "m" }

        DockLog.isEnabled = false
        DockLog.debug(.layout, message())
        XCTAssertEqual(evaluations, 0)

        DockLog.isEnabled = true
        DockLog.debug(.layout, message())
        XCTAssertEqual(evaluations, 1)
    }

    func testVerboseLoggingEmitsThroughDockLogWithoutIsEnabled() {
        let saved = DockLog.isEnabled
        defer { DockLog.isEnabled = saved }
        DockLog.isEnabled = false
        let ps = makePanels("a", "b")

        let before = DockLog.emittedDebugCount
        manager.updateLayout(DockLayout(panels: [{ var r = tabGroupRoot([ps[0]]); r.isTopLevelWindow = true; r.frame = frame(slot: 1); return r }()]))
        XCTAssertEqual(DockLog.emittedDebugCount, before, "default (verboseLogging off) must stay quiet")

        manager.verboseLogging = true
        var r2 = tabGroupRoot([ps[0], ps[1]]); r2.isTopLevelWindow = true; r2.frame = frame(slot: 1)
        manager.updateLayout(DockLayout(panels: [r2]))
        XCTAssertGreaterThan(DockLog.emittedDebugCount, before, "verboseLogging = true must emit")
    }

    func testSplitControllerAroundContentPanelIsNotCorrupted() {
        let content = Panel(title: "plain", content: .content)
        let vc = DockSplitViewController(panel: content)
        let extra = Panel(content: .group(PanelGroup(style: .tabs)))
        vc.insertChild(extra, at: 0)
        XCTAssertNil(vc.panel.group)
        if case .content = vc.panel.content {} else { XCTFail("panel content was replaced") }
        XCTAssertEqual(vc.splitViewItems.count, 0)
    }

    func testReconcileSplitGuardFallsBackToRebuild() {
        let ps = makePanels("a")
        let window = openWindow([ps[0]], slot: 1)
        let content = Panel(title: "plain", content: .content)
        let vc = DockSplitViewController(panel: content)
        let target = Panel(content: .group(PanelGroup(style: .split)))
        let ok = DockLayoutReconciler().reconcileSplit(vc, with: target, targetGroup: target.group!, window: window)
        XCTAssertFalse(ok, "must ask for a rebuild")
        if case .content = vc.panel.content {} else { XCTFail("panel content was replaced") }
        assertConsistent()
    }
}
