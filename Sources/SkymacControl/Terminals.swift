import Darwin

/// What runs in the terminals of this Mac. Typing into one can answer a Claude's own questions, and a window's title need
/// not say that one runs there. So what a person allowed counts in a terminal only while no Claude runs in any of them.
enum Terminals {
    /// Programs that run something which cannot be seen from here.
    private static let hiding: Set = ["ssh", "mosh-client", "telnet", "docker", "podman", "kubectl", "su", "sudo"]

    /// True only if that is sure. It looks at all that has a terminal, also inside tmux or screen.
    static func areClear() -> Bool {
        var all: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&all, 3, nil, &size, nil, 0) == 0 else { return false }
        // Room for those that start in between.
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 32)
        size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&all, 3, &list, &size, nil, 0) == 0 else { return false }
        return list.prefix(size / MemoryLayout<kinfo_proc>.stride).allSatisfy { process in
            // No terminal, or gone already.
            if process.kp_eproc.e_tdev == -1 || process.kp_proc.p_stat == SZOMB { return true }
            let name = withUnsafeBytes(of: process.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return isClear(name, words: words(process.kp_proc.p_pid))
        }
    }

    /// `words`: the program's path and arguments, nil if they cannot be read.
    static func isClear(_ name: String, words: [String]?) -> Bool {
        if hiding.contains(name) { return false }
        // It is root's, so it cannot be read, and what it starts is looked at itself.
        if name == "login" { return true }
        guard let words else { return false }
        return !words.contains { $0.lowercased().contains("claude") }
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
}
