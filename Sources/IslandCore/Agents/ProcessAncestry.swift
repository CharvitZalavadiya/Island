import Darwin
import Foundation

/// The machine's processes, as far as finding an agent's terminal needs them. Tests hand the walk a made-up one.
public struct ProcessTable {
    /// The parent of a process; nil when there is no such process.
    public var parent: (Int32) -> Int32?
    /// Where a process's program is on disk; nil when that cannot be told (the process is gone, or belongs to someone else).
    public var executablePath: (Int32) -> String?

    public init(parent: @escaping (Int32) -> Int32?, executablePath: @escaping (Int32) -> String?) {
        self.parent = parent
        self.executablePath = executablePath
    }

    /// The real one: the parent from the kernel's process list (`sysctl`), the path from `proc_pidpath`.
    public static let system = ProcessTable(parent: systemParent, executablePath: systemExecutablePath)

    private static func systemParent(of pid: Int32) -> Int32? {
        guard pid > 0 else { return nil }
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.size else { return nil }
        // A pid nobody has answers with success and no data (size 0, caught above); this also guards against a stale record.
        guard info.kp_proc.p_pid == pid else { return nil }
        return info.kp_eproc.e_ppid
    }

    private static func systemExecutablePath(of pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
        guard length > 0 else { return nil }
        let path = String(decoding: buffer.prefix(length).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return path.isEmpty ? nil : path
    }
}

/// Which terminal or editor an agent runs in: the app that one of its parent processes lives in.
public enum ProcessAncestry {
    /// How many processes the walk looks at, the one it starts from included. A real chain is a handful long.
    static let maxProcesses = 32

    /// The bundle id of the first app found at or above `pid`: for each process, its program's path is checked for a `.app`
    /// folder, and the first one whose app has a bundle id wins. nil when no parent is inside an app (tmux, ssh), when a
    /// parent cannot be found, and when the chain is longer than `maxProcesses`.
    ///
    /// The walk ends at launchd (pid 1) and below, at a process the table cannot place, and at a process it has seen already
    /// (a loop in a made-up table, or a table that changed under the walk).
    public static func terminalBundleID(startingAt pid: Int32, table: ProcessTable = .system,
                                        bundleID: (String) -> String? = ProcessAncestry.bundleIDOfApp) -> String? {
        var seen = Set<Int32>()
        var current = pid
        for _ in 0..<maxProcesses {
            guard current > 1, seen.insert(current).inserted else { return nil }
            if let path = table.executablePath(current), let app = outermostApp(in: path), let id = bundleID(app) { return id }
            guard let next = table.parent(current) else { return nil }
            current = next
        }
        return nil
    }

    /// The bundle id of the app at `appPath`, read from its Info.plist; nil for a folder that is no app or has none.
    public static func bundleIDOfApp(_ appPath: String) -> String? {
        guard let id = Bundle(path: appPath)?.bundleIdentifier, !id.isEmpty else { return nil }
        return id
    }

    /// The app that holds the program at `path`: the OUTERMOST folder named `<something>.app` that the program sits inside.
    /// Editors run their terminals from helper apps nested in their own bundle (`Code.app/.../Code Helper.app/...`), and it
    /// is the editor, not the helper, that the person sees. A folder that only has `.app` in its name (`My.app.backup`) is not
    /// an app, and a path that ends at the `.app` folder itself holds no program.
    static func outermostApp(in path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard let index = parts.firstIndex(where: { $0.count > ".app".count && $0.hasSuffix(".app") }), index < parts.count - 1 else { return nil }
        return "/" + parts[...index].joined(separator: "/")
    }
}
