import AppKit
import Darwin
import FreefallClient

/// What runs in the terminals of this Mac. Typing into one can answer a Claude's own questions, and a window's title need
/// not say that one runs there. So what a person allowed counts in a terminal only while it is sure that no Claude can get it:
/// none runs in any terminal, or the window is one of Terminal's, and a shell alone is in front there. What a line does that a
/// person allowed is theirs to judge, as it stands on the card.
enum Terminals {
    /// Programs that run something which cannot be seen from here.
    private static let hiding: Set = ["ssh", "mosh-client", "telnet", "docker", "podman", "kubectl", "su", "sudo"]
    private static let shells: Set = ["zsh", "bash", "sh", "dash", "fish", "ksh", "tcsh", "csh"]
    /// Programs that keep other terminals, or pass on to one what is typed. They need not have a terminal themselves.
    private static let keepers: Set = ["tmux", "screen", "zellij", "dtach", "abduco", "shpool", "script", "expect", "ttyd", "tmate"]
    private static let terminal = "com.apple.Terminal"

    /// A program that has a terminal. `words`: its path and arguments, nil if they cannot be read.
    struct Program: Equatable {
        var name: String
        var words: [String]?
        /// What is typed goes to its group.
        var isInFront = false
    }

    /// True only if that is sure. It looks at all that has a terminal, also inside tmux or screen.
    static func areClear() -> Bool { programs()?.allSatisfy { isClear($0.name, words: $0.words) } ?? false }

    /// The same for one window alone, the one that gets the keys. Only Terminal tells which terminal a window shows.
    @MainActor static func isClear(_ app: NSRunningApplication, _ window: AXNode?) -> Bool {
        guard app.bundleIdentifier == terminal, let window, let number = number(of: window),
            // A step can name a control in another window than the one that gets the keys.
            let front = focusedWindow(of: app), self.number(of: front) == number,
            let device = device(of: number, in: app.processIdentifier), let programs = programs(on: device), let names = names(),
            isClear(programs, beside: names),
            // Terminal took a moment to answer, and the person may have turned to another window.
            let now = focusedWindow(of: app), self.number(of: now) == number
        else { return false }
        return true
    }

    /// Whether a shell alone gets what is typed there. What is behind can come to the front, so that may be nothing doubtful either.
    /// `beside`: the names of all that runs on this Mac. A line typed here can send keys on to the terminals of tmux and the like.
    static func isClear(_ programs: [Program], beside names: Set<String>) -> Bool {
        let front = programs.filter(\.isInFront)
        return names.isDisjoint(with: keepers) && !front.isEmpty && front.allSatisfy(isPlainShell) && programs.allSatisfy { isClear($0.name, words: $0.words) }
    }

    /// One that takes its lines from the person, and not from a script, which may read what is typed and pass it on.
    private static func isPlainShell(_ program: Program) -> Bool {
        guard shells.contains(program.name), let words = program.words else { return false }
        return words.dropFirst(2).allSatisfy { ["-l", "-i", "-il", "-li", "--login", "--interactive"].contains($0) }
    }

    static func isClear(_ name: String, words: [String]?) -> Bool {
        if hiding.contains(name) || isClaude(name, words: words) { return false }
        // It is root's, so it cannot be read, and what it starts is looked at itself.
        if name == "login" { return true }
        return words != nil
    }

    /// Surely a Claude, by what it is called or what it was started with. What cannot be read is not sure.
    static func isClaude(_ name: String, words: [String]?) -> Bool { ([name] + (words ?? [])).contains { $0.lowercased().contains("claude") } }

    // MARK: What runs

    /// All that has a terminal, or has that one. Nil if it cannot be told.
    static func programs(on device: dev_t? = nil) -> [Program]? {
        processes()?.compactMap { process in
            let its = process.kp_eproc
            // No terminal, or gone already.
            if its.e_tdev == -1 || process.kp_proc.p_stat == SZOMB { return nil }
            if let device, its.e_tdev != device { return nil }
            return Program(name: name(process), words: words(process.kp_proc.p_pid), isInFront: its.e_pgid == its.e_tpgid)
        }
    }

    private static func names() -> Set<String>? { processes().map { Set($0.map { name($0).lowercased() }) } }

    private static func name(_ process: kinfo_proc) -> String {
        withUnsafeBytes(of: process.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func processes() -> ArraySlice<kinfo_proc>? {
        var all: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&all, 3, nil, &size, nil, 0) == 0 else { return nil }
        // Room for those that start in between.
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 32)
        size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&all, 3, &list, &size, nil, 0) == 0 else { return nil }
        return list.prefix(size / MemoryLayout<kinfo_proc>.stride)
    }

    /// Without the environment, which follows the arguments.
    static func words(_ pid: pid_t) -> [String]? {
        var one: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&one, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&one, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return nil }
        let count = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        // The path, then zeros up to the first argument.
        let words = bytes[4..<size].split(separator: 0).prefix(count + 1).map { String(decoding: $0, as: UTF8.self) }
        return words.isEmpty ? nil : words
    }

    // MARK: Which terminal a window shows

    static func focusedWindow(of app: NSRunningApplication) -> AXNode? {
        guard let front = AXNode.application(pid: app.processIdentifier).attr(kAXFocusedWindowAttribute), CFGetTypeID(front) == AXUIElementGetTypeID() else { return nil }
        return AXNode(front as! AXUIElement)
    }

    /// The window server's number, which is also what Terminal calls the window.
    static func number(of window: AXNode) -> CGWindowID? {
        var number: CGWindowID = 0
        return windowNumber(window.element, &number) == .success && number != 0 ? number : nil
    }

    /// Asks Terminal for the terminal of the tab that this window shows. Nil without the person's leave, which is not asked for here.
    @MainActor static func device(of window: CGWindowID, in pid: pid_t) -> dev_t? {
        let shown = object("cwin", "ID  ", NSAppleEventDescriptor(int32: Int32(bitPattern: window)), in: .null())
            .flatMap { object("prop", "prop", NSAppleEventDescriptor(typeCode: code("tcnt")), in: $0) }
            .flatMap { object("prop", "prop", NSAppleEventDescriptor(typeCode: code("ttty")), in: $0) }
        guard let shown else { return nil }
        let event = NSAppleEventDescriptor(
            eventClass: code("core"), eventID: code("getd"), targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(shown, forKeyword: code("----"))
        let quietly = NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
        guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract, quietly], timeout: 0.5),
            reply.paramDescriptor(forKeyword: code("errn")).map({ $0.int32Value == 0 }) ?? true,
            let path = reply.paramDescriptor(forKeyword: code("----"))?.stringValue, path.wholeMatch(of: /\/dev\/ttys[0-9]+/) != nil
        else { return nil }
        var about = stat()
        guard lstat(path, &about) == 0, about.st_mode & S_IFMT == S_IFCHR else { return nil }
        return about.st_rdev
    }

    /// What Apple Events call an object: which kind, how it is named, its name, and what it is in.
    private static func object(_ kind: String, _ form: String, _ name: NSAppleEventDescriptor, in container: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(kind)), forKeyword: code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(name, forKeyword: code("seld"))
        record.setDescriptor(container, forKeyword: code("from"))
        return record.coerce(toDescriptorType: code("obj "))
    }

    private static func code(_ four: String) -> FourCharCode { four.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }

    /// macOS asks the person, once, whether skymac may ask Terminal. It waits for their answer.
    nonisolated static func askForTerminal() async {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: terminal).first?.processIdentifier else { return }
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                let terminal = NSAppleEventDescriptor(processIdentifier: pid)
                _ = AEDeterminePermissionToAutomateTarget(terminal.aeDesc, typeWildCard, typeWildCard, true)
                done.resume()
            }
        }
    }
}

/// Not in the public headers. Nothing public ties a window that Accessibility gives to the window server's.
@_silgen_name("_AXUIElementGetWindow") private func windowNumber(_ element: AXUIElement, _ number: UnsafeMutablePointer<CGWindowID>) -> AXError
