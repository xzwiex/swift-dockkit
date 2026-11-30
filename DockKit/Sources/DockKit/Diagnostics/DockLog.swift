import os

/// DockKit's single logging funnel. Quiet by default: nothing is emitted until the host opts in,
/// except `fault`, which reports a broken invariant DockKit recovered from (to the unified log, never stdout).
public enum DockLog {
    private static let enabledState = OSAllocatedUnfairLock<Bool>(initialState: false)

    /// Off by default: DockKit writes no chatty diagnostics unless the host turns this on. Thread-safe.
    public static var isEnabled: Bool {
        get { enabledState.withLock { $0 } }
        set { enabledState.withLock { $0 = newValue } }
    }

    public enum Category: String, Sendable {
        case layout, reconciler, manager, window, tabs, split, stage, diagnostics
    }

    private static func logger(_ category: Category) -> Logger {
        Logger(subsystem: "DockKit", category: category.rawValue)
    }

    /// Number of debug-level messages actually emitted (test hook).
    private static let emittedState = OSAllocatedUnfairLock<Int>(initialState: 0)
    static var emittedDebugCount: Int { emittedState.withLock { $0 } }

    /// Chatty diagnostics: emitted at .debug, and only when `isEnabled`.
    static func debug(_ category: Category, _ message: @autoclosure () -> String) {
        guard isEnabled else { return }
        emit(category, message())
    }

    /// Diagnostics a host explicitly asked for through a component's `verboseLogging` flag:
    /// emitted at .debug without also requiring `isEnabled`. Quiet by default because those flags default to false.
    static func verbose(_ category: Category, _ message: @autoclosure () -> String) {
        emit(category, message())
    }

    private static func emit(_ category: Category, _ text: String) {
        emittedState.withLock { $0 += 1 }
        logger(category).debug("\(text, privacy: .public)")
    }

    /// A broken invariant DockKit recovered from (what used to be a force-unwrap or fatalError):
    /// always emitted at .error. Never to stdout.
    static func fault(_ category: Category, _ message: String) {
        logger(category).error("\(message, privacy: .public)")
    }
}
