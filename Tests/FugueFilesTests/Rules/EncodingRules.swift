import Foundation
import FugueCheck
import FugueFiles
import Testing

@Suite struct EncodingRules {
    // MARK: Rule 1

    @Test func fugueFilesR1TheStandardCodersAreTheThreeEncodings() {
        let coders = FileCoders.standard
        for name in ["UTF-8", "UTF-16LE", "UTF-16BE", "Big5"] {
            #expect(coders.coder(named: name)?.name == name)
        }
        #expect(coders.coder(named: "EUC-KR")?.name == nil)
        #expect(UTF8Coder().byteOrderMark == RuleBytes.utf8Mark)
        #expect(UTF16Coder(bigEndian: false).byteOrderMark == RuleBytes.littleMark)
        #expect(UTF16Coder(bigEndian: true).byteOrderMark == RuleBytes.bigMark)
        #expect(Big5Coder().byteOrderMark.isEmpty)
    }

    /// An app's own encoding: ISO 8859-1, where each byte is the scalar of the same number.
    private struct Latin1: TextCoder {
        var name: String { "Latin-1" }
        var byteOrderMark: [UInt8] { [] }
        func decode(_ bytes: Data) throws(DecodingFailure) -> String {
            String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
        }
        func encode(_ text: String) throws(EncodingFailure) -> Data {
            Data(text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
        }
    }

    @Test func fugueFilesR1R2AnAppsCoderIsUsedInItsPlaceInTheOrder() throws {
        let coders = FileCoders([UTF8Coder(), Latin1()])
        #expect(coders.coder(named: "Latin-1")?.name == "Latin-1")
        #expect(coders.coder(named: "Big5")?.name == nil)

        let found = try #require(coders.decode(Data([0x63, 0x61, 0x66, 0xE9])))
        #expect(found.text == "café")
        #expect(found.encoding == FileEncoding(name: "Latin-1"))
        let back = try coders.encode(found.text, as: found.encoding)
        #expect([UInt8](back) == [0x63, 0x61, 0x66, 0xE9])

        #expect(coders.decode(Data("é".utf8))?.encoding == .utf8)
    }

    @Test func fugueFilesR1AnUnknownNameIsReported() {
        var reading: FileFailure?
        do throws(FileFailure) {
            _ = try FileCoders.standard.decode(Data([0x61]), as: "EUC-KR")
        } catch {
            reading = error
        }
        var writing: FileFailure?
        do throws(FileFailure) {
            _ = try FileCoders.standard.encode("a", as: FileEncoding(name: "EUC-KR"))
        } catch {
            writing = error
        }
        #expect(reading == .unknownEncoding("EUC-KR"))
        #expect(writing == .unknownEncoding("EUC-KR"))
    }

    // MARK: Rule 2

    @Test func fugueFilesR2AByteOrderMarkDecides() throws {
        for (bytes, encoding) in RuleBytes.variants(of: "a中😀\r\n") where encoding.hasByteOrderMark {
            let found = try #require(FileCoders.standard.decode(Data(bytes)), "\(encoding)")
            #expect(found.encoding == encoding)
            #expect(RuleBytes.scalars(found.text) == RuleBytes.scalars("a中😀\r\n"), "\(encoding)")
        }
    }

    @Test func fugueFilesR2R3AMarkedFileThatDoesNotReadIsNotTriedAsAnother() {
        // After the UTF-8 mark stand the Big5 bytes of two Chinese characters, which are not UTF-8.
        #expect(FileCoders.standard.decode(Data(RuleBytes.utf8Mark + [0xA4, 0xA4, 0xA4, 0xE5]))?.text == nil)
        // After the UTF-16LE mark stands an odd number of bytes.
        #expect(FileCoders.standard.decode(Data(RuleBytes.littleMark + [0x61, 0x00, 0x62]))?.text == nil)
    }

    @Test func fugueFilesR2WithoutAMarkUTF8IsTriedBeforeBig5() throws {
        // C2 A9 is © in UTF-8 and also a character in Big5.
        let both = try #require(FileCoders.standard.decode(Data([0xC2, 0xA9])))
        #expect(both.text == "©")
        #expect(both.encoding == .utf8)

        let big5 = try #require(FileCoders.standard.decode(Data([0xA4, 0xA4, 0xA4, 0xE5])))
        #expect(big5.text == "中文")
        #expect(big5.encoding == FileEncoding(name: "Big5"))

        let empty = try #require(FileCoders.standard.decode(Data()))
        #expect(empty.text == "")
        #expect(empty.encoding == .utf8)
    }

    @Test func fugueFilesR2UTF16WithoutAMarkIsNeverGuessed() throws {
        // U+2081 twice in UTF-16LE. 0x81 is no UTF-8 start byte, and 0x20 cannot follow it in Big5.
        let bytes = Data([0x81, 0x20, 0x81, 0x20])
        #expect(FileCoders.standard.decode(bytes)?.text == nil)
        let chosen = try FileCoders.standard.decode(bytes, as: "UTF-16LE")
        #expect(chosen.text == "\u{2081}\u{2081}")
        #expect(chosen.encoding == FileEncoding(name: "UTF-16LE"))
    }

    // MARK: Rule 3

    @Test func fugueFilesR3BrokenUTF8FailsAtTheFirstBadByte() {
        // Each follows "ab" and precedes "cd", so the bad part starts at byte 2.
        let broken: [[UInt8]] = [
            [0xFF], [0x80], [0xC0, 0xAF], [0xE0, 0x80, 0xAF], [0xED, 0xA0, 0x80], [0xF4, 0x90, 0x80, 0x80],
            [0xE4, 0xB8], [0xC3],
        ]
        for bad in broken {
            let offset = RuleBytes.decodingFailure(UTF8Coder(), [0x61, 0x62] + bad + [0x63, 0x64])?.byteOffset ?? -1
            // Which byte of a bad sequence counts is left open, up to the one that follows it.
            #expect((2...(2 + bad.count)).contains(offset), "\(bad): \(offset)")
        }
        // Only the first of two bad places is named.
        #expect(RuleBytes.decodingFailure(UTF8Coder(), [0x61, 0xFF, 0x62, 0xFF])?.byteOffset == 1)
    }

    @Test func fugueFilesR3BrokenUTF16Fails() {
        for bigEndian in [false, true] {
            let coder = UTF16Coder(bigEndian: bigEndian)
            let a = RuleBytes.utf16("a", bigEndian: bigEndian)
            let high: [UInt8] = bigEndian ? [0xD8, 0x00] : [0x00, 0xD8]
            let low: [UInt8] = bigEndian ? [0xDC, 0x00] : [0x00, 0xDC]
            #expect(RuleBytes.decodingFailure(coder, a + [0x61])?.byteOffset == 2)
            #expect(RuleBytes.decodingFailure(coder, a + low + a)?.byteOffset == 2)
            let unpaired = RuleBytes.decodingFailure(coder, a + high + a)?.byteOffset ?? -1
            #expect([2, 4].contains(unpaired))
            #expect(RuleBytes.decodingFailure(coder, a + high)?.byteOffset == 2)
        }
    }

    @Test func fugueFilesR3BrokenBig5Fails() {
        // A lead byte with nothing after it, and one followed by a byte that cannot be second.
        #expect(RuleBytes.decodingFailure(Big5Coder(), [0x61, 0xA4])?.byteOffset == 1)
        let offset = RuleBytes.decodingFailure(Big5Coder(), [0x61, 0xA4, 0x20, 0x62])?.byteOffset ?? -1
        #expect((1...2).contains(offset))
    }

    @Test func fugueFilesR3ChoosingAnEncodingNeverPutsStandIns() {
        var failure: FileFailure?
        do throws(FileFailure) {
            _ = try FileCoders.standard.decode(Data([0x61, 0xFF, 0x62]), as: "UTF-8")
        } catch {
            failure = error
        }
        #expect(failure == .undecodable(DecodingFailure(byteOffset: 1)))
    }

    // MARK: Rule 4

    static let shapes = [
        "", "a", "a\n", "a\n\n", "a\r\n中文\r\n", "a\rb\r", "a\nb\r\nc\rd", "中文 English 混排，。「」\n",
        "e\u{301} é \u{212B} \u{F900}\n", "a\0b\u{1A}", "\u{FEFF}twice marked",
        "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} 𠮷\n",
    ]

    @Test(arguments: shapes)
    func fugueFilesR4TextComesBackByteForByte(text: String) throws {
        for (bytes, encoding) in RuleBytes.variants(of: text) {
            let read = try FileCoders.standard.decode(Data(bytes), as: encoding.name)
            // A leading U+FEFF without a mark before it reads as the mark, which still gives the same bytes.
            if encoding.hasByteOrderMark || text.unicodeScalars.first != "\u{FEFF}" {
                #expect(read.encoding == encoding)
                #expect(RuleBytes.scalars(read.text) == RuleBytes.scalars(text), "\(encoding)")
            }
            let written = try FileCoders.standard.encode(read.text, as: read.encoding)
            #expect([UInt8](written) == bytes, "\(encoding)")
        }
    }

    @Test(arguments: seeds(for: .current))
    func fugueFilesR4RandomTextSurvivesEveryUnicodeEncoding(seed: UInt64) throws {
        var generator = SeededGenerator(seed: seed)
        let text = TextGenerator(includesRightToLeft: true).text(using: &generator)
        for (bytes, encoding) in RuleBytes.variants(of: text) {
            let written = try FileCoders.standard.encode(text, as: encoding)
            #expect([UInt8](written) == bytes, "seed \(seed), \(encoding)")
            let read = try FileCoders.standard.decode(written, as: encoding.name)
            let back = try FileCoders.standard.encode(read.text, as: read.encoding)
            #expect(back == written, "seed \(seed), \(encoding)")
        }
    }

    @Test(arguments: seeds(for: .current))
    func fugueFilesR1R4RandomBig5TextReadsAndWritesByTheTable(seed: UInt64) throws {
        var generator = SeededGenerator(seed: seed)
        var text = ""
        var bytes: [UInt8] = []
        for _ in 0..<Int.random(in: 0...200, using: &generator) {
            let pair = RuleBytes.big5[Int.random(in: 0..<RuleBytes.big5.count, using: &generator)]
            text += pair.0
            bytes += pair.1
        }
        let read = try Big5Coder().decode(Data(bytes))
        #expect(RuleBytes.scalars(read) == RuleBytes.scalars(text), "seed \(seed)")
        let written = try Big5Coder().encode(text)
        #expect([UInt8](written) == bytes, "seed \(seed)")
    }

    /// Assumption 2 of the spec: a code that would come back as another one is reported, never changed.
    @Test func fugueFilesR4NoBig5CodeIsSilentlyTurnedIntoAnother() throws {
        let coder = Big5Coder()
        var codes: [[UInt8]] = (0x80...0xFF).map { [UInt8($0)] }
        for lead in 0x81...0xFE {
            for trail in 0x40...0xFE {
                codes.append([UInt8(lead), UInt8(trail)])
            }
        }
        var changed: [[UInt8]] = []
        for code in codes {
            do {
                let text = try coder.decode(Data(code))
                let back = try coder.encode(text)
                if [UInt8](back) != code { changed.append(code) }
            } catch {
                // Reported, which is allowed.
            }
        }
        #expect(changed.isEmpty, "\(changed.count) codes change, the first: \(changed.prefix(5))")
        // The common code of U+5341 must work.
        let ten = try coder.decode(Data([0xA4, 0x51]))
        #expect(ten == "十")
        let written = try coder.encode("十")
        #expect([UInt8](written) == [0xA4, 0x51])
    }

    // MARK: Rule 5

    @Test func fugueFilesR5CharactersBig5LacksAreNamedByPlace() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let cases: [(String, [Range<Int>])] = [
            ("𠮷", [0..<1]), ("😀", [0..<1]), ("喆", [0..<1]), ("中é文", [1..<2]), ("这", [0..<1]),
            ("中𠮷喆文", [1..<3]), ("喆中喆", [0..<1, 2..<3]), ("中\(family)文喆", [1..<2, 3..<4]),
            ("a\r\n喆", [2..<3]), ("e\u{301}中", [0..<1]), ("ab喆😀", [2..<4]),
        ]
        for (text, ranges) in cases {
            #expect(RuleBytes.encodingFailure(Big5Coder(), text)?.characters == ranges, "\(text)")
        }
    }

    @Test(arguments: seeds(for: .current))
    func fugueFilesR5EveryMissingCharacterIsNamed(seed: UInt64) {
        var generator = SeededGenerator(seed: seed)
        let pieces: [(String, Bool)] = [("a", false), ("中", false), ("，", false), ("喆", true), ("𠮷", true), ("😀", true)]
        var text = ""
        var expected: [Range<Int>] = []
        for index in 0..<Int.random(in: 1...60, using: &generator) {
            let piece = pieces[Int.random(in: 0..<pieces.count, using: &generator)]
            text += piece.0
            guard piece.1 else { continue }
            if let last = expected.last, last.upperBound == index {
                expected[expected.count - 1] = last.lowerBound..<(index + 1)
            } else {
                expected.append(index..<(index + 1))
            }
        }
        let named = RuleBytes.encodingFailure(Big5Coder(), text)?.characters ?? []
        #expect(named == expected, "seed \(seed): \(text)")
    }

    @Test func fugueFilesR5TheFailureReachesTheCallerOfFileCoders() {
        var failure: FileFailure?
        do throws(FileFailure) {
            _ = try FileCoders.standard.encode("中喆", as: FileEncoding(name: "Big5"))
        } catch {
            failure = error
        }
        #expect(failure == .unencodable(EncodingFailure(characters: [1..<2])))
    }
}
