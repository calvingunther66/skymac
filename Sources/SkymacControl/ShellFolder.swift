import Darwin
import Foundation

/// The folders that commands write in. What is in one is not trusted: no link is followed, and any depth is walked.
enum ShellFolder {
    /// What counts as too many files to measure.
    static let mostFiles = 200_000

    /// Folders in folders, more than which count as too large to measure.
    static let deepest = 1000

    /// Every entry below `root`, with its folder open, a folder after what is in it. `entering` is asked on the way down,
    /// with how deep that folder is. False if it was ended early: by either, or because a folder moved in the middle of it.
    @discardableResult
    static func walk(_ root: String, entering: (_ depth: Int) -> Bool = { _ in true }, _ visit: (_ folder: Int32, _ name: String, _ info: stat) -> Bool) -> Bool {
        var folder = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return false }
        defer { close(folder) }
        // One open folder at a time, however deep: the way up is "..", and what it was is remembered.
        var stack: [(names: [String], name: String, info: stat, parent: ino_t)] = [(names(folder), "", stat(), 0)]
        while let top = stack.indices.last {
            if let name = stack[top].names.popLast() {
                var info = stat()
                guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                guard info.st_mode & S_IFMT == S_IFDIR else {
                    if !visit(folder, name, info) { return false }
                    continue
                }
                if !entering(stack.count) { return false }
                if info.st_mode & 0o500 != 0o500 {
                    unlock(folder, name, info)
                    fchmodat(folder, name, info.st_mode & 0o7777 | 0o700, AT_SYMLINK_NOFOLLOW)
                }
                var here = stat()
                let child = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0, fstat(folder, &here) == 0 else {
                    if child >= 0 { close(child) }
                    continue
                }
                close(folder)
                folder = child
                stack.append((names(folder), name, info, here.st_ino))
            } else {
                let done = stack.removeLast()
                if stack.isEmpty { break }
                let parent = openat(folder, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                var info = stat()
                guard parent >= 0, fstat(parent, &info) == 0, info.st_ino == done.parent else {
                    if parent >= 0 { close(parent) }
                    return false
                }
                close(folder)
                folder = parent
                if !visit(folder, done.name, done.info) { return false }
            }
        }
        return true
    }

    private static func names(_ folder: Int32) -> [String] {
        let copy = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0, let list = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            return []
        }
        defer { closedir(list) }
        var names: [String] = []
        while let entry = readdir(list) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// Takes off the flags that keep a file from being changed or removed.
    private static func unlock(_ folder: Int32, _ name: String, _ info: stat) {
        guard info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND) != 0 else { return }
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_FLAGS)
        var flags: UInt32 = 0
        _ = setattrlistat(folder, name, &list, &flags, MemoryLayout<UInt32>.size, UInt32(FSOPT_NOFOLLOW))
    }

    /// Whether it takes more than that on the disk, or holds too many or too deep to measure. Nil if that is not known:
    /// `stop` said so, or a folder moved in the middle of it.
    static func isOver(_ root: String, _ limit: Int64, files most: Int = mostFiles, stop: () -> Bool = { false }) -> Bool? {
        var (bytes, files, over) = (Int64(0), 0, false)
        func goOn() -> Bool {
            over = over || bytes > limit || files > most
            return !over && !stop()
        }
        // A folder is counted on the way down, so that a long chain of them ends this before its bottom.
        let finished = walk(
            root,
            entering: { depth in
                files += 1
                over = depth > deepest
                return goOn()
            }
        ) { _, _, info in
            bytes += Int64(info.st_blocks) * 512
            if info.st_mode & S_IFMT != S_IFDIR { files += 1 }
            return goOn()
        }
        return over ? true : finished ? false : nil
    }

    static let quarantineName = "com.apple.quarantine"

    /// macOS's mark of what came from somewhere else, on the folder and all in it. Links get their own, and none is followed.
    static func quarantine(_ root: String) {
        let mark = Array("0081;\(String(Int(Date.now.timeIntervalSince1970), radix: 16));skymac;".utf8)
        func put(_ file: Int32) { _ = mark.withUnsafeBytes { fsetxattr(file, quarantineName, $0.baseAddress, $0.count, 0, 0) } }
        walk(root) { folder, name, info in
            unlock(folder, name, info)
            let mode = info.st_mode & 0o7777
            // Writing the mark takes the right to write the file, for that moment.
            let opens = info.st_mode & S_IFMT != S_IFLNK && mode & 0o600 != 0o600
            if opens { fchmodat(folder, name, mode | 0o600, AT_SYMLINK_NOFOLLOW) }
            let file = openat(folder, name, O_RDONLY | O_SYMLINK | O_NONBLOCK | O_CLOEXEC)
            if file >= 0 {
                put(file)
                close(file)
            }
            if opens { fchmodat(folder, name, mode, AT_SYMLINK_NOFOLLOW) }
            return true
        }
        let file = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if file >= 0 {
            put(file)
            close(file)
        }
    }

    /// Removes it with all in it. A link is removed, and not what it points at.
    static func remove(_ root: String) {
        var info = stat()
        guard lstat(root, &info) == 0 else { return }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            unlink(root)
            return
        }
        walk(root) { folder, name, info in
            unlock(folder, name, info)
            var here = stat()
            if fstat(folder, &here) == 0, here.st_mode & 0o300 != 0o300 { fchmod(folder, here.st_mode & 0o7777 | 0o700) }
            unlinkat(folder, name, info.st_mode & S_IFMT == S_IFDIR ? AT_REMOVEDIR : 0)
            return true
        }
        rmdir(root)
    }

    /// Whether what is at that path is `root` or in it, by any spelling, case or link. It is told by which folder it is, not by its name.
    static func holds(_ root: String, _ path: String) -> Bool {
        var wanted = stat()
        guard stat(root, &wanted) == 0, path.hasPrefix("/") else { return false }
        for candidate in [path, (path as NSString).standardizingPath, Fence.real(path)].compactMap(\.self) {
            var here = candidate
            while true {
                var info = stat()
                if stat(here, &info) == 0, info.st_dev == wanted.st_dev, info.st_ino == wanted.st_ino { return true }
                let parent = (here as NSString).deletingLastPathComponent
                if parent == here || parent.isEmpty { break }
                here = parent
            }
        }
        return false
    }
}
