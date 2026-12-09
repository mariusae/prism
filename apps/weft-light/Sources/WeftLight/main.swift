import AppKit

/// When the process began, near enough: what launch is measured from.
let launched = Date()

let delegate = MainActor.assumeIsolated { AppDelegate() }
let app = NSApplication.shared
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
