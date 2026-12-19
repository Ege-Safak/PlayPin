// The UI test runs its own application event loop in a separate invocation.
switch CommandLine.arguments.dropFirst().first {
case nil:
    try PlaybackTests.run()
    PlayerTests.run()
    try Render.run()
case "--menu":
    MenuTests().run()
case "--live":
    try RemoteTests.liveRead()
case "--routing":
    try RemoteTests.routing()
default:
    fatalError("Unknown test suite")
}
