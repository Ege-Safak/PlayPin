import AppKit

let app = PlayPinApplication.shared
let delegate = MenuBar()
app.delegate = delegate
withExtendedLifetime(delegate) { app.run() }
