import AppKit

// Command-line import (no windows): see ImportCLI.
ImportCLI.runIfRequested()

SingleInstance.claimOrExit()

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()
