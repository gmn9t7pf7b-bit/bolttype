import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DEBUG
    if let dir = ProcessInfo.processInfo.environment["MURMEL_SNAPSHOT"] {
        app.setActivationPolicy(.accessory)
        DebugSnapshots.run(dir: dir)
        exit(0)
    }
    #endif
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
