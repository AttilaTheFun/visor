import Foundation

/// What a file, or a folder and all in it, takes of a volume.
enum FolderSize {
    private struct FileID: Hashable {
        var device: Int64
        var file: UInt64
    }

    /// Its allocated blocks, in bytes: a sparse disk's holes don't count, a
    /// file with several names counts once, links aren't followed and nothing
    /// on another volume than `volume` counts. What can't be read is left out.
    static func allocated(_ url: URL, on volume: URL) -> Int {
        var home = stat(), top = stat()
        guard stat(volume.path, &home) == 0, lstat(url.path, &top) == 0, top.st_dev == home.st_dev else { return 0 }
        var bytes = Int(top.st_blocks) * 512, seen = Set<FileID>()
        // The folders still to be read.
        var folders = top.st_mode & S_IFMT == S_IFDIR ? [url.path] : []
        while let folder = folders.popLast() {
            guard let open = opendir(folder) else { continue }
            defer { closedir(open) }
            while let entry = readdir(open) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } }
                guard name != ".", name != ".." else { continue }
                let path = folder + "/" + name
                var said = stat()
                guard lstat(path, &said) == 0, said.st_dev == home.st_dev else { continue }
                let kind = said.st_mode & S_IFMT
                if kind == S_IFREG, said.st_nlink > 1,
                   !seen.insert(FileID(device: Int64(said.st_dev), file: UInt64(said.st_ino))).inserted { continue }
                bytes += Int(said.st_blocks) * 512
                if kind == S_IFDIR { folders.append(path) }
            }
        }
        return bytes
    }
}
