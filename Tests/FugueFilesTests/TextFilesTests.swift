import Darwin
import Foundation
import Synchronization
import Testing

@testable import FugueFiles

/// A folder of its own for one test.
private struct Folder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func file(_ name: String, _ content: String? = nil) throws -> URL {
        let file = url.appending(path: name, directoryHint: .notDirectory)
        if let content { try Data(content.utf8).write(to: file) }
        return file
    }

    func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)).sorted()
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

private func content(_ url: URL) throws -> String {
    String(decoding: try Data(contentsOf: url), as: UTF8.self)
}

private func information(_ url: URL) -> stat {
    var info = stat()
    _ = unsafe lstat(url.path(percentEncoded: false), &info)
    return info
}

private final class Paths: Sendable {
    private let seen = Mutex<Set<String>>([])
    func add(_ path: String) { seen.withLock { _ = $0.insert(path) } }
    var all: Set<String> { seen.withLock { $0 } }
}

struct TextFilesTests {
    private let files = TextFiles()

    @Test func savesWhatWasOpenedAndGivesTheNextStamp() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a.txt", "一\r\n二\n三\r")
        let opened = try await files.open(file)
        #expect(opened.text.utf8.elementsEqual("一\r\n二\n三\r".utf8))
        let first = try await files.save(opened.text, to: file, encoding: opened.encoding, replacing: opened.stamp)
        #expect(try content(file) == "一\r\n二\n三\r")
        #expect(first.fileNumber != opened.stamp.fileNumber)
        let second = try await files.save("四", to: file, encoding: .utf8, replacing: first)
        #expect(try await files.open(file).stamp == second)
        #expect(try folder.names() == ["a.txt"])
    }

    @Test func makesAFileOnlyWhereNoneIs() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("新.txt")
        let stamp = try await files.save("好", to: file, encoding: .utf8, replacing: nil)
        await #expect(throws: FileFailure.changedOnDisk(stamp)) {
            try await files.save("壞", to: file, encoding: .utf8, replacing: nil)
        }
        #expect(try content(file) == "好")
        #expect(try folder.names() == ["新.txt"])
    }

    @Test func refusesAChangedOrMissingFile() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let opened = try await files.open(file)
        try Data("somebody else".utf8).write(to: file)
        await #expect(throws: FileFailure.self) {
            try await files.save("mine", to: file, encoding: .utf8, replacing: opened.stamp)
        }
        #expect(try content(file) == "somebody else")
        try FileManager.default.removeItem(at: file)
        await #expect(throws: FileFailure.notFound) {
            try await files.save("mine", to: file, encoding: .utf8, replacing: opened.stamp)
        }
        #expect(try folder.names() == [])
    }

    @Test func keepsMetadata() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let path = file.path(percentEncoded: false)
        let changed = unsafe chmod(path, 0o751)
        #expect(changed == 0)
        let value: [UInt8] = [1, 2, 3]
        let added = unsafe setxattr(path, "org.fugue.test", value, value.count, 0, 0)
        #expect(added == 0)
        let before = information(file)
        let opened = try await files.open(file)
        try await files.save("new", to: file, encoding: .utf8, replacing: opened.stamp)
        let after = information(file)
        #expect(after.st_mode == before.st_mode)
        #expect(after.st_gid == before.st_gid)
        #expect(after.st_birthtimespec.tv_sec == before.st_birthtimespec.tv_sec)
        #expect(after.st_birthtimespec.tv_nsec == before.st_birthtimespec.tv_nsec)
        var read = [UInt8](repeating: 0, count: 8)
        let length = unsafe getxattr(path, "org.fugue.test", &read, 8, 0, 0)
        #expect(length == 3)
        #expect(Array(read[0..<3]) == value)
    }

    @Test func aLinkStaysALinkAndBrokenLinksAreRefused() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let target = try folder.file("target", "old")
        let link = try folder.file("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let opened = try await files.open(link)
        try await files.save("new", to: link, encoding: .utf8, replacing: opened.stamp)
        #expect(information(link).st_mode & S_IFMT == S_IFLNK)
        #expect(try content(target) == "new")

        try FileManager.default.removeItem(at: target)
        await #expect(throws: FileFailure.notAFile) {
            try await files.save("x", to: link, encoding: .utf8, replacing: nil)
        }
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: link)
        await #expect(throws: FileFailure.notAFile) { try await files.open(link) }
        #expect(try folder.names() == ["link", "target"])
    }

    @Test func otherHardLinksKeepTheOldText() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let other = try folder.file("b")
        try FileManager.default.linkItem(at: file, to: other)
        let opened = try await files.open(file)
        try await files.save("new", to: file, encoding: .utf8, replacing: opened.stamp)
        #expect(try content(file) == "new")
        #expect(try content(other) == "old")
    }

    @Test func refusesFoldersPipesAndReadOnlyFiles() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        await #expect(throws: FileFailure.notAFile) { try await files.open(folder.url) }
        let pipe = try folder.file("pipe")
        let madePipe = unsafe mkfifo(pipe.path(percentEncoded: false), 0o600)
        #expect(madePipe == 0)
        await #expect(throws: FileFailure.notAFile) { try await files.open(pipe) }
        let file = try folder.file("a", "old")
        let opened = try await files.open(file)
        let locked = unsafe chmod(file.path(percentEncoded: false), 0o400)
        #expect(locked == 0)
        await #expect(throws: FileFailure.notPermitted) {
            try await files.save("new", to: file, encoding: .utf8, replacing: opened.stamp)
        }
        #expect(try content(file) == "old")
        #expect(try folder.names() == ["a", "pipe"])
    }

    @Test func textTheEncodingCannotHoldIsNotWritten() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let opened = try await files.open(file)
        await #expect(throws: FileFailure.unencodable(EncodingFailure(characters: [0..<1]))) {
            try await files.save("喆", to: file, encoding: FileEncoding(name: "Big5"), replacing: opened.stamp)
        }
        #expect(try content(file) == "old")
    }

    /// The flush of the folder comes after the swap and is not a failure of saving; it has its own test.
    @Test(arguments: [
        FileStep.lookUp, .create, .write, .copyMetadata, .setDates, .flushFile, .close, .lookAgain, .swap,
    ])
    func aFailureAtAnyStepLeavesTheOldFile(step: FileStep) async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let opened = try await files.open(file)
        let paths = Paths()
        let failing = TextFiles { now, path in
            paths.add(path)
            return now == step ? ENOSPC : nil
        }
        await #expect(throws: FileFailure.diskFull) {
            try await failing.save("new", to: file, encoding: .utf8, replacing: opened.stamp)
        }
        #expect(try content(file) == "old")
        #expect(try await files.open(file).stamp == opened.stamp)
        #expect(try folder.names() == ["a"])
        for path in paths.all where path.contains(".fugue-save-") {
            #expect(!FileManager.default.fileExists(atPath: path))
        }
    }

    @Test(arguments: [FileStep.create, .write, .flushFile, .close, .swap])
    func aFailureWhileMakingAFileLeavesNothing(step: FileStep) async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let failing = TextFiles { now, _ in now == step ? EIO : nil }
        await #expect(throws: FileFailure.system(EIO)) {
            try await failing.save("new", to: folder.file("a"), encoding: .utf8, replacing: nil)
        }
        #expect(try folder.names() == [])
    }

    @Test(arguments: [FileStep.openForReading, .read])
    func aFailureWhileReadingIsReported(step: FileStep) async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let failing = TextFiles { now, _ in now == step ? EACCES : nil }
        await #expect(throws: FileFailure.notPermitted) { try await failing.open(file) }
    }

    @Test func aFolderThatCannotBeFlushedDoesNotUndoTheSave() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let opened = try await files.open(file)
        let failing = TextFiles { now, _ in now == .flushFolder ? EIO : nil }
        let stamp = try await failing.save("new", to: file, encoding: .utf8, replacing: opened.stamp)
        #expect(try content(file) == "new")
        #expect(try await files.open(file).stamp == stamp)
    }

    /// Somebody writes between the first look and the swap: their text stays.
    @Test(arguments: [FileStep.write, .flushFile, .swap])
    func aWriteDuringSavingIsNotOverwritten(step: FileStep) async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let opened = try await files.open(file)
        let meddling = TextFiles { now, _ in
            if now == step { try? Data("somebody else".utf8).write(to: file) }
            return nil
        }
        await #expect(throws: FileFailure.self) {
            try await meddling.save("mine", to: file, encoding: .utf8, replacing: opened.stamp)
        }
        #expect(try content(file) == "somebody else")
        #expect(try folder.names() == ["a"])
    }

    @Test func aLargeFileComesBackWhole() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let text = String(repeating: "中文 line 😀\r\n", count: 200_000)
        let file = try folder.file("a")
        try await files.save(text, to: file, encoding: .utf8, replacing: nil)
        #expect(try await files.open(file).text.utf8.elementsEqual(text.utf8))
    }
}
