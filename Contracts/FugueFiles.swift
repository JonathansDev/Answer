// What FugueFiles offers. Declarations only: the module must offer the same names with the behaviour the
// comments and the spec describe.

import Foundation

private func contractOnly() -> Never { fatalError("This is a contract, not the module.") }

// MARK: Encodings

/// How a file's bytes stood for its text, kept so that saving gives the same bytes back.
public struct FileEncoding: Hashable, Sendable {
    /// The `TextCoder.name` of the coder that read it.
    public var name: String
    /// Whether the file starts with a byte order mark.
    public var hasByteOrderMark: Bool

    public init(name: String, hasByteOrderMark: Bool = false) {
        self.name = name
        self.hasByteOrderMark = hasByteOrderMark
    }

    public static let utf8 = FileEncoding(name: "UTF-8")
}

/// Bytes that are not valid in the encoding. Nothing is guessed or replaced.
public struct DecodingFailure: Error, Hashable, Sendable {
    /// The first byte that could not be read.
    public let byteOffset: Int
    public init(byteOffset: Int) { self.byteOffset = byteOffset }
}

/// Characters the encoding cannot hold. Nothing was written.
public struct EncodingFailure: Error, Hashable, Sendable {
    /// In order, counted in characters (graphemes) of the text; touching ones are joined.
    public let characters: [Range<Int>]
    public init(characters: [Range<Int>]) { self.characters = characters }
}

/// One text encoding. An app may add its own. A coder handles no byte order mark: `FileCoders` does.
public protocol TextCoder: Sendable {
    /// Such as `Big5`. Unique in one `FileCoders`.
    var name: String { get }
    /// The mark a file in this encoding may start with; empty when it has none.
    var byteOrderMark: [UInt8] { get }
    func decode(_ bytes: Data) throws(DecodingFailure) -> String
    func encode(_ text: String) throws(EncodingFailure) -> Data
}

/// Strict UTF-8: overlong forms, surrogates and truncated sequences fail.
public struct UTF8Coder: TextCoder {
    public init() {}
    public var name: String { contractOnly() }
    public var byteOrderMark: [UInt8] { contractOnly() }
    public func decode(_ bytes: Data) throws(DecodingFailure) -> String { contractOnly() }
    public func encode(_ text: String) throws(EncodingFailure) -> Data { contractOnly() }
}

/// Strict UTF-16: an odd last byte and a lone surrogate fail. Named `UTF-16LE` and `UTF-16BE`.
public struct UTF16Coder: TextCoder {
    public init(bigEndian: Bool) {}
    public var name: String { contractOnly() }
    public var byteOrderMark: [UInt8] { contractOnly() }
    public func decode(_ bytes: Data) throws(DecodingFailure) -> String { contractOnly() }
    public func encode(_ text: String) throws(EncodingFailure) -> Data { contractOnly() }
}

/// Big5 as Taiwan's Windows writes it (code page 950). A code Windows leaves to the person is the private use
/// character Windows gives it, and is written back as it was. Never puts a stand-in for a character Big5 lacks.
public struct Big5Coder: TextCoder {
    public init() {}
    public var name: String { contractOnly() }
    public var byteOrderMark: [UInt8] { contractOnly() }
    public func decode(_ bytes: Data) throws(DecodingFailure) -> String { contractOnly() }
    public func encode(_ text: String) throws(EncodingFailure) -> Data { contractOnly() }
}

/// The encodings an app reads and writes, in the order they are tried.
public struct FileCoders: Sendable {
    public init(_ coders: [any TextCoder]) { contractOnly() }
    /// UTF-8, UTF-16LE, UTF-16BE, Big5.
    public static var standard: FileCoders { contractOnly() }

    /// The coder with this name, nil when there is none.
    public func coder(named name: String) -> (any TextCoder)? { contractOnly() }
    /// Read bytes whose encoding is not known: a byte order mark decides; without one, the first coder that
    /// reads every byte, but never UTF-16, which reads nearly anything. Nil when none does.
    public func decode(_ bytes: Data) -> (text: String, encoding: FileEncoding)? { contractOnly() }
    /// Read bytes in an encoding somebody chose. A mark at the start is taken off and noted.
    public func decode(_ bytes: Data, as name: String) throws(FileFailure) -> (text: String, encoding: FileEncoding) {
        contractOnly()
    }
    public func encode(_ text: String, as encoding: FileEncoding) throws(FileFailure) -> Data { contractOnly() }
}

// MARK: Files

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

    public init(size: Int64, modified: Int64, fileNumber: UInt64) {
        self.size = size
        self.modified = modified
        self.fileNumber = fileNumber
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
    /// A file of more than `byteLimit` bytes is refused before it is read.
    public init(coders: FileCoders = .standard, byteLimit: Int = 512 << 20) { contractOnly() }

    /// `encoding` is a coder's name, nil to find out. The stamp belongs to the bytes that were read. A file
    /// that is written to all the time is `beingWritten`, never half a file.
    public func open(_ url: URL, encoding: String? = nil) async throws(FileFailure) -> OpenedFile { contractOnly() }

    /// Replace the file's content in one step, or make the file when `replacing` is nil. A loss of power or a
    /// failure at any point leaves either the whole old file or the whole new one; only a loss of power or the
    /// end of the app can leave a hidden copy behind. Keeps permissions, the owner where allowed, tags, extended
    /// attributes, access lists and the creation date, but not a note of another encoding. A symbolic link stays a
    /// link and the file it leads to is replaced. `replacing` is the stamp from opening or the last save; when the
    /// file on disk has another, `changedOnDisk` is thrown. Making a file where one exists throws it too.
    @discardableResult
    public func save(
        _ text: String, to url: URL, encoding: FileEncoding, replacing: FileStamp?
    ) async throws(FileFailure) -> FileStamp { contractOnly() }
}
