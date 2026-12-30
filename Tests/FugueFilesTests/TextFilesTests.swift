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

    /// The same size and time as before: only the content tells.
    @Test func aChangeThatSizeAndTimeHideIsSeen() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "one")
        let opened = try await files.open(file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("two".utf8))
        try handle.close()
        let disk = try await files.open(file).stamp
        let hidden = FileStamp(
            size: disk.size, modified: disk.modified, fileNumber: disk.fileNumber, digest: opened.stamp.digest)
        #expect(hidden == disk)
        #expect(disk.digest != opened.stamp.digest)
        // Refused before anything is exchanged, so a failing way back cannot matter.
        let failing = TextFiles { now, _ in now == .swapBack ? EIO : nil }
        await #expect(throws: FileFailure.changedOnDisk(disk)) {
            try await failing.save("mine", to: file, encoding: .utf8, replacing: hidden)
        }
        #expect(try content(file) == "two")
        #expect(try folder.names() == ["a"])
    }

    /// The limit is one of opening. What was saved can still be saved over.
    @Test func aFileThatGrewPastTheLimitIsStillSaved() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a")
        let small = TextFiles(byteLimit: 4)
        let first = try await small.save("123456", to: file, encoding: .utf8, replacing: nil)
        try await small.save("1234567", to: file, encoding: .utf8, replacing: first)
        #expect(try content(file) == "1234567")
        #expect(try folder.names() == ["a"])
    }

    /// 83 Chinese characters and `.txt` are 253 bytes of the 255 a name may have.
    @Test func aLongNameIsShortenedForTheOtherVersion() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file(String(repeating: "長", count: 83) + ".txt", "old")
        let opened = try await files.open(file)
        let meddling = TextFiles { now, _ in
            if now == .swap { try? Data("somebody else".utf8).write(to: file) }
            return now == .swapBack ? EIO : nil
        }
        do {
            try await meddling.save("mine", to: file, encoding: .utf8, replacing: opened.stamp)
            Issue.record("The other text was not noticed.")
        } catch FileFailure.otherVersionKept(let kept, _) {
            #expect(kept.deletingLastPathComponent().lastPathComponent == folder.url.lastPathComponent)
            #expect(kept.lastPathComponent.hasSuffix(" (other version).txt"))
            #expect(try content(kept) == "somebody else")
        }
    }

    /// A second write while the first other text is being put back: that one is kept, and ours is not in the file.
    @Test func aSecondWriteWhilePuttingBackIsKept() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let opened = try await files.open(file)
        let meddling = TextFiles { now, _ in
            if now == .swap { try? Data("second".utf8).write(to: file) }
            if now == .swapBack { try? Data("third, longer".utf8).write(to: file) }
            return nil
        }
        do {
            try await meddling.save("mine", to: file, encoding: .utf8, replacing: opened.stamp)
            Issue.record("The other texts were not noticed.")
        } catch FileFailure.otherVersionKept(let kept, let isSaved) {
            #expect(!isSaved)
            #expect(try content(file) == "second")
            #expect(try content(kept) == "third, longer")
            #expect(try folder.names() == ["a", "a (other version)"])
        }
    }

    /// A volume that cannot exchange two files, as FAT: the last look is just before the renaming.
    @Test func withoutExchangingAWriteBeforeTheRenamingStillStays() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let opened = try await files.open(file)
        let meddling = TextFiles { now, _ in
            if now == .swap { try? Data("somebody else".utf8).write(to: file) }
            return now == .askToSwap ? ENOTSUP : nil
        }
        await #expect(throws: FileFailure.self) {
            try await meddling.save("mine", to: file, encoding: .utf8, replacing: opened.stamp)
        }
        #expect(try content(file) == "somebody else")
        #expect(try folder.names() == ["a"])
    }

    @Test func withoutExchangingAFileIsStillMadeAndSaved() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a")
        let plain = TextFiles { now, _ in now == .askToSwap ? ENOTSUP : nil }
        let first = try await plain.save("one", to: file, encoding: .utf8, replacing: nil)
        try await plain.save("two", to: file, encoding: .utf8, replacing: first)
        #expect(try content(file) == "two")
        #expect(try folder.names() == ["a"])
    }

    /// While the text is being written, only its owner may read the temporary file.
    @Test func theTemporaryFileIsWrittenForItsOwnerOnly() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let opened = try await files.open(file)
        let modes = Paths()
        let watching = TextFiles { now, path in
            if now == .write {
                var info = stat()
                if unsafe lstat(path, &info) == 0 { modes.add(String(info.st_mode & 0o777, radix: 8)) }
            }
            return nil
        }
        try await watching.save("new", to: file, encoding: .utf8, replacing: opened.stamp)
        #expect(modes.all == ["600"])
    }

    /// A Chinese Big5 file with one broken byte: UTF-8 gives up at the first character, Big5 at the broken one.
    @Test func theFailureNamesTheFurthestByteAnyEncodingReached() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a")
        try Data([0xA4, 0xA4, 0xA4, 0xE5, 0xA4, 0x20]).write(to: file)
        await #expect(throws: FileFailure.undecodable(DecodingFailure(byteOffset: 4))) {
            try await files.open(file)
        }
    }

    @Test func aFileThatNeverRestsIsNotOpenedHalf() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let restless = TextFiles { now, _ in
            guard now == .read, let handle = try? FileHandle(forWritingTo: file) else { return nil }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("more".utf8))
            try? handle.close()
            return nil
        }
        await #expect(throws: FileFailure.beingWritten) { try await restless.open(file) }
    }

    /// When the other program's text cannot be put back, it gets a name next to the file.
    @Test func textThatCannotBePutBackIsKeptInSight() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a.txt", "old")
        let opened = try await files.open(file)
        let meddling = TextFiles { now, _ in
            if now == .swap { try? Data("somebody else".utf8).write(to: file) }
            return now == .swapBack ? EIO : nil
        }
        do {
            try await meddling.save("mine", to: file, encoding: .utf8, replacing: opened.stamp)
            Issue.record("The other text was not noticed.")
        } catch FileFailure.otherVersionKept(let kept, let isSaved) {
            #expect(isSaved)
            #expect(try content(file) == "mine")
            #expect(try content(kept) == "somebody else")
            #expect(try folder.names() == ["a (other version).txt", "a.txt"])
        }
    }

    @Test func aFileOverTheLimitIsRefused() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "12345")
        await #expect(throws: FileFailure.tooLarge(5)) { try await TextFiles(byteLimit: 4).open(file) }
        #expect(try await TextFiles(byteLimit: 5).open(file).text == "12345")
    }

    @Test func aLinkTellsWhereItLeads() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let link = try folder.file("b")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(try await files.open(link).location.lastPathComponent == "a")
    }

    /// TextEdit believes this note, so a wrong one makes the text unreadable there.
    @Test(arguments: [("UTF-8", false), ("Big5", true)])
    func aNoteOfAnotherEncodingGoes(name: String, isKept: Bool) async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.file("a", "old")
        let key = "com.apple.TextEncoding"
        let note = Array("big5;2563".utf8)
        let added = unsafe setxattr(file.path, key, note, note.count, 0, 0)
        try #require(added == 0)
        let opened = try await files.open(file)
        try await files.save("new", to: file, encoding: FileEncoding(name: name), replacing: opened.stamp)
        let left = unsafe getxattr(file.path, key, nil, 0, 0, 0)
        #expect((left == note.count) == isKept)
    }

    /// The rules a folder hands down stay on a file that is saved, and reach one that is made there.
    @Test func accessRulesOfTheFolderHold() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let inside = try folder.file("inner")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: false)
        // For the files only: on the folder itself this right is the right to look inside it.
        try run("/bin/chmod", "+a", "everyone deny execute,file_inherit,only_inherit", inside.path)
        let file = inside.appending(path: "a")
        try Data("old".utf8).write(to: file)
        let before = try run("/bin/ls", "-le", file.path)
        try #require(before.contains("inherited"))
        let opened = try await files.open(file)
        try await files.save("new", to: file, encoding: .utf8, replacing: opened.stamp)
        #expect(try run("/bin/ls", "-le", file.path).contains("everyone inherited deny execute"))
        let made = inside.appending(path: "b")
        try await files.save("new", to: made, encoding: .utf8, replacing: nil)
        #expect(try run("/bin/ls", "-le", made.path).contains("everyone inherited deny execute"))
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: String...) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return String(decoding: output, as: UTF8.self)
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
