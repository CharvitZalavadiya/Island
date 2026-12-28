import Darwin
import Foundation

/// Removes prompt files the voice assistant left behind, at launch.
///
/// A prompt file holds the person's spoken words until the shell line in iTerm reads and removes it, or `VoiceController` removes
/// it when that line never ran. Only a crash or a forced quit at the wrong moment leaves one; this removes such leftovers the
/// next time Island starts, so the words are not kept on disk.
///
/// IT TOUCHES NOTHING ELSE. The folder is opened without following a link (a prompt folder that is a link is left alone), and
/// must belong to this user. Only plain files directly inside it go, looked at without following links (a link, a folder, or
/// anything in a folder inside it stays), and every removal is relative to the opened folder, so nothing outside it can be
/// reached. A file younger than `staleAfter` stays: it may belong to a launch under way.
enum VoicePromptSweep {
    /// A prompt file older than this is a leftover (a launch takes it within `VoiceController.consumeTimeout`).
    static let staleAfter: TimeInterval = 60

    /// Removes the plain files in `directory` last changed more than `age` seconds before `now`; returns their names. A folder
    /// that is missing, is a link, is not a folder or is someone else's: nothing is removed.
    @discardableResult
    static func removeStale(in directory: URL, olderThan age: TimeInterval = staleAfter, now: Date = Date()) -> [String] {
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return [] }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == getuid(), let listing = fdopendir(folder) else {
            close(folder)
            return []
        }
        // `closedir` closes `folder` too; it stays open (and is used for every look and removal) until then.
        defer { closedir(listing) }

        var names: [[CChar]] = []
        while let entry = readdir(listing) {
            var raw = entry.pointee.d_name
            let name = withUnsafeBytes(of: &raw) { bytes in
                Array(bytes.prefix(Int(entry.pointee.d_namlen)).map { CChar(bitPattern: $0) }) + [0]
            }
            if name == [46, 0] || name == [46, 46, 0] { continue }          // "." and ".."
            names.append(name)
        }

        let cutoff = now.timeIntervalSince1970 - age
        var removed: [String] = []
        for name in names {
            var file = stat()
            guard fstatat(folder, name, &file, AT_SYMLINK_NOFOLLOW) == 0, file.st_mode & S_IFMT == S_IFREG,
                  file.st_uid == getuid() else { continue }
            let modified = TimeInterval(file.st_mtimespec.tv_sec) + TimeInterval(file.st_mtimespec.tv_nsec) / 1_000_000_000
            guard modified < cutoff, unlinkat(folder, name, 0) == 0 else { continue }
            removed.append(String(decoding: name.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        return removed
    }
}
