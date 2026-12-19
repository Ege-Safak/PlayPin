import AppKit

// Discover commands from local scripting resources. The bundle identifier
// verifies the destination before discovery and again before dispatch.
struct AppControl: Sendable {
    var events: [Transport: String] = [:]
    var position: String?
    var wholeSeconds = false
    var document = false

    private var supportsToggle: Bool {
        events[.toggle] != nil || (events[.play] != nil && events[.pause] != nil)
    }

    private static func running(_ state: Playback) -> NSRunningApplication? {
        guard let pid = state.pid, pid > 0, let appID = state.appID,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, app.bundleIdentifier == appID else { return nil }
        return app
    }

    // Cache unsupported dictionaries too. Discovery only reads local resources.
    static func discover(for state: Playback, previous: Playback?) -> Self? {
        guard state.needsAppControl else { return nil }
        if let previous, previous.needsAppControl, state.isSameProcess(as: previous) {
            return previous.appControl
        }
        guard let url = running(state)?.bundleURL, let bundle = Bundle(url: url) else { return nil }
        if let name = bundle.object(forInfoDictionaryKey: "OSAScriptingDefinition") as? String,
           name == (name as NSString).lastPathComponent, name.hasSuffix(".sdef"),
           let file = bundle.url(forResource: name, withExtension: nil),
           let data = try? Data(contentsOf: file) {
            return fromDictionary(data)
        }
        for file in bundle.urls(forResourcesWithExtension: "scriptSuite", subdirectory: nil) ?? [] {
            if let control = legacySuite(file) { return control }
        }
        return nil
    }

    private static func validCode(_ value: String, length: Int = 4) -> Bool {
        value.utf8.count == length && value.utf8.allSatisfy { (32...126).contains($0) }
    }

    private mutating func register(_ name: String, code: String, description: String) {
        guard Self.validCode(code, length: 8) else { return }
        let description = description.lowercased()
        switch name.lowercased().filter(\.isLetter) {
        case "playpause", "toggleplaypause": events[.toggle] = code
        case "play":
            events[.play] = code
            if description.contains("pause") { events[.toggle] = code }
        case "pause" where !description.contains("recording"): events[.pause] = code
        case "stop" where document && description.contains("movie"):
            if events[.pause] == nil { events[.pause] = code }
        case "nexttrack", "nextitem", "next", "stepforward": events[.next] = code
        case "previoustrack", "previousitem", "previous", "stepbackward": events[.previous] = code
        default: break
        }
    }

    static func fromDictionary(_ data: Data) -> Self? {
        guard let xml = try? XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever),
              let commands = try? xml.nodes(forXPath: "/dictionary/suite/command") as? [XMLElement] else { return nil }
        var app = Self()
        var documents = Self(document: true)
        for command in commands {
            let name = command.attr("name"), code = command.attr("code")
            let direct = command.elements(forName: "direct-parameter").first
            let parameters = command.elements(forName: "parameter")
            guard parameters.allSatisfy({ $0.attr("optional") == "yes" }) else { continue }
            if direct?.attr("type") == "document" {
                documents.register(name, code: code, description: command.attr("description"))
            } else if direct == nil || direct?.attr("optional") == "yes" {
                app.register(name, code: code, description: command.attr("description"))
            }
        }
        var result = app.supportsToggle ? app : documents
        guard result.supportsToggle else { return nil }
        let scope = result.document ? "document" : "application"
        let properties = try? xml.nodes(forXPath: "/dictionary/suite/*[@name='\(scope)' or @extends='\(scope)']/property")
        for case let property as XMLElement in properties ?? [] {
            guard ["player position", "current time"].contains(property.attr("name").lowercased()),
                  property.attr("access") != "r", validCode(property.attr("code")),
                  ["integer", "real", "number"].contains(property.attr("type")) else { continue }
            result.position = property.attr("code")
            result.wholeSeconds = property.attr("type") == "integer"
        }
        return result
    }

    private static func legacySuite(_ file: URL) -> Self? {
        guard let suite = NSDictionary(contentsOf: file),
              let names = NSDictionary(contentsOf: file.deletingPathExtension().appendingPathExtension("scriptTerminology")),
              let prefix = suite["AppleEventCode"] as? String, validCode(prefix),
              let commands = suite["Commands"] as? [String: [String: Any]],
              let terms = names["Commands"] as? [String: [String: Any]] else { return nil }
        var control = Self()
        for (key, command) in commands {
            guard let code = command["AppleEventCode"] as? String, command["Arguments"] == nil,
                  let name = terms[key]?["Name"] as? String else { continue }
            control.register(name, code: prefix + code, description: terms[key]?["Description"] as? String ?? "")
        }
        guard control.supportsToggle else { return nil }
        let classes = suite["Classes"] as? [String: [String: Any]]
        for item in (classes ?? [:]).values where item["AppleEventCode"] as? String == "capp" {
            guard let properties = item["Attributes"] as? [String: [String: Any]] else { continue }
            for (key, detail) in properties where ["currentTime", "playerPosition"].contains(key) {
                if let code = detail["AppleEventCode"] as? String, validCode(code),
                   detail["ReadOnly"] as? Bool != true, detail["ReadOnly"] as? String != "YES" {
                    control.position = code
                    control.wholeSeconds = true
                }
            }
        }
        return control
    }
}

// Build Apple events only in response to a command from the user.
extension AppControl {
    typealias Descriptor = NSAppleEventDescriptor

    func code(_ text: String) -> UInt32 {
        precondition(text.utf8.count == 4)
        return text.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private func object(_ type: String, _ form: String, _ key: Descriptor, in parent: Descriptor? = nil) throws -> Descriptor {
        let spec = Descriptor.record()
        spec.setDescriptor(Descriptor(typeCode: code(type)), forKeyword: code("want"))
        spec.setDescriptor(Descriptor(enumCode: code(form)), forKeyword: code("form"))
        spec.setDescriptor(key, forKeyword: code("seld"))
        spec.setDescriptor(parent ?? Descriptor.null(), forKeyword: code("from"))
        guard let object = spec.coerce(toDescriptorType: code("obj ")) else { throw PlaybackFailure.unavailable }
        return object
    }

    private func event(_ name: String, pid: pid_t, direct: Descriptor? = nil) -> Descriptor {
        let message = Descriptor(eventClass: code(String(name.prefix(4))), eventID: code(String(name.suffix(4))),
                                 targetDescriptor: Descriptor(processIdentifier: pid),
                                 returnID: -1, transactionID: 0)
        if let direct { message.setParam(direct, forKeyword: code("----")) }
        return message
    }

    private func send(_ message: Descriptor) throws -> Descriptor? {
        let reply = try message.sendEvent(options: .waitForReply, timeout: 5)
        let status = reply.paramDescriptor(forKeyword: code("errn"))?.int32Value ?? 0
        if status != 0 { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return reply.paramDescriptor(forKeyword: code("----"))
    }

    func documentQuery(pid: pid_t) throws -> Descriptor {
        var ordinal = code("all ")
        guard let key = Descriptor(descriptorType: code("abso"), bytes: &ordinal, length: MemoryLayout<UInt32>.size)
        else { throw CocoaError(.coderInvalidValue) }
        let documents = try object("docu", "indx", key)
        let names = try object("prop", "prop", Descriptor(typeCode: code("pnam")), in: documents)
        return event("coregetd", pid: pid, direct: names)
    }

    private func movie(pid: pid_t, title: String) throws -> Descriptor {
        guard let list = try send(documentQuery(pid: pid)), list.numberOfItems > 0 else {
            throw CocoaError(.fileNoSuchFile)
        }
        if list.numberOfItems == 1 { return try object("docu", "indx", Descriptor(int32: 1)) }
        // With several windows, only control a matching document.
        for i in 1...list.numberOfItems {
            guard let name = list.atIndex(i)?.stringValue else { continue }
            if name == title || (name as NSString).deletingPathExtension == title {
                return try object("docu", "name", Descriptor(string: name))
            }
        }
        throw CocoaError(.fileNoSuchFile)
    }

    func request(_ command: MediaCommand, pid: pid_t, playing: Bool, document: Descriptor? = nil) -> Descriptor? {
        switch command {
        case .seek(let seconds):
            guard let position, seconds.isFinite, seconds >= 0, seconds <= Double(Int32.max) else { return nil }
            guard let spec = try? object("prop", "prop", Descriptor(typeCode: code(position)), in: document) else { return nil }
            let message = event("coresetd", pid: pid, direct: spec)
            let value = wholeSeconds ? Descriptor(int32: Int32(seconds)) : Descriptor(double: seconds)
            message.setParam(value, forKeyword: code("data"))
            return message
        case .send(let action):
            let name = switch action {
            case .toggle: events[.toggle] ?? events[playing ? .pause : .play]
            case .play, .pause: events[action] ?? events[.toggle]
            default: events[action]
            }
            return name.map { event($0, pid: pid, direct: document) }
        }
    }

    func perform(_ command: MediaCommand, state: Playback) throws {
        guard let pid = Self.running(state)?.processIdentifier else { throw PlaybackFailure.unavailable }
        let target = document ? try movie(pid: pid, title: state.title) : nil
        guard let message = request(command, pid: pid, playing: state.playing, document: target) else {
            throw PlaybackFailure.unavailable
        }
        _ = try send(message)
    }
}

private extension XMLElement {
    func attr(_ name: String) -> String { attribute(forName: name)?.stringValue ?? "" }
}
