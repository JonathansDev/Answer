import CryptoKit
import Darwin
import Foundation

/// A step on the disk that a test can make fail.
enum FileStep: CaseIterable, Sendable {
    case openForReading, read
    case lookUp, create, write, copyMetadata, setDates, flushFile, close, lookAgain, swap, swapBack, flushFolder
    /// A number here makes the volume answer that it cannot exchange two files or refuse a taken name.
    case askToSwap
}

/// Reading and atomic replacing. Every call into the C library about files is here.
struct DiskFiles: Sendable {
    /// Asked before each step, with the path the step is about. A number is the error the step then fails with.
    private let inject: @Sendable (FileStep, String) -> Int32?

    private let byteLimit: Int
    private static let chunk = 1 << 20

    init(byteLimit: Int = 512 << 20, inject: @escaping @Sendable (FileStep, String) -> Int32? = { _, _ in nil }) {
        self.byteLimit = byteLimit
        self.inject = inject
    }

    static func failure(_ number: Int32) -> FileFailure {
        switch number {
        case ENOENT, ENOTDIR: .notFound
        case EACCES, EPERM, EROFS: .notPermitted
        case EISDIR, ELOOP: .notAFile
        case ENOSPC, EDQUOT: .diskFull
        default: .system(number)
        }
    }

    // MARK: Paths

    /// The path with every symbolic link followed. With `allowsMissing`, a file that is not there yet is named
    /// in its resolved folder.
    func resolve(_ path: String, allowsMissing: Bool = false) throws(FileFailure) -> String {
        if let resolved = realPath(path) { return resolved }
        let number = errno
        var info = stat()
        if unsafe lstat(path, &info) == 0 {
            // It is there but leads nowhere.
            if info.st_mode & S_IFMT == S_IFLNK { throw .notAFile }
            throw Self.failure(number)
        }
        guard number == ENOENT, allowsMissing, !path.hasSuffix("/") else { throw Self.failure(number) }
        let url = URL(filePath: path)
        guard let folder = realPath(url.deletingLastPathComponent().path(percentEncoded: false)) else {
            throw Self.failure(errno)
        }
        return URL(filePath: folder, directoryHint: .isDirectory)
            .appending(path: url.lastPathComponent, directoryHint: .notDirectory)
            .path(percentEncoded: false)
    }

    private func realPath(_ path: String) -> String? {
        guard let pointer = unsafe realpath(path, nil) else { return nil }
        defer { unsafe free(pointer) }
        return unsafe String(cString: pointer)
    }

    // MARK: Reading

    /// The whole file and its stamp. A file written to while being read is read again, and refused if it keeps
    /// changing: half a file must never be taken for all of it. `limit` replaces the limit of opening, for a save
    /// that looks at what it is about to replace.
    func read(_ path: String, limit: Int? = nil) throws(FileFailure) -> (bytes: Data, stamp: FileStamp) {
        try check(.openForReading, path)
        // Not blocking, so that a pipe is refused and not waited for.
        let descriptor = unsafe open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.failure(errno) }
        defer { _ = Darwin.close(descriptor) }
        var attempts = 0
        while true {
            let before = try status(of: descriptor)
            guard before.st_mode & S_IFMT == S_IFREG else { throw .notAFile }
            guard before.st_size <= limit ?? byteLimit else { throw .tooLarge(Int64(before.st_size)) }
            guard lseek(descriptor, 0, SEEK_SET) == 0 else { throw Self.failure(errno) }
            var bytes = Data()
            var buffer = [UInt8](repeating: 0, count: Self.chunk)
            // Bounded, so that a file growing without end does not keep the call for ever.
            while bytes.count <= Int(before.st_size) {
                try check(.read, path)
                let count = unsafe Darwin.read(descriptor, &buffer, Self.chunk)
                if count == 0 { break }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw Self.failure(errno)
                }
                bytes.append(contentsOf: buffer[0..<count])
            }
            let stamp = Self.stamp(before)
            attempts += 1
            if try Self.stamp(status(of: descriptor)) == stamp && bytes.count == Int(stamp.size) {
                return (bytes, Self.with(Self.digest(of: bytes), stamp))
            }
            if attempts == 5 { throw .beingWritten }
        }
    }

    private static func digest(of bytes: Data) -> [UInt8] { Array(SHA256.hash(data: bytes)) }

    private static func with(_ digest: [UInt8], _ stamp: FileStamp) -> FileStamp {
        FileStamp(size: stamp.size, modified: stamp.modified, fileNumber: stamp.fileNumber, digest: digest)
    }

    /// Whether the file is the one expected, by its content too. A file that cannot be read is not.
    private func holds(_ path: String, _ expected: FileStamp) -> Bool {
        // A file of another size is not the one, however large.
        guard let found = try? read(path, limit: Int(expected.size)).stamp, found == expected else { return false }
        return expected.digest.isEmpty || found.digest == expected.digest
    }

    /// With the stamp of what is there now, so that the app can save over it when the person says so.
    private func changed(_ path: String, _ stamp: FileStamp) -> FileFailure {
        .changedOnDisk((try? read(path, limit: max(byteLimit, Int(stamp.size))).stamp) ?? stamp)
    }

    // MARK: Replacing

    /// `encoding` is a coder's name.
    func replace(
        _ path: String, with bytes: Data, encoding: String, expecting: FileStamp?
    ) throws(FileFailure) -> FileStamp {
        try check(.lookUp, path)
        let old = try look(at: path)
        try compare(old, at: path, with: expecting)
        if let old {
            let locks = UInt32(UF_IMMUTABLE) | UInt32(UF_APPEND) | UInt32(SF_IMMUTABLE) | UInt32(SF_APPEND)
            guard old.st_flags & locks == 0 else { throw .notPermitted }
            // Renaming would get round a file made read-only.
            guard unsafe access(path, W_OK) == 0 else { throw Self.failure(errno) }
        }

        let parent = URL(filePath: path).deletingLastPathComponent()
        // A new file is made where it will stand, so that it gets the access rules the folder hands down.
        let place = old == nil ? (folder: parent.path(percentEncoded: false), isOwn: false) : temporaryPlace(for: parent)
        let temporary = URL(filePath: place.folder, directoryHint: .isDirectory)
            .appending(path: ".fugue-save-\(UUID().uuidString)", directoryHint: .notDirectory)
            .path(percentEncoded: false)
        // Set when the temporary name holds somebody's text that is nowhere else.
        var keepsTemporary = false
        defer {
            if !keepsTemporary { _ = unsafe unlink(temporary) }
            if place.isOwn { _ = unsafe rmdir(place.folder) }
        }

        let stamp = try writeTemporary(
            temporary, bytes: bytes, encoding: encoding, original: old == nil ? nil : path, parent: parent)

        try check(.lookAgain, path)
        try compare(look(at: path), at: path, with: expecting)
        // Size and time can hide a change, so the content is compared before anything is exchanged.
        if let expecting, !holds(path, expecting) { throw changed(path, expecting) }
        try check(.swap, path)
        if let expecting {
            try exchange(temporary, path, mine: stamp, expecting: expecting, keepsTemporary: &keepsTemporary)
        } else {
            try moveToNewName(temporary, path)
        }
        flushFolder(parent.path(percentEncoded: false))
        return stamp
    }

    private func compare(_ found: stat?, at path: String, with expected: FileStamp?) throws(FileFailure) {
        guard let found else {
            if expected != nil { throw .notFound }
            return
        }
        guard found.st_mode & S_IFMT == S_IFREG || found.st_mode & S_IFMT == S_IFLNK else { throw .notAFile }
        if Self.stamp(found) != expected { throw changed(path, Self.stamp(found)) }
    }

    /// A folder for the temporary file on the target's volume. The system's own place for such files is used
    /// when there is one, so that a loss of power leaves nothing beside the person's file.
    private func temporaryPlace(for parent: URL) -> (folder: String, isOwn: Bool) {
        let beside = parent.path(percentEncoded: false)
        guard
            let made = try? FileManager.default.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: parent, create: true)
        else { return (beside, false) }
        let folder = made.path(percentEncoded: false)
        var there = stat()
        var here = stat()
        guard unsafe stat(folder, &there) == 0, unsafe stat(beside, &here) == 0, there.st_dev == here.st_dev else {
            _ = unsafe rmdir(folder)
            return (beside, false)
        }
        return (folder, true)
    }

    /// Make the new file under its temporary name, complete and on the disk. Gives its stamp.
    private func writeTemporary(
        _ temporary: String, bytes: Data, encoding: String, original: String?, parent: URL
    ) throws(FileFailure) -> FileStamp {
        // A new file gets the permissions this process gives new files, found by making an empty one.
        var newMode: mode_t = 0o600
        if original == nil {
            try check(.create, temporary)
            let probe = unsafe open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o666))
            guard probe >= 0 else { throw Self.failure(errno) }
            defer {
                _ = Darwin.close(probe)
                _ = unsafe unlink(temporary)
            }
            newMode = try status(of: probe).st_mode & 0o777
        }

        try check(.create, temporary)
        let descriptor = unsafe open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else { throw Self.failure(errno) }
        var isOpen = true
        defer { if isOpen { _ = Darwin.close(descriptor) } }

        var written = 0
        while written < bytes.count {
            try check(.write, temporary)
            let start = bytes.startIndex + written
            let piece = [UInt8](bytes[start..<min(start + Self.chunk, bytes.endIndex)])
            let count = unsafe Darwin.write(descriptor, piece, piece.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw Self.failure(errno)
            }
            if count == 0 { throw .system(EIO) }
            written += count
        }

        if let original {
            try copyMetadata(from: original, to: descriptor, path: temporary, encoding: encoding)
        } else {
            var folder = stat()
            // The folder's group, as for a file made in it. Not being allowed to is not a failure.
            if unsafe stat(parent.path(percentEncoded: false), &folder) == 0 {
                _ = fchown(descriptor, uid_t.max, folder.st_gid)
            }
            guard fchmod(descriptor, newMode) == 0 else { throw Self.failure(errno) }
        }

        try check(.flushFile, temporary)
        try flush(descriptor)
        try check(.close, temporary)
        isOpen = false
        guard Darwin.close(descriptor) == 0 else { throw Self.failure(errno) }

        guard let info = try look(at: temporary) else { throw .notFound }
        return Self.with(Self.digest(of: bytes), Self.stamp(info))
    }

    /// Permissions, owner, flags, extended attributes (tags among them) and access list; the creation date;
    /// the modification date of now.
    private func copyMetadata(
        from original: String, to descriptor: Int32, path: String, encoding: String
    ) throws(FileFailure) {
        try check(.copyMetadata, path)
        let source = unsafe open(original, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard source >= 0 else { throw Self.failure(errno) }
        defer { _ = Darwin.close(source) }
        let what = copyfile_flags_t(COPYFILE_ACL | COPYFILE_STAT | COPYFILE_XATTR)
        guard fcopyfile(source, descriptor, nil, what) == 0 else { throw Self.failure(errno) }
        try copyAccessList(from: source, to: descriptor)
        try keepGroup(of: source, on: descriptor)
        try dropEncodingNote(on: descriptor, unlessFor: encoding)

        try check(.setDates, path)
        // Access date left alone, modification date now.
        let times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), timespec(tv_sec: 0, tv_nsec: Int(UTIME_NOW))]
        guard unsafe futimens(descriptor, times) == 0 else { throw Self.failure(errno) }
        var created = try status(of: source).st_birthtimespec
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        if unsafe fsetattrlist(descriptor, &list, &created, MemoryLayout<timespec>.size, 0) != 0 {
            // A volume without creation dates has none to keep.
            guard errno == ENOTSUP || errno == EINVAL else { throw Self.failure(errno) }
        }
    }

    /// The access list whole. `fcopyfile` is thought to leave out the entries a folder handed down.
    private func copyAccessList(from source: Int32, to descriptor: Int32) throws(FileFailure) {
        // No list answers nil; an empty one then takes away what the temporary folder may have handed down.
        guard let list = unsafe acl_get_fd_np(source, ACL_TYPE_EXTENDED) ?? acl_init(0) else { return }
        defer { _ = unsafe acl_free(UnsafeMutableRawPointer(list)) }
        guard unsafe acl_set_fd_np(descriptor, list, ACL_TYPE_EXTENDED) != 0 else { return }
        // A volume without access lists has none to keep.
        guard errno == ENOTSUP || errno == EINVAL else { throw Self.failure(errno) }
    }

    /// Where the file cannot have its group back, the group it got instead must not read what it could not before.
    private func keepGroup(of source: Int32, on descriptor: Int32) throws(FileFailure) {
        let old = try status(of: source)
        if try status(of: descriptor).st_gid == old.st_gid { return }
        if fchown(descriptor, uid_t.max, old.st_gid) == 0 {
            // Changing the group may have taken mode bits away.
            guard fchmod(descriptor, old.st_mode & 0o7777) == 0 else { throw Self.failure(errno) }
            return
        }
        guard fchmod(descriptor, old.st_mode & 0o7707) == 0 else { throw Self.failure(errno) }
    }

    /// TextEdit and others note a file's encoding beside it and believe the note, so one that has become wrong goes.
    private func dropEncodingNote(on descriptor: Int32, unlessFor encoding: String) throws(FileFailure) {
        let key = "com.apple.TextEncoding"
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = unsafe fgetxattr(descriptor, key, &buffer, buffer.count, 0, 0)
        if count < 0, errno == ENOATTR || errno == ENOTSUP { return }
        // Such as `big5;2563`: a name, then a number. One too long to read is not one of ours.
        let note = String(decoding: buffer[..<max(0, count)].prefix { $0 != 0x3B }, as: UTF8.self).lowercased()
        let name = encoding.lowercased()
        if note == name || (note == "utf-16" && name.hasPrefix("utf-16")) || (note == "cp950" && name == "big5") { return }
        guard unsafe fremovexattr(descriptor, key, 0) == 0 || errno == ENOATTR else { throw Self.failure(errno) }
    }

    /// Put the temporary file in the old one's place in one step, and see that what left was the file that was
    /// expected: a write between the last look and the swap is put back. `mine` is the temporary file's stamp.
    private func exchange(
        _ temporary: String, _ path: String, mine: FileStamp, expecting: FileStamp, keepsTemporary: inout Bool
    ) throws(FileFailure) {
        let refusal = inject(.askToSwap, path)
        if refusal == nil, unsafe renamex_np(temporary, path, UInt32(RENAME_SWAP)) == 0 {
            if holds(temporary, expecting) { return }
            keepsTemporary = true
            guard inject(.swapBack, path) == nil, unsafe renamex_np(temporary, path, UInt32(RENAME_SWAP)) == 0 else {
                throw .otherVersionKept(keepVisibly(temporary, beside: path), isSaved: true)
            }
            // Normally the new text is back under the temporary name; else somebody wrote once more, over it.
            guard holds(temporary, mine) else {
                throw .otherVersionKept(keepVisibly(temporary, beside: path), isSaved: false)
            }
            keepsTemporary = false
            throw changed(path, expecting)
        }
        let number = refusal ?? errno
        guard number == ENOTSUP || number == EINVAL else { throw Self.failure(number) }
        // The volume cannot swap. Renaming over the old file is atomic too, but a write between this look and the
        // renaming is lost.
        guard holds(path, expecting) else { throw changed(path, expecting) }
        guard unsafe rename(temporary, path) == 0 else { throw Self.failure(errno) }
    }

    /// Give a file that is nowhere else a name the person can see, next to theirs. Where that fails it stays.
    private func keepVisibly(_ temporary: String, beside path: String) -> URL {
        let original = URL(filePath: path)
        let ending = original.pathExtension.isEmpty ? "" : ".\(original.pathExtension)"
        let name = original.deletingPathExtension().lastPathComponent
        for number in 1...100 {
            let mark = number == 1 ? "other version" : "other version \(number)"
            let suffix = " (\(mark))\(ending)"
            // The person's name may already be as long as a name can be.
            var short = name
            while !short.isEmpty, short.utf8.count + suffix.utf8.count > Int(NAME_MAX) { short.removeLast() }
            let kept = original.deletingLastPathComponent().appending(path: short + suffix, directoryHint: .notDirectory)
            if unsafe renamex_np(temporary, kept.path(percentEncoded: false), UInt32(RENAME_EXCL)) == 0 { return kept }
            if errno != EEXIST { break }
        }
        return URL(filePath: temporary)
    }

    private func moveToNewName(_ temporary: String, _ path: String) throws(FileFailure) {
        let refusal = inject(.askToSwap, path)
        if refusal == nil, unsafe renamex_np(temporary, path, UInt32(RENAME_EXCL)) == 0 { return }
        var number = refusal ?? errno
        if number == ENOTSUP || number == EINVAL {
            // The volume cannot refuse an existing name itself.
            try compare(look(at: path), at: path, with: nil)
            if unsafe rename(temporary, path) == 0 { return }
            number = errno
        }
        if number == EEXIST { try compare(look(at: path), at: path, with: nil) }
        throw Self.failure(number)
    }

    /// The new file is in place by now, so a failure here is not one of saving: saying so would make the caller
    /// believe the old file is still there.
    private func flushFolder(_ folder: String) {
        guard inject(.flushFolder, folder) == nil else { return }
        let descriptor = unsafe open(folder, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { _ = Darwin.close(descriptor) }
        try? flush(descriptor)
    }

    // MARK: Small steps

    private func check(_ step: FileStep, _ path: String) throws(FileFailure) {
        if let number = inject(step, path) { throw Self.failure(number) }
    }

    /// To the permanent store, not only to the drive's cache; `fsync` where the volume has nothing better.
    private func flush(_ descriptor: Int32) throws(FileFailure) {
        if fcntl(descriptor, F_FULLFSYNC) != -1 { return }
        let number = errno
        guard [ENOTSUP, EOPNOTSUPP, ENOTTY, EINVAL, ENOSYS].contains(number) else { throw Self.failure(number) }
        guard fsync(descriptor) == 0 else { throw Self.failure(errno) }
    }

    private func status(of descriptor: Int32) throws(FileFailure) -> stat {
        var info = stat()
        guard unsafe fstat(descriptor, &info) == 0 else { throw Self.failure(errno) }
        return info
    }

    /// Nil when nothing has this name.
    private func look(at path: String) throws(FileFailure) -> stat? {
        var info = stat()
        if unsafe lstat(path, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw Self.failure(errno)
    }

    private static func stamp(_ info: stat) -> FileStamp {
        // A server may report a time that does not fit; what is left of it still tells states apart.
        let seconds = Int64(info.st_mtimespec.tv_sec).multipliedReportingOverflow(by: 1_000_000_000).partialValue
        return FileStamp(
            size: Int64(info.st_size), modified: seconds &+ Int64(info.st_mtimespec.tv_nsec),
            fileNumber: UInt64(info.st_ino))
    }
}
