import Foundation
import FugueCheck
import Testing

@testable import FugueFiles

/// Byte values come from the Unicode standard and from code page 950.
struct CoderTests {
    @Test(
        arguments: [
            ([0x80], 0), ([0x41, 0xC0, 0xAF], 1), ([0xE0, 0x80, 0x80], 0), ([0xED, 0xA0, 0x80], 0),
            ([0xF4, 0x90, 0x80, 0x80], 0), ([0x41, 0x42, 0xE4, 0xB8], 2), ([0xE4, 0x41, 0x41], 0), ([0xFF], 0),
        ] as [([UInt8], Int)])
    func utf8Refuses(bytes: [UInt8], offset: Int) {
        #expect(throws: DecodingFailure(byteOffset: offset)) { try UTF8Coder().decode(Data(bytes)) }
    }

    @Test(
        arguments: [
            ([0x61], 0), ([0x61, 0x00, 0x62], 2), ([0x3D, 0xD8], 0), ([0x61, 0x00, 0x00, 0xDC], 2),
            ([0x3D, 0xD8, 0x61, 0x00], 0),
        ] as [([UInt8], Int)])
    func utf16Refuses(bytes: [UInt8], offset: Int) {
        #expect(throws: DecodingFailure(byteOffset: offset)) { try UTF16Coder(bigEndian: false).decode(Data(bytes)) }
    }

    @Test(
        arguments: [
            ([0xEF, 0xBB, 0xBF, 0x41], "UTF-8", true), ([0x41], "UTF-8", false), ([0xFF, 0xFE, 0x41, 0x00], "UTF-16LE", true),
            ([0xFE, 0xFF, 0x00, 0x41], "UTF-16BE", true), ([0x41, 0xA4, 0xA4], "Big5", false),
        ] as [([UInt8], String, Bool)])
    func findsTheEncodingAndKeepsTheBytes(bytes: [UInt8], name: String, mark: Bool) throws {
        let coders = FileCoders.standard
        let decoded = try #require(coders.decode(Data(bytes)))
        #expect(decoded.encoding == FileEncoding(name: name, hasByteOrderMark: mark))
        #expect(try coders.encode(decoded.text, as: decoded.encoding) == Data(bytes))
    }

    @Test func aMarkDecidesAndOffsetsCountIt() {
        let bytes = Data([0xEF, 0xBB, 0xBF, 0x41, 0xFF])
        #expect(FileCoders.standard.decode(bytes) == nil)
        #expect(throws: FileFailure.undecodable(DecodingFailure(byteOffset: 4))) {
            try FileCoders.standard.decode(bytes, as: "UTF-8")
        }
        #expect(throws: FileFailure.unknownEncoding("EUC")) { try FileCoders.standard.decode(bytes, as: "EUC") }
    }

    @Test(
        arguments: [
            ("中文", [0xA4, 0xA4, 0xA4, 0xE5]), ("十", [0xA4, 0x51]), ("碁", [0xF9, 0xD6]), ("‧", [0xA1, 0x45]),
            ("A\r\n中", [0x41, 0x0D, 0x0A, 0xA4, 0xA4]),
        ] as [(String, [UInt8])])
    func big5Pairs(text: String, bytes: [UInt8]) throws {
        #expect(try Big5Coder().encode(text) == Data(bytes))
        #expect(try Big5Coder().decode(Data(bytes)).unicodeScalars.elementsEqual(text.unicodeScalars))
    }

    /// A2CC is a second code for U+5341: reading it and saving would change the file, so it is refused.
    @Test(
        arguments: [
            ([0x41, 0xA2, 0xCC], 1), ([0xA4], 0), ([0x80, 0x41], 0), ([0xFF, 0x41], 0), ([0x41, 0xA4, 0x20], 1),
        ] as [([UInt8], Int)])
    func big5Refuses(bytes: [UInt8], offset: Int) {
        #expect(throws: DecodingFailure(byteOffset: offset)) { try Big5Coder().decode(Data(bytes)) }
    }

    /// U+30FB would come back as U+2027, and the Apple logo is no character of code page 950.
    @Test(
        arguments: [
            ("中喆文", [1..<2]),
            ("喆😀中👨‍👩‍👧x", [0..<2, 3..<4]),
            ("a𠮷", [1..<2]),
            ("・", [0..<1]),
            ("\u{F8FF}", [0..<1]),
            ("e\u{301}中", [0..<1]),
        ] as [(String, [Range<Int>])])
    func big5NamesWhatItCannotHold(text: String, ranges: [Range<Int>]) {
        #expect(throws: EncodingFailure(characters: ranges)) { try Big5Coder().encode(text) }
    }

    @Test(arguments: seeds(for: .current))
    func unicodeCodersKeepEveryScalar(seed: UInt64) throws {
        var generator = SeededGenerator(seed: seed)
        let text = TextGenerator().text(using: &generator)
        let coders: [any TextCoder] = [UTF8Coder(), UTF16Coder(bigEndian: false), UTF16Coder(bigEndian: true)]
        for coder in coders {
            let back = try coder.decode(coder.encode(text))
            #expect(back.utf8.elementsEqual(text.utf8), "\(coder.name), seed \(seed)")
        }
    }

    /// The first and last code of each part Windows leaves to the person, with the characters of code page 950.
    @Test(
        arguments: [
            ([0xFA, 0x40], 0xE000), ([0xFE, 0xFE], 0xE310), ([0x8E, 0x40], 0xE311), ([0xA0, 0xFE], 0xEEB7),
            ([0x81, 0x40], 0xEEB8), ([0x8D, 0xFE], 0xF6B0), ([0xC8, 0xFE], 0xF848),
        ] as [([UInt8], UInt32)])
    func big5KeepsCharactersPeopleMade(bytes: [UInt8], value: UInt32) throws {
        let text = try Big5Coder().decode(Data(bytes))
        #expect(text.unicodeScalars.map(\.value) == [value])
        #expect(try Big5Coder().encode(text) == Data(bytes))
    }

    /// A surname and a character of the person's own is found to be Big5; Japanese (Shift JIS) is not.
    @Test func onlyTheUsualRowsAreBelievedUnasked() {
        #expect(FileCoders.standard.decode(Data([0xB3, 0xAF, 0xFA, 0x40]))?.text == "陳\u{E000}")
        #expect(FileCoders.standard.decode(Data([0x93, 0xFA, 0x96, 0x7B])) == nil)
    }

    /// Whatever bytes a coder accepts, it writes back unchanged.
    @Test(arguments: seeds(for: .current))
    func acceptedBytesAreKept(seed: UInt64) throws {
        var generator = SeededGenerator(seed: seed)
        let coders: [any TextCoder] = [UTF8Coder(), UTF16Coder(bigEndian: false), Big5Coder()]
        for _ in 0..<64 {
            let count = Int.random(in: 0...8, using: &generator)
            let bytes = Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
            for coder in coders {
                guard let text = try? coder.decode(bytes) else { continue }
                #expect(try coder.encode(text) == bytes, "\(coder.name), seed \(seed)")
                #expect(!text.unicodeScalars.contains { coder.name == "Big5" && (0xF849...0xF8FF).contains($0.value) })
            }
        }
    }
}
