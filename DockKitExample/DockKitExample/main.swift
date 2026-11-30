import AppKit

// Top-level code is not main-actor isolated in Swift 5 mode, so assert it (this is the main thread).
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.activate(ignoringOtherApps: true)
    app.run()
}
