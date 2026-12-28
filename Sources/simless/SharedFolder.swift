// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import Foundation

/// Fork: a folder that a sandboxed host or test runner can write. They can put a link to any file of the user
/// there, so simless holds the folder itself open and follows no link, neither on the way to it nor in it.
final class SharedFolder {
    private let fd: Int32

    /// `root` is out of the sandbox's reach; no part of `sub`, below it, may be a link.
    init(_ root: String, _ sub: String) throws {
        let base = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        defer { if base >= 0 { close(base) } }
        let inside = !sub.hasPrefix("/") && !sub.split(separator: "/").contains("..")
        fd = base >= 0 && inside ? openat(base, sub, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY) : -1
        guard fd >= 0 else { throw SimlessError("can't use \(root)/\(sub): it isn't a folder, or a link leads there") }
    }
    deinit { if fd >= 0 { close(fd) } }

    func names() -> [String] {
        let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0, let dir = fdopendir(copy) else { return [] }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            names.append(withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) } })
        }
        return names.filter { $0 != "." && $0 != ".." }
    }

    /// The text of a plain file of at most `limit` bytes; nil for anything else, such as a link or a pipe.
    func read(_ name: String, limit: Int) -> String? {
        guard !name.contains("/") else { return nil }
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else { return nil }
        return (try? handle.read(upToCount: limit)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    func remove(_ name: String) { if !name.contains("/") { unlinkat(fd, name, 0) } }

    /// Writes the whole file in one step, in place of whatever has the name.
    func write(_ name: String, _ data: Data) throws {
        let tmp = ".\(UUID().uuidString)"
        let file = openat(fd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard file >= 0 else { throw SimlessError("could not write \(name): \(String(cString: strerror(errno)))") }
        do {
            try FileHandle(fileDescriptor: file, closeOnDealloc: true).write(contentsOf: data)
            guard !name.contains("/"), renameat(fd, tmp, fd, name) == 0 else { throw SimlessError("could not write \(name)") }
        } catch { unlinkat(fd, tmp, 0); throw error }
    }

    /// Puts a copy of simless's own file `path` here (an APFS clone when it can be one).
    func place(_ path: String, as name: String) throws {
        remove(name)
        let source = open(path, O_RDONLY | O_CLOEXEC)
        guard source >= 0, !name.contains("/") else { throw SimlessError("could not read \(path)") }
        defer { close(source) }
        if fclonefileat(source, fd, name, 0) == 0 { return }
        try write(name, Data(contentsOf: URL(fileURLWithPath: path)))
    }
}
