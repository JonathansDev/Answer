import Darwin
import Foundation
import FugueFiles
import Testing

/// Bytes and failures shared by the rule tests.
enum RuleBytes {
    static let utf8Mark: [UInt8] = [0xEF, 0xBB, 0xBF]
    static let littleMark: [UInt8] = [0xFF, 0xFE]
    static let bigMark: [UInt8] = [0xFE, 0xFF]

    static func utf16(_ text: String, bigEndian: Bool) -> [UInt8] {
        text.utf16.flatMap { unit -> [UInt8] in
            let high = UInt8(unit >> 8)
            let low = UInt8(unit & 0xFF)
            return bigEndian ? [high, low] : [low, high]
        }
    }

    /// Characters with their code page 950 bytes, from the public table. U+3000 is the ideographic space.
    static let big5: [(String, [UInt8])] = [
        ("a", [0x61]), (" ", [0x20]), ("\n", [0x0A]), ("\r\n", [0x0D, 0x0A]), ("\t", [0x09]),
        ("\u{3000}", [0xA1, 0x40]), ("，", [0xA1, 0x41]), ("、", [0xA1, 0x42]), ("。", [0xA1, 0x43]),
        ("「", [0xA1, 0x75]), ("」", [0xA1, 0x76]), ("一", [0xA4, 0x40]), ("不", [0xA4, 0xA3]),
        ("中", [0xA4, 0xA4]), ("人", [0xA4, 0x48]), ("大", [0xA4, 0x6A]), ("文", [0xA4, 0xE5]),
        ("台", [0xA5, 0x78]), ("有", [0xA6, 0xB3]), ("我", [0xA7, 0xDA]), ("的", [0xAA, 0xBA]),
        ("是", [0xAC, 0x4F]), ("灣", [0xC6, 0x57]),
    ]

    /// The same content in every Unicode encoding, as the bytes a file holds.
    static func variants(of text: String) -> [(bytes: [UInt8], encoding: FileEncoding)] {
        [
            (Array(text.utf8), FileEncoding(name: "UTF-8")),
            (utf8Mark + Array(text.utf8), FileEncoding(name: "UTF-8", hasByteOrderMark: true)),
            (littleMark + utf16(text, bigEndian: false), FileEncoding(name: "UTF-16LE", hasByteOrderMark: true)),
            (bigMark + utf16(text, bigEndian: true), FileEncoding(name: "UTF-16BE", hasByteOrderMark: true)),
        ]
    }

    static func scalars(_ text: String) -> [Unicode.Scalar] { Array(text.unicodeScalars) }

    static func decodingFailure(_ coder: any TextCoder, _ bytes: [UInt8]) -> DecodingFailure? {
        do throws(DecodingFailure) {
            _ = try coder.decode(Data(bytes))
            return nil
        } catch {
            return error
        }
    }

    static func encodingFailure(_ coder: any TextCoder, _ text: String) -> EncodingFailure? {
        do throws(EncodingFailure) {
            _ = try coder.encode(text)
            return nil
        } catch {
            return error
        }
    }

    static func openFailure(_ url: URL, encoding: String? = nil) async -> FileFailure? {
        do throws(FileFailure) {
            _ = try await TextFiles().open(url, encoding: encoding)
            return nil
        } catch {
            return error
        }
    }

    static func saveFailure(
        _ text: String, to url: URL, encoding: FileEncoding = .utf8, replacing: FileStamp?
    ) async -> FileFailure? {
        do throws(FileFailure) {
            try await TextFiles().save(text, to: url, encoding: encoding, replacing: replacing)
            return nil
        } catch {
            return error
        }
    }
}

/// A fresh folder under the temporary directory. The test removes it.
struct RuleFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "FugueFilesRules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    func file(_ name: String = "file.txt") -> URL { url.appending(path: name) }

    func make(_ bytes: [UInt8], _ name: String = "file.txt") throws -> URL {
        let made = file(name)
        try Data(bytes).write(to: made)
        return made
    }

    /// Every name in the folder, hidden ones too.
    func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }

    static func bytes(_ url: URL) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: url))
    }

    /// The stamp of the file as the system reports it, following links.
    static func stamp(_ url: URL) throws -> FileStamp {
        var info = stat()
        let status = unsafe stat(url.path, &info)
        try #require(status == 0)
        let modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        return FileStamp(size: info.st_size, modified: modified, fileNumber: info.st_ino)
    }
}
