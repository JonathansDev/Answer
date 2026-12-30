import Darwin
import Foundation
import FugueFiles
import Synchronization
import Testing

@Suite struct SavingRules {
    private let files = TextFiles()

    // MARK: Rules 1 to 4 through files

    @Test func fugueFilesR1R2R4AnUnchangedFileIsSavedByteForByte() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        var cases = RuleBytes.variants(of: "a\r\n中文 mixed\rb\nno end")
        cases.append(([0xA4, 0xA4, 0x0D, 0x0A, 0xA4, 0xE5], FileEncoding(name: "Big5")))
        cases.append(([], .utf8))
        cases.append((RuleBytes.utf8Mark, FileEncoding(name: "UTF-8", hasByteOrderMark: true)))
        for (bytes, encoding) in cases {
            let url = try folder.make(bytes)
            let opened = try await files.open(url)
            #expect(opened.encoding == encoding)
            let before = try RuleFolder.stamp(url)
            #expect(opened.stamp == before)
            let saved = try await files.save(opened.text, to: url, encoding: opened.encoding, replacing: opened.stamp)
            let written = try RuleFolder.bytes(url)
            #expect(written == bytes, "\(encoding)")
            let after = try RuleFolder.stamp(url)
            #expect(saved == after)
            let names = try folder.names()
            #expect(names == ["file.txt"])
        }
    }

    @Test func fugueFilesR2AFileIsOpenedInTheChosenEncoding() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let url = try folder.make([0x61, 0x00, 0x62, 0x00])
        let opened = try await files.open(url, encoding: "UTF-16LE")
        #expect(opened.text == "ab")
        #expect(opened.encoding == FileEncoding(name: "UTF-16LE"))
        let failure = await RuleBytes.openFailure(url, encoding: "EUC-KR")
        #expect(failure == .unknownEncoding("EUC-KR"))
    }

    @Test func fugueFilesR3AFileThatDoesNotReadIsNotOpened() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let bytes = Array("SECRET".utf8) + [0xFF, 0x20]
        let url = try folder.make(bytes)
        let chosen = await RuleBytes.openFailure(url, encoding: "UTF-8")
        #expect(chosen == .undecodable(DecodingFailure(byteOffset: 6)))
        // Which failure says that no encoding was found is left open.
        let unknown = try folder.make([0x81, 0x20], "unknown.txt")
        let guessed = await RuleBytes.openFailure(unknown)
        switch guessed {
        case .undecodable?, .unknownEncoding?: break
        default: Issue.record("expected a failure about the encoding, got \(String(describing: guessed))")
        }
        // Errors carry no file content.
        #expect(!String(reflecting: chosen).contains("SECRET"))
        let kept = try RuleFolder.bytes(url)
        #expect(kept == bytes)
    }

    @Test func fugueFilesR3WhatIsNotAReadableFileIsSaid() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let missing = await RuleBytes.openFailure(folder.file("missing"))
        #expect(missing == .notFound)
        let directory = await RuleBytes.openFailure(folder.url)
        #expect(directory == .notAFile)
        let device = await RuleBytes.openFailure(URL(filePath: "/dev/null"))
        #expect(device == .notAFile)
        try FileManager.default.createSymbolicLink(atPath: folder.file("dangling").path, withDestinationPath: "nowhere")
        let dangling = await RuleBytes.openFailure(folder.file("dangling"))
        #expect(dangling == .notAFile)
        try FileManager.default.createSymbolicLink(atPath: folder.file("round").path, withDestinationPath: "round")
        let round = await RuleBytes.openFailure(folder.file("round"))
        #expect(round == .notAFile)
        let locked = try folder.make([0x61], "locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        let refused = await RuleBytes.openFailure(locked)
        #expect(refused == .notPermitted)
    }

    // MARK: Rule 5

    @Test func fugueFilesR5R6ACharacterBig5LacksIsNamedAndNothingIsWritten() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let url = try folder.make([0xA4, 0xA4])
        let opened = try await files.open(url)
        let failure = await RuleBytes.saveFailure("中𠮷喆😀", to: url, encoding: opened.encoding, replacing: opened.stamp)
        #expect(failure == .unencodable(EncodingFailure(characters: [1..<4])))
        let kept = try RuleFolder.bytes(url)
        #expect(kept == [0xA4, 0xA4])
        let stamp = try RuleFolder.stamp(url)
        #expect(stamp == opened.stamp)

        let new = await RuleBytes.saveFailure(
            "喆", to: folder.file("new.txt"), encoding: FileEncoding(name: "Big5"), replacing: nil)
        #expect(new == .unencodable(EncodingFailure(characters: [0..<1])))
        let names = try folder.names()
        #expect(names == ["file.txt"])

        // Changing to UTF-8, which the app offers, then works.
        try await files.save("中喆", to: url, encoding: .utf8, replacing: opened.stamp)
        let changed = try RuleFolder.bytes(url)
        #expect(changed == Array("中喆".utf8))
    }

    @Test func fugueFilesR4TheRarerBig5CodeIsNeverChangedOnDisk() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        // A2 CC and A4 51 both stand for U+5341 in code page 950.
        let url = try folder.make([0xA2, 0xCC])
        do {
            let opened = try await files.open(url, encoding: "Big5")
            try await files.save(opened.text, to: url, encoding: opened.encoding, replacing: opened.stamp)
        } catch {
            // Reported, which is allowed.
        }
        let kept = try RuleFolder.bytes(url)
        #expect(kept == [0xA2, 0xCC])
        let names = try folder.names()
        #expect(names == ["file.txt"])
    }

    // MARK: Rule 6

    @Test func fugueFilesR6ANewFileIsMadeAndSavedAgain() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let url = folder.file()
        let first = try await files.save("one\n", to: url, encoding: .utf8, replacing: nil)
        let made = try RuleFolder.stamp(url)
        #expect(first == made)
        let second = try await files.save("two\n", to: url, encoding: .utf8, replacing: first)
        let replaced = try RuleFolder.stamp(url)
        #expect(second == replaced)
        #expect(second.fileNumber != first.fileNumber)
        let written = try RuleFolder.bytes(url)
        #expect(written == Array("two\n".utf8))
        let names = try folder.names()
        #expect(names == ["file.txt"])
    }

    @Test func fugueFilesR6AReaderSeesOnlyWholeFiles() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let old = String(repeating: "old line\n", count: 200_000)
        let new = String(repeating: "new, and longer, line\n", count: 200_000)
        let url = try folder.make(Array(old.utf8))
        let whole = [Data(old.utf8), Data(new.utf8)]
        let reader = Task.detached { () -> Int in
            var broken = 0
            while !Task.isCancelled {
                if let data = try? Data(contentsOf: url), whole.contains(data) { continue }
                broken += 1
            }
            return broken
        }
        defer { reader.cancel() }
        var stamp = try RuleFolder.stamp(url)
        for round in 0..<20 {
            stamp = try await files.save(round % 2 == 0 ? new : old, to: url, encoding: .utf8, replacing: stamp)
        }
        reader.cancel()
        let broken = await reader.value
        #expect(broken == 0)
        let names = try folder.names()
        #expect(names == ["file.txt"])
    }

    @Test func fugueFilesR6AFolderThatRefusesLeavesTheOldFileWhole() async throws {
        let folder = try RuleFolder()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.url.path)
            folder.remove()
        }
        let url = try folder.make(Array("old".utf8))
        let stamp = try RuleFolder.stamp(url)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.url.path)
        let failure = await RuleBytes.saveFailure("new", to: url, replacing: stamp)
        #expect(failure == .notPermitted)
        let kept = try RuleFolder.bytes(url)
        #expect(kept == Array("old".utf8))
        let names = try folder.names()
        #expect(names == ["file.txt"])
    }

    @Test func fugueFilesR6ALockedFileStaysAndNoTemporaryFileRemains() async throws {
        let folder = try RuleFolder()
        let url = folder.file()
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
            folder.remove()
        }
        try Data("old".utf8).write(to: url)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
        let stamp = try RuleFolder.stamp(url)
        let failure = await RuleBytes.saveFailure("new", to: url, replacing: stamp)
        #expect(failure != nil)
        let kept = try RuleFolder.bytes(url)
        #expect(kept == Array("old".utf8))
        let names = try folder.names()
        #expect(names == ["file.txt"])
    }

    // MARK: Rule 7

    private func attribute(_ name: String, of url: URL) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: 1024)
        let size = buffer.count
        let count = unsafe getxattr(url.path, name, &buffer, size, 0, 0)
        return count < 0 ? nil : Array(buffer.prefix(count))
    }

    private func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self)
    }

    /// The lines of `ls -le` that list access rules.
    private func accessRules(_ url: URL) throws -> [String] {
        try run("/bin/ls", ["-le", url.path]).split(separator: "\n").dropFirst().map(String.init)
    }

    @Test func fugueFilesR7TheFilesOtherDataStays() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let url = try folder.make(Array("old".utf8))
        // Finder tags are an extended attribute that holds a property list.
        let tags = try PropertyListSerialization.data(fromPropertyList: ["Red\n6", "工作"], format: .binary, options: 0)
        let attributeNames = ["com.apple.metadata:_kMDItemUserTags", "io.fugue.rules"]
        let values = [[UInt8](tags), Array("值".utf8)]
        for (name, value) in zip(attributeNames, values) {
            let status = unsafe setxattr(url.path, name, value, value.count, 0, 0)
            try #require(status == 0)
        }
        _ = try run("/bin/chmod", ["+a", "everyone allow read", url.path])
        let created = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.posixPermissions: 0o751, .creationDate: created], ofItemAtPath: url.path)
        // Another of the user's groups than the one the file got.
        var groups = [gid_t](repeating: 0, count: 64)
        let count = unsafe getgroups(64, &groups)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let given = (attributes[.groupOwnerAccountID] as? NSNumber)?.uint32Value
        var group = given
        for candidate in groups.prefix(max(0, Int(count))) where candidate != given {
            let status = unsafe chown(url.path, uid_t.max, candidate)
            if status == 0 {
                group = candidate
                break
            }
        }
        let rules = try accessRules(url)
        try #require(!rules.isEmpty)

        let opened = try await files.open(url)
        try await files.save("new", to: url, encoding: opened.encoding, replacing: opened.stamp)

        let written = try RuleFolder.bytes(url)
        #expect(written == Array("new".utf8))
        for (name, value) in zip(attributeNames, values) {
            #expect(attribute(name, of: url) == value, "\(name)")
        }
        let keptRules = try accessRules(url)
        #expect(keptRules == rules)
        let after = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((after[.posixPermissions] as? NSNumber)?.intValue == 0o751)
        #expect((after[.groupOwnerAccountID] as? NSNumber)?.uint32Value == group)
        #expect(after[.creationDate] as? Date == created)
        // The content changed, so the old time of change must not be copied back.
        let stamp = try RuleFolder.stamp(url)
        #expect(stamp.modified > opened.stamp.modified)
    }

    @Test func fugueFilesR7ASymbolicLinkStaysALinkAndItsTargetIsReplaced() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let manager = FileManager.default
        try manager.createDirectory(at: folder.file("sub"), withIntermediateDirectories: false)
        let target = try folder.make(Array("old".utf8), "sub/target.txt")
        try manager.createSymbolicLink(atPath: folder.file("first").path, withDestinationPath: "sub/target.txt")
        try manager.createSymbolicLink(atPath: folder.file("second").path, withDestinationPath: "first")

        let opened = try await files.open(folder.file("second"))
        #expect(opened.text == "old")
        let targetStamp = try RuleFolder.stamp(target)
        #expect(opened.stamp == targetStamp)
        try await files.save("new", to: folder.file("second"), encoding: opened.encoding, replacing: opened.stamp)

        let written = try RuleFolder.bytes(target)
        #expect(written == Array("new".utf8))
        let second = try manager.destinationOfSymbolicLink(atPath: folder.file("second").path)
        #expect(second == "first")
        let first = try manager.destinationOfSymbolicLink(atPath: folder.file("first").path)
        #expect(first == "sub/target.txt")
        let names = try folder.names()
        #expect(names == ["first", "second", "sub"])
        let inside = try manager.contentsOfDirectory(atPath: folder.file("sub").path)
        #expect(inside == ["target.txt"])
    }

    // MARK: Rule 8

    private enum Change: CaseIterable {
        case longer, sameSizeLater, anotherFileWithTheSameSizeAndTime
    }

    @Test func fugueFilesR8AFileSomeoneElseChangedIsNotOverwritten() async throws {
        for change in Change.allCases {
            let folder = try RuleFolder()
            defer { folder.remove() }
            let url = try folder.make(Array("old".utf8))
            let time = Date(timeIntervalSince1970: 1_500_000_000)
            try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: url.path)
            let opened = try await files.open(url)

            var theirs = Array("abc".utf8)
            switch change {
            case .longer:
                theirs = Array("theirs, longer".utf8)
                try Data(theirs).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: url.path)
            case .sameSizeLater:
                let handle = try FileHandle(forWritingTo: url)
                try handle.write(contentsOf: Data(theirs))
                try handle.close()
                try FileManager.default.setAttributes([.modificationDate: time + 1], ofItemAtPath: url.path)
            case .anotherFileWithTheSameSizeAndTime:
                try Data(theirs).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: url.path)
            }
            let disk = try RuleFolder.stamp(url)

            let failure = await RuleBytes.saveFailure("mine", to: url, replacing: opened.stamp)
            #expect(failure == .changedOnDisk(disk), "\(change)")
            let kept = try RuleFolder.bytes(url)
            #expect(kept == theirs, "\(change)")
            let names = try folder.names()
            #expect(names == ["file.txt"], "\(change)")
        }
    }

    @Test func fugueFilesR8MakingAFileWhereOneExistsIsRefused() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let url = try folder.make(Array("theirs".utf8))
        let disk = try RuleFolder.stamp(url)
        let failure = await RuleBytes.saveFailure("mine", to: url, replacing: nil)
        #expect(failure == .changedOnDisk(disk))
        let kept = try RuleFolder.bytes(url)
        #expect(kept == Array("theirs".utf8))
        let names = try folder.names()
        #expect(names == ["file.txt"])
    }

    @Test func fugueFilesR8TheStampOfAnEarlierSaveIsRefused() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let url = folder.file()
        let first = try await files.save("one", to: url, encoding: .utf8, replacing: nil)
        let second = try await files.save("two", to: url, encoding: .utf8, replacing: first)
        let failure = await RuleBytes.saveFailure("three", to: url, replacing: first)
        #expect(failure == .changedOnDisk(second))
        let kept = try RuleFolder.bytes(url)
        #expect(kept == Array("two".utf8))
    }

    @Test func fugueFilesR8TheStampBelongsToTheBytesThatWereRead() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let short = Data(String(repeating: "a", count: 100_000).utf8)
        let long = Data(String(repeating: "b", count: 300_000).utf8)
        let url = folder.file()
        try short.write(to: url)
        let writer = Task.detached {
            var turn = 0
            while !Task.isCancelled {
                try? (turn % 2 == 0 ? long : short).write(to: url, options: .atomic)
                turn += 1
            }
        }
        defer { writer.cancel() }
        for _ in 0..<100 {
            let opened = try await files.open(url)
            #expect(opened.stamp.size == Int64(opened.text.utf8.count))
        }
        writer.cancel()
        await writer.value
    }

    // MARK: Rule 9

    /// Notes whether it was ever asked to work on the main thread.
    private final class Spy: TextCoder {
        let calls = Mutex<[Bool]>([])
        var name: String { "Spy" }
        var byteOrderMark: [UInt8] { [] }
        func decode(_ bytes: Data) throws(DecodingFailure) -> String {
            let main = Thread.isMainThread
            calls.withLock { $0.append(main) }
            return String(decoding: bytes, as: UTF8.self)
        }
        func encode(_ text: String) throws(EncodingFailure) -> Data {
            let main = Thread.isMainThread
            calls.withLock { $0.append(main) }
            return Data(text.utf8)
        }
    }

    @MainActor
    @Test func fugueFilesR1R9ReadingAndWritingLeaveTheMainThread() async throws {
        let folder = try RuleFolder()
        defer { folder.remove() }
        let url = try folder.make(Array("text".utf8))
        let spy = Spy()
        let own = TextFiles(coders: FileCoders([spy]))
        let opened = try await own.open(url)
        #expect(opened.encoding == FileEncoding(name: "Spy"))
        try await own.save(opened.text, to: url, encoding: opened.encoding, replacing: opened.stamp)
        let calls = spy.calls.withLock { $0 }
        #expect(calls.count >= 2)
        #expect(!calls.contains(true))
    }
}
