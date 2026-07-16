import AppKit

// Regular Dock app (icon + window), launched manually when you want it.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
