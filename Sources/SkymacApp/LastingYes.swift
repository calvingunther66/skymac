import Darwin
import Foundation

/// The person's yes to outside use, for after a restart too.
///
/// Any program that runs as them can write a setting or a file of theirs, and so could turn itself on. So the yes is a file that
/// belongs to root, in a folder that belongs to root: macOS makes it once they typed their password. They may delete that file
/// without it, and that is all they may do to it, so it is as easy to take back as before.
struct LastingYes: Sendable {
    let file: URL
    /// Whose it has to be. A test cannot make root's.
    var owner: uid_t = 0
    /// Makes the file, once macOS asked them. A test puts its own in this place.
    var make: @Sendable (URL) async -> Void = Self.askMacOS

    static let standard = LastingYes(file: URL(filePath: "/Library/Application Support/skymac/outside-\(getuid())"))

    /// Nobody but the owner could have made it, or put it there.
    var isGiven: Bool { isOwners(file.deletingLastPathComponent(), S_IFDIR) && isOwners(file, S_IFREG) }

    private func isOwners(_ url: URL, _ kind: mode_t) -> Bool {
        var about = stat()
        // A link is not followed.
        guard lstat(url.path, &about) == 0 else { return false }
        return about.st_mode & S_IFMT == kind && about.st_uid == owner && about.st_mode & (S_IWGRP | S_IWOTH) == 0
    }

    /// True if it is given now. It waits as long as macOS's question is on the screen.
    func give() async -> Bool {
        if !isGiven { await make(file) }
        return isGiven
    }

    /// False if it is still there.
    @discardableResult func takeBack() -> Bool { unlink(file.path) == 0 || errno == ENOENT }

    // MARK: Making it

    /// What runs as root. The entry in the list lets the person delete the file, which its folder alone would not. It gets its name
    /// last, so that there is none that they cannot take back.
    static func command(_ file: URL, user: String) -> String {
        func quoted(_ text: String) -> String { "'" + text.replacing("'", with: "'\\''") + "'" }
        let (folder, file, new) = (quoted(file.deletingLastPathComponent().path), quoted(file.path), quoted(file.path + ".new"))
        return [
            "/bin/mkdir -p \(folder)", "/bin/chmod -N \(folder)", "/usr/sbin/chown 0:0 \(folder)", "/bin/chmod 755 \(folder)",
            "/bin/rm -f \(file) \(new)", "/usr/bin/touch \(new)", "/usr/sbin/chown 0:0 \(new)", "/bin/chmod 644 \(new)",
            "/bin/chmod +a \(quoted("user:\(user) allow delete")) \(new)", "/bin/mv \(new) \(file)",
        ].joined(separator: " && ")
    }

    /// macOS asks for the password itself, and skymac never sees it. Cancelling takes the question back.
    @Sendable private static func askMacOS(_ file: URL) async {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = [
            "-e", "on run {what, why}", "-e", "do shell script what with prompt why with administrator privileges", "-e", "end run",
            command(file, user: NSUserName()), "skymac wants to keep Claude Code and the command line on after a restart or an update.",
        ]
        (process.standardInput, process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                process.terminationHandler = { _ in done.resume() }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    done.resume()
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
