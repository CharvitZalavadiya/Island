import Foundation

/// What went wrong building a launch plan.
public enum ClaudeLaunchPlanError: Error, Equatable, Sendable {
    /// The file name is empty, is `.`/`..` or contains a slash, so it could point outside the prompt directory.
    case invalidFileName
    /// A path or the command contains a control character (newline, carriage return, tab, NUL, DEL, ...), which would break
    /// the one-line command or be typed into the terminal as a key press.
    case unsafeCharacter
    /// `claudeCommand` is empty or only whitespace; the prompt variable would otherwise become the command word.
    case emptyClaudeCommand
    /// `promptDirectory` exists but is a symlink, is not a directory, or belongs to another user.
    case unsafePromptDirectory
    /// The prompt file could not be written; `errno` says why.
    case cannotWritePromptFile(errno: Int32)
}

/// The one shell line a visible terminal runs to start `claude` with the spoken words as its first prompt.
///
/// The spoken text is untrusted (quotes, backticks, `$(...)`, `;`, newlines, anything), so it is never joined into a shell
/// string. It goes into a private temporary file and the command reads it back with `"$(...)"` inside double quotes, where
/// the shell does no further splitting or expansion of the result, so `claude` receives it byte for byte. Only paths this
/// code controls are placed in the command, each single-quoted with `'` written as `'\''`.
///
/// The line is typed into the person's own interactive shell, which has loaded their rc files, so aliases and functions
/// for `cat`, `rm` and `cd` may exist (`alias rm=trash`, zoxide's `--cmd cd`, a colouring `cat`). The line therefore uses
/// `command cat`, `command rm` (skip aliases and functions, still run the real programs) and `builtin cd` (the shell's own
/// `cd`; in zsh `command cd` would pick the external `/usr/bin/cd`, which succeeds and changes nothing). `claudeCommand` is
/// left unwrapped so a person's own `claude` alias still applies. The variable is named `__island_p` so a user's own `p` is
/// never overwritten, and it is unset afterwards so the spoken text does not linger in the shell.
///
/// THE FILE GOES ONLY WHEN `claude` IS ABOUT TO RUN. Island counts "Claude started" and "prompt sent" from the file
/// disappearing (`VoiceController`), so the line takes the file only when nothing stands between it and `claude`: first
/// `command -v` checks that the shell finds `claude` (the person's own alias or function counts), then `builtin cd` goes to the
/// folder, and only if both worked is the file read, removed and handed to `claude`. When `claude` is not on that shell's PATH,
/// or the folder cannot be entered, the line stops there (`&&`), runs nothing else and leaves the file; the controller then
/// reports the failure after its wait and removes the file itself. A failed `cd` never runs `claude` in the wrong folder.
///
///     command -v claude >/dev/null 2>&1 && builtin cd '<folder>' && { __island_p=$(command cat '<file>'); command rm -f '<file>'; claude "$__island_p"; }; unset __island_p
///
/// The braces are a plain command group, the same in sh, bash and zsh.
public struct ClaudeLaunchPlan: Equatable, Sendable {
    public let promptFile: URL
    /// One line for a shell: checks that `claude` can be found, goes to the folder, then reads the prompt file, removes it and runs
    /// `claude` with the prompt as its argument.
    public let shellCommand: String

    /// Writes the prompt file and builds the command.
    ///
    /// - Parameters:
    ///   - prompt: the spoken text. Trailing newlines are trimmed and NUL characters (which a shell cannot hold) are
    ///     dropped. One space is put in front when the text starts with `-` (so `claude` cannot read it as an option) or is a
    ///     single word (so a prompt that is exactly a subcommand name such as `update`, `doctor`, `mcp` or `config` cannot
    ///     run that subcommand). `claude --help` shows `claude [options] [command] [prompt]`; whether `--` ends options is
    ///     unverified, so the space is the guard. An empty prompt stays empty.
    ///   - folder: where to start `claude`; nil leaves out the `cd`.
    ///   - claudeCommand: the command to run; must not be blank. It comes from configuration, not speech, and is placed in
    ///     the line as written; its first word is what `command -v` looks for.
    ///   - promptDirectory: created with mode 0700 if missing. If it exists it must be a real directory (not a symlink)
    ///     owned by the current user, and is set to 0700. The file inside is created with mode 0600 and never overwrites an
    ///     existing file.
    ///   - fileName: a single path component; defaults to a fresh UUID.
    public static func make(prompt: String, folder: URL?, claudeCommand: String = "claude",
                            promptDirectory: URL, fileName: String = UUID().uuidString) throws -> ClaudeLaunchPlan {
        guard !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") else {
            throw ClaudeLaunchPlanError.invalidFileName
        }
        guard !claudeCommand.unicodeScalars.allSatisfy({ $0.properties.isWhitespace }) else {
            throw ClaudeLaunchPlanError.emptyClaudeCommand
        }
        let file = promptDirectory.appendingPathComponent(fileName, isDirectory: false)
        var line = [file.path, claudeCommand]
        if let folder { line.append(folder.path) }
        guard line.allSatisfy({ !$0.unicodeScalars.contains(where: isControl) }) else {
            throw ClaudeLaunchPlanError.unsafeCharacter
        }

        try preparePrivateDirectory(promptDirectory)
        try writePrivately(text: promptText(from: prompt), to: file)

        let quotedFile = shellQuoted(file.path)
        // The program's name as written (configuration, not speech): `claude`, or the first word of a custom command.
        let program = claudeCommand.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? claudeCommand
        var command = "command -v \(program) >/dev/null 2>&1 && "
        if let folder { command += "builtin cd \(shellQuoted(folder.path)) && " }
        command += "{ __island_p=$(command cat \(quotedFile)); command rm -f \(quotedFile); "
        command += "\(claudeCommand) \"$__island_p\"; }; unset __island_p"
        return ClaudeLaunchPlan(promptFile: file, shellCommand: command)
    }

    /// Any C0 control character (including NUL, tab, CR, LF) or DEL. Checked on unicode scalars because Swift treats
    /// "\r\n" as one Character.
    private static func isControl(_ scalar: Unicode.Scalar) -> Bool { scalar.value < 0x20 || scalar.value == 0x7F }

    /// The text as written to the file: no NULs, no trailing newlines, and never something `claude` could take for an
    /// option or a subcommand.
    private static func promptText(from prompt: String) -> String {
        var scalars = Array(prompt.unicodeScalars.filter { $0.value != 0 })
        while let last = scalars.last, last == "\n" || last == "\r" { scalars.removeLast() }
        var text = String(String.UnicodeScalarView(scalars))
        let startsWithDash = scalars.first == "-"
        let isSingleWord = !scalars.isEmpty && !scalars.contains(where: { $0.properties.isWhitespace })
        if startsWithDash || isSingleWord { text = " " + text }
        return text
    }

    /// `'...'` with every `'` inside written as `'\''`, which is safe in sh and zsh.
    private static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Creates the directory with 0700 if missing; otherwise requires a real directory owned by us and tightens it to 0700.
    private static func preparePrivateDirectory(_ directory: URL) throws {
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard lstat(directory.path, &info) == 0 else { throw ClaudeLaunchPlanError.cannotWritePromptFile(errno: errno) }
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw ClaudeLaunchPlanError.unsafePromptDirectory
        }
        guard chmod(directory.path, 0o700) == 0 else { throw ClaudeLaunchPlanError.cannotWritePromptFile(errno: errno) }
    }

    private static func writePrivately(text: String, to file: URL) throws {
        // O_EXCL: never reuse or follow something already at that name; 0600 from the first byte.
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw ClaudeLaunchPlanError.cannotWritePromptFile(errno: errno) }
        var failure: Int32?
        let bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            if written < 0 {
                if errno == EINTR { continue }
                failure = errno  // read before anything else can change it
                break
            }
            offset += written
        }
        if failure == nil, close(descriptor) != 0 { failure = errno } else if failure != nil { close(descriptor) }
        if let failure {
            unlink(file.path)
            throw ClaudeLaunchPlanError.cannotWritePromptFile(errno: failure)
        }
    }
}
