import Foundation

public enum FileFailure: Error, Hashable, Sendable {
    case notFound
    case notPermitted
    /// A folder, a device, a link that leads nowhere or round in a circle.
    case notAFile
    case diskFull
    /// Another program keeps writing the file, so no whole state of it could be read. Trying again may work.
    case beingWritten
    /// Larger than the limit; the size in bytes.
    case tooLarge(Int64)
    case unknownEncoding(String)
    case undecodable(DecodingFailure)
    case unencodable(EncodingFailure)
    /// The file on disk is not the one that was read: `FileStamp`s differ. Nothing was written.
    case changedOnDisk(FileStamp)
    /// Another program wrote in the very moment of saving, and a version of its text stands at this URL, which the
    /// app has to show. `isSaved` tells whether the file itself holds the new text.
    case otherVersionKept(URL, isSaved: Bool)
    /// Anything else, with the system's error number.
    case system(Int32)
}

/// Tells one state of a file on disk from another. One that comes from opening or saving also remembers a digest of
/// the bytes, so that a save sees a change that left size and time alone. The digest is no part of `==`.
public struct FileStamp: Hashable, Sendable {
    public let size: Int64
    /// Nanoseconds since 1970.
    public let modified: Int64
    /// The file's number on its volume. It changes with each atomic save.
    public let fileNumber: UInt64
    /// SHA-256 of the content, empty when it is not known.
    let digest: [UInt8]

    public init(size: Int64, modified: Int64, fileNumber: UInt64) {
        self.init(size: size, modified: modified, fileNumber: fileNumber, digest: [])
    }

    init(size: Int64, modified: Int64, fileNumber: UInt64, digest: [UInt8]) {
        self.size = size
        self.modified = modified
        self.fileNumber = fileNumber
        self.digest = digest
    }

    public static func == (left: FileStamp, right: FileStamp) -> Bool {
        left.size == right.size && left.modified == right.modified && left.fileNumber == right.fileNumber
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(size)
        hasher.combine(modified)
        hasher.combine(fileNumber)
    }
}

public struct OpenedFile: Hashable, Sendable {
    /// Line endings exactly as in the file.
    public let text: String
    public let encoding: FileEncoding
    public let stamp: FileStamp
    /// Where the file is once every symbolic link is followed. An app that shows another place than this one says so.
    public let location: URL

    public init(text: String, encoding: FileEncoding, stamp: FileStamp, location: URL) {
        self.text = text
        self.encoding = encoding
        self.stamp = stamp
        self.location = location
    }
}

/// Reads and writes text files. Every call works off the main actor.
public struct TextFiles: Sendable {
    private let coders: FileCoders
    private let disk: DiskFiles

    /// A file of more than `byteLimit` bytes is refused before it is read.
    public init(coders: FileCoders = .standard, byteLimit: Int = 512 << 20) {
        self.coders = coders
        self.disk = DiskFiles(byteLimit: byteLimit)
    }

    /// For tests: `inject` is asked before each step on the disk and may make it fail.
    init(coders: FileCoders = .standard, inject: @escaping @Sendable (FileStep, String) -> Int32?) {
        self.coders = coders
        self.disk = DiskFiles(inject: inject)
    }

    /// `encoding` is a coder's name, nil to find out. The stamp belongs to the bytes that were read. A file
    /// that is written to all the time is `beingWritten`, never half a file.
    @concurrent
    public func open(_ url: URL, encoding: String? = nil) async throws(FileFailure) -> OpenedFile {
        if let encoding, coders.coder(named: encoding) == nil { throw .unknownEncoding(encoding) }
        guard url.isFileURL else { throw .notAFile }
        let path = try disk.resolve(url.path(percentEncoded: false))
        var coordinationError: NSError?
        var outcome: Result<(bytes: Data, stamp: FileStamp, location: URL), FileFailure>?
        unsafe NSFileCoordinator().coordinate(
            readingItemAt: URL(filePath: path), options: [], error: &coordinationError
        ) { granted in
            outcome = Result { () throws(FileFailure) -> (bytes: Data, stamp: FileStamp, location: URL) in
                let found = try disk.resolve(granted.path(percentEncoded: false))
                let read = try disk.read(found)
                return (read.bytes, read.stamp, URL(filePath: found))
            }
        }
        guard let outcome else { throw Self.failure(of: coordinationError) }
        let read = try outcome.get()
        if let encoding {
            let decoded = try coders.decode(read.bytes, as: encoding)
            return OpenedFile(text: decoded.text, encoding: decoded.encoding, stamp: read.stamp, location: read.location)
        }
        guard let decoded = coders.decode(read.bytes) else {
            throw .undecodable(coders.failure(reading: read.bytes))
        }
        return OpenedFile(text: decoded.text, encoding: decoded.encoding, stamp: read.stamp, location: read.location)
    }

    /// Replace the file's content in one step, or make the file when `replacing` is nil. A loss of power or a
    /// failure at any point leaves either the whole old file or the whole new one; only a loss of power or the
    /// end of the app can leave a hidden copy behind. Keeps permissions, the owner where allowed, tags, extended
    /// attributes, access lists and the creation date, but not a note of another encoding. A symbolic link stays a
    /// link and the file it leads to is replaced. `replacing` is the stamp from opening or the last save; when the
    /// file on disk has another, `changedOnDisk` is thrown. Making a file where one exists throws it too.
    ///
    /// A file with several hard links: only the name given gets the new text; the other names keep the old one.
    @discardableResult
    @concurrent
    public func save(
        _ text: String, to url: URL, encoding: FileEncoding, replacing: FileStamp?
    ) async throws(FileFailure) -> FileStamp {
        // Encoding first: text the encoding cannot hold never comes near the disk.
        let bytes = try coders.encode(text, as: encoding)
        guard url.isFileURL else { throw .notAFile }
        let path = try disk.resolve(url.path(percentEncoded: false), allowsMissing: true)
        var coordinationError: NSError?
        var outcome: Result<FileStamp, FileFailure>?
        unsafe NSFileCoordinator().coordinate(
            writingItemAt: URL(filePath: path), options: .forReplacing, error: &coordinationError
        ) { granted in
            outcome = Result { () throws(FileFailure) -> FileStamp in
                let target = try disk.resolve(granted.path(percentEncoded: false), allowsMissing: true)
                return try disk.replace(target, with: bytes, encoding: encoding.name, expecting: replacing)
            }
        }
        guard let outcome else { throw Self.failure(of: coordinationError) }
        return try outcome.get()
    }

    private static func failure(of error: NSError?) -> FileFailure {
        guard let error else { return .system(EIO) }
        if error.domain == NSPOSIXErrorDomain { return DiskFiles.failure(Int32(error.code)) }
        if error.domain == NSCocoaErrorDomain {
            switch error.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return .notFound
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return .notPermitted
            case NSFileWriteOutOfSpaceError: return .diskFull
            default: break
            }
        }
        return .system(EIO)
    }
}
