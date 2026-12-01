import Foundation

/// Where the `island-hook` helper is, the program Claude Code's hooks run. Connect writes this path into Claude Code's
/// settings, so it must be the copy that sits with this Island.
enum AgentHelperLocator {
    static let helperName = "island-hook"

    /// Inside the app (`Island.app/Contents/MacOS/island-hook`), else beside the running binary (`swift run` builds both into
    /// the same folder), else nil: then Agents cannot be connected. Only a file that can run counts.
    static func helperPath(bundle: Bundle = .main, executableDirectory: URL) -> String? {
        let candidates = [
            bundle.bundleURL.appendingPathComponent("Contents", isDirectory: true).appendingPathComponent("MacOS", isDirectory: true)
                .appendingPathComponent(helperName, isDirectory: false),
            executableDirectory.appendingPathComponent(helperName, isDirectory: false),
        ]
        return candidates.first(where: isExecutableFile)?.path
    }

    private static func isExecutableFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: url.path)
    }
}
