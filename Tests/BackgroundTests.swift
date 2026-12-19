import AppKit

// Simulated sources use arbitrary codes. There must be no player allowlist.
enum BackgroundTests {
    static func dictionary(_ commands: String) -> AppControl? {
        AppControl.fromDictionary(Data("<dictionary><suite>\(commands)</suite></dictionary>".utf8))
    }

    static func run() throws {
        let native = dictionary("""
            <command name="play" code="TestPlay"><direct-parameter type="specifier" optional="yes"/></command>
            <command name="pause" code="TestPaus"/>
            <command name="next track" code="TestNext"/>
            """)!
        let state = Playback(target: "101:app:", title: "Episode 5", appID: "app", pid: 101,
                             duration: 180, elapsed: 63, commands: [0, 1, 2, 4, 5, 24], appControl: native)
        precondition(state.canControl && !state.canSeek && state.skipButton(forward: false).command == nil)
        precondition(state.skipButton(forward: true).command == .send(.next))
        precondition(AppControl.discover(for: state, previous: state)?.events == native.events)
        var changed = state
        changed.primary = true
        precondition(AppControl.discover(for: changed, previous: state) == nil)
        changed.primary = false
        changed.pid = 0
        precondition(!changed.canControl && changed.toggleButton.command == nil)
        precondition(AppControl.discover(for: changed, previous: state) == nil)
        for playing in [false, true] {
            let event = native.request(.send(.toggle), pid: 101, playing: playing)!
            precondition(event.eventClass == native.code("Test"))
            precondition(event.eventID == native.code(playing ? "Paus" : "Play"))
        }
        precondition(dictionary(#"<command name="start" code="TestStrt"/>"#) == nil)
        precondition(dictionary(#"<command name="playpause" code="TestPlPs"><direct-parameter type="file"/></command>"#) == nil)
        precondition(dictionary(#"<command name="playpause" code="bad"/>"#) == nil)
        let documents = dictionary("""
            <command name="play" code="DemoPlay"><direct-parameter type="document"/></command>
            <command name="pause" code="DemoPaus"><direct-parameter type="document"/></command>
            <class-extension extends="document"><property name="current time" code="jump" type="real"/></class-extension>
            """)!
        let query = try documents.documentQuery(pid: 123)
        precondition(documents.document && query.paramDescriptor(forKeyword: documents.code("----")) != nil)
        precondition(documents.request(.seek(25), pid: 123, playing: false) != nil)
        let player = dictionary("""
            <command name="playpause" code="AbcdTogl"/>
            <command name="previous track" code="AbcdBack"/>
            <command name="next track" code="AbcdNext"/>
            <class name="application"><property name="player position" code="time" type="real"/></class>
            """)!
        for action in [MediaCommand.send(.toggle), .send(.previous), .send(.next), .seek(22.5)] {
            precondition(player.request(action, pid: 123, playing: true) != nil)
        }
        // A tab scripting interface alone must never enable background playback.
        let browser = dictionary("""
            <class name="tab" code="TTab"><responds-to command="execute"/></class>
            <command name="execute" code="TestExec">
              <direct-parameter type="specifier"/><parameter name="javascript" code="text" type="text"/>
            </command>
            """)
        precondition(browser == nil)
        print("Direct playback capability discovery and unsupported session tests passed.")
    }
}
