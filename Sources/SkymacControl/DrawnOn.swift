import AppKit
import FreefallClient
import FreefallCore
import SkymacCore

/// What a picture shows of a control or a place.
struct Seen: Sendable {
    /// For the card.
    let text: String
    /// What a yes is for. Around a place that is only what is at it: a clock or a counter beside it goes on by itself.
    let here: String

    init(_ text: String, here: String? = nil) { (self.text, self.here) = (text, here ?? text) }

    /// Whether it is no longer what the person said yes to.
    func isChange(from before: Seen, at spot: Spot, _ target: ActionTarget?) -> Bool {
        if case .place = spot {
            // Nothing may be written at the place itself. A new risk beside it counts too.
            return !Drawn.isSame(before.here, here) || Gate.risk(drawn: text, on: "AXButton", named: [before.text]) != nil
        }
        guard !Drawn.isSame(before.here, here) else { return false }
        // One with a name was only asked about for a risk drawn on it. Without any there it is what its name says, and that is compared too.
        guard let target, Gate.hasName(target) else { return true }
        return Gate.risk(drawn: here, on: target.role, named: target.names) != nil
    }
}

/// Words that the picture shows on or around what a step is for, with a letter wrong now and then. They go to the person's card and, from a look, to
/// the brain, and never into the log. They are no name: the gate lets them add a question, and nothing else.
extension Hands {
    /// The longest wait for a picture and its words. Without them the question is asked all the same.
    static let readingSeconds = 1.0
    /// The most controls that a look gives words to, and the most that it looks at for that.
    static let (mostReadings, mostUnnamed) = (20, 60)

    /// Nil if it could not be read, or not in time. Empty if nothing is written there.
    /// `asInLook`: without the words of smaller controls in it, to compare with what a look kept.
    func read(_ spot: Spot, in app: NSRunningApplication, asInLook: Bool = false, for request: String?) async -> Seen? {
        guard (try? mayPhotograph(app, request)) != nil else { return nil }
        return await within(Self.readingSeconds, for: request) { [self] in
            guard let found = await words.read({ try await self.photograph(app, spot, request) }) else { return nil }
            switch spot {
            case .control(_, let frame):
                // The picture of a control has a little more in it than the control.
                let reader = reader(for: request)
                let others = asInLook && reader.latest.pid == app.processIdentifier ? reader.latest.controls.filter(\.isActionable).map(\.frame) : []
                return Seen(Drawn.share(found, among: [frame] + others.filter { !Self.isSame($0, frame) })[0] ?? "")
            case .place(let point): return Seen(Drawn.line(found.map(\.text).joined(separator: " ")), here: Drawn.at(point, in: found))
            case .largestWindow, .window: return Seen(Drawn.line(found.map(\.text).joined(separator: " ")))
            }
        }
    }

    /// Gives the unnamed controls of a reading the words that the picture shows on them. Without any there is no picture.
    public func readUnnamed(in reading: Reading, of app: NSRunningApplication, for request: String?) async -> Reading {
        let pid = app.processIdentifier
        let reader = reader(for: request)
        let unnamed = reading.controls.filter(\.isUnnamed).prefix(Self.mostUnnamed).compactMap { control in reader.element(control.id).map { (control, $0.node) } }
        guard !unnamed.isEmpty, task(request)?.unread.contains(pid) != true, (try? mayPhotograph(app, request)) != nil else { return reading }
        let found = await within(Self.readingSeconds, for: request) { [self] () async -> [String: String]? in
            // A label beside it or a picture inside can name it. The gate counts those names, so this has to do the same.
            let names = await away { unnamed.map { control, node in ScreenReader.names(of: node).first { Gate.hasName(ActionTarget(role: control.role, names: [$0])) } } }
            var notes: [String: String] = [:]
            for ((control, _), name) in zip(unnamed, names) { notes[control.id] = name.map { " (named \"\(Drawn.line($0, limit: 60))\")" } }
            let nameless = unnamed.filter { notes[$0.0.id] == nil }
            guard let node = nameless.first?.1 else { return notes }
            guard let drawn = await readControls(of: app, for: request, { [self] in try await photograph(app, .window(of: node), request) }) else { return nil }
            for (control, _) in nameless.filter({ drawn[$0.0.id] != nil }).prefix(Self.mostReadings) {
                notes[control.id] = " (no name; the picture shows \"\(Drawn.line(drawn[control.id]!, limit: 60))\")"
            }
            return notes
        }
        guard let found else {
            // While macOS still gets Vision ready, a later look may have more luck.
            if words.isWarm, (try? check(request)) != nil { task(request)?.unread.insert(pid) }
            return reading
        }
        var reading = reading
        for control in reading.controls { if let line = control.line, let note = found[control.id] { reading.lines[line] += note } }
        return reading
    }

    /// Reads a picture and shares its words among the controls of the last look that take a press, by id. What speaks of a risk is kept for the
    /// question before that control is pressed. Which names it has is only looked at then. Nil if it could not be read.
    func readControls(of app: NSRunningApplication, for request: String?, _ picture: @escaping @MainActor () async throws -> MaskedPicture) async -> [String: String]? {
        let reader = reader(for: request)
        guard reader.latest.pid == app.processIdentifier else { return nil }
        // A text in a button is not one of its own.
        let controls = reader.latest.controls.filter(\.isActionable)
        var area = CGRect.null
        let found = await words.read {
            let picture = try await picture()
            area = picture.area
            return picture
        }
        guard let found else { return nil }
        let shares = Drawn.share(found, among: controls.map(\.frame))
        let known = controls.indices.compactMap { index -> (control: Reading.Control, text: String, known: ScreenReader.Known)? in
            let control = controls[index]
            guard let text = shares[index], AXNode.pressRoles.contains(control.role), area.contains(CGPoint(x: control.frame.midX, y: control.frame.midY)) else { return nil }
            // Of the others there is nothing to say or to keep.
            guard control.isUnnamed || Gate.risk(drawn: text, on: control.role, named: []) != nil else { return nil }
            return reader.element(control.id).map { (control, text, $0) }
        }
        // It may have moved since the look, or be in another window that has the same place.
        let still = await away { [area] in
            known.filter { ElementCheck.changed($0.known.snapshot, ElementReader.snapshot($0.known.node)) == nil && Self.windowFrame(of: $0.known.node).map { Self.isSame($0, area) } == true }
        }
        guard (try? check(request)) != nil else { return nil }
        for item in still { reader.keep(item.text, on: item.known.node, role: item.control.role) }
        return Dictionary(still.map { ($0.control.id, $0.text) }) { first, _ in first }
    }

    /// Nil when time is up or the request may not go on, at once. The work then goes on alone to its next wait, and its result is dropped.
    func within<T: Sendable>(_ seconds: Double, for request: String?, _ work: @escaping @MainActor () async -> T?) async -> T? {
        var (result, isDone) = (T?.none, false)
        let task = Task {
            result = await work()
            isDone = true
        }
        let end = ContinuousClock.now + .seconds(seconds)
        while !isDone, ContinuousClock.now < end, !Task.isCancelled, (try? check(request)) != nil { try? await Task.sleep(for: .milliseconds(10)) }
        guard isDone, (try? check(request)) != nil else {
            task.cancel()
            return nil
        }
        return result
    }
}
