import Foundation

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
    public var name: String { "UTF-8" }
    public var byteOrderMark: [UInt8] { [0xEF, 0xBB, 0xBF] }

    public func decode(_ bytes: Data) throws(DecodingFailure) -> String {
        let units = [UInt8](bytes)
        if let offset = Self.firstInvalidByte(in: units) { throw DecodingFailure(byteOffset: offset) }
        // Every sequence has been checked, so nothing is replaced. A U+FEFF at the start stays in the text.
        return String(decoding: units, as: UTF8.self)
    }

    public func encode(_ text: String) throws(EncodingFailure) -> Data { Data(text.utf8) }

    /// Where the first sequence that is not well formed starts (Unicode, table 3-7), nil when all are.
    private static func firstInvalidByte(in units: [UInt8]) -> Int? {
        var index = 0
        while index < units.count {
            let lead = units[index]
            if lead < 0x80 {
                index += 1
                continue
            }
            let length: Int
            var second: ClosedRange<UInt8> = 0x80...0xBF
            switch lead {
            case 0xC2...0xDF:
                length = 2
            case 0xE0...0xEF:
                length = 3
                if lead == 0xE0 { second = 0xA0...0xBF }
                if lead == 0xED { second = 0x80...0x9F }
            case 0xF0...0xF4:
                length = 4
                if lead == 0xF0 { second = 0x90...0xBF }
                if lead == 0xF4 { second = 0x80...0x8F }
            default:
                return index
            }
            guard index + length <= units.count, second.contains(units[index + 1]) else { return index }
            for next in (index + 2)..<(index + length) where !(0x80...0xBF).contains(units[next]) {
                return index
            }
            index += length
        }
        return nil
    }
}

/// Strict UTF-16: an odd last byte and a lone surrogate fail. Named `UTF-16LE` and `UTF-16BE`.
public struct UTF16Coder: TextCoder {
    private let bigEndian: Bool

    public init(bigEndian: Bool) { self.bigEndian = bigEndian }
    public var name: String { bigEndian ? "UTF-16BE" : "UTF-16LE" }
    public var byteOrderMark: [UInt8] { bigEndian ? [0xFE, 0xFF] : [0xFF, 0xFE] }

    public func decode(_ bytes: Data) throws(DecodingFailure) -> String {
        let raw = [UInt8](bytes)
        var units: [UInt16] = []
        units.reserveCapacity(raw.count / 2)
        for index in stride(from: 0, to: raw.count - 1, by: 2) {
            let first = UInt16(raw[index])
            let second = UInt16(raw[index + 1])
            units.append(bigEndian ? first << 8 | second : second << 8 | first)
        }
        var index = 0
        while index < units.count {
            switch units[index] {
            case 0xD800...0xDBFF:
                guard index + 1 < units.count, (0xDC00...0xDFFF).contains(units[index + 1]) else {
                    throw DecodingFailure(byteOffset: index * 2)
                }
                index += 2
            case 0xDC00...0xDFFF:
                throw DecodingFailure(byteOffset: index * 2)
            default:
                index += 1
            }
        }
        if raw.count % 2 != 0 { throw DecodingFailure(byteOffset: raw.count - 1) }
        return String(decoding: units, as: UTF16.self)
    }

    public func encode(_ text: String) throws(EncodingFailure) -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf16.count * 2)
        for unit in text.utf16 {
            let high = UInt8(truncatingIfNeeded: unit >> 8)
            let low = UInt8(truncatingIfNeeded: unit)
            bytes.append(bigEndian ? high : low)
            bytes.append(bigEndian ? low : high)
        }
        return Data(bytes)
    }
}

/// The encodings an app reads and writes, in the order they are tried.
public struct FileCoders: Sendable {
    private let coders: [any TextCoder]

    public init(_ coders: [any TextCoder]) { self.coders = coders }

    /// UTF-8, UTF-16LE, UTF-16BE, Big5.
    public static var standard: FileCoders {
        FileCoders([UTF8Coder(), UTF16Coder(bigEndian: false), UTF16Coder(bigEndian: true), Big5Coder()])
    }

    /// The coder with this name, nil when there is none.
    public func coder(named name: String) -> (any TextCoder)? {
        coders.first { $0.name == name }
    }

    /// Read bytes whose encoding is not known: a byte order mark decides; without one, the first coder that
    /// reads every byte, but never UTF-16, which reads nearly anything. Nil when none does.
    public func decode(_ bytes: Data) -> (text: String, encoding: FileEncoding)? {
        // The mark of UTF-32, which starts like that of UTF-16.
        if bytes.starts(with: [0xFF, 0xFE, 0, 0]) { return nil }
        // The longest mark that fits, so that a short mark does not hide a longer one that starts the same way.
        var marked: (any TextCoder)?
        for coder in coders where !coder.byteOrderMark.isEmpty && bytes.starts(with: coder.byteOrderMark) {
            if coder.byteOrderMark.count > (marked?.byteOrderMark.count ?? 0) { marked = coder }
        }
        if let marked {
            return try? read(bytes, with: marked)
        }
        for coder in coders where !coder.name.hasPrefix("UTF-16") {
            guard let result = try? read(bytes, with: coder) else { continue }
            // Japanese and mainland Chinese files read as Big5 full of such characters. Only the first rows, where
            // people put theirs, are believed without somebody choosing Big5.
            if coder is Big5Coder, result.text.unicodeScalars.contains(where: { (0xE311...0xF8FF).contains($0.value) }) { continue }
            return result
        }
        return nil
    }

    /// Read bytes in an encoding somebody chose. A mark at the start is taken off and noted.
    public func decode(_ bytes: Data, as name: String) throws(FileFailure) -> (text: String, encoding: FileEncoding) {
        guard let coder = coder(named: name) else { throw .unknownEncoding(name) }
        do throws(DecodingFailure) {
            return try read(bytes, with: coder)
        } catch {
            throw .undecodable(error)
        }
    }

    public func encode(_ text: String, as encoding: FileEncoding) throws(FileFailure) -> Data {
        guard let coder = coder(named: encoding.name) else { throw .unknownEncoding(encoding.name) }
        do throws(EncodingFailure) {
            let body = try coder.encode(text)
            return encoding.hasByteOrderMark ? Data(coder.byteOrderMark) + body : body
        } catch {
            throw .unencodable(error)
        }
    }

    /// Why `decode(_:)` gave nothing. With a mark, what its coder says. Without one, the furthest byte any coder
    /// reached: the file is most likely in that encoding and broken there.
    func failure(reading bytes: Data) -> DecodingFailure {
        let marked = coders.first { !$0.byteOrderMark.isEmpty && bytes.starts(with: $0.byteOrderMark) }
        let tried = marked.map { [$0] } ?? coders.filter { !$0.name.hasPrefix("UTF-16") }
        var furthest = DecodingFailure(byteOffset: 0)
        for coder in tried {
            do throws(DecodingFailure) {
                _ = try read(bytes, with: coder)
            } catch {
                if error.byteOffset > furthest.byteOffset { furthest = error }
            }
        }
        return furthest
    }

    /// The offset of a failure counts from the start of `bytes`, the mark included.
    private func read(
        _ bytes: Data, with coder: any TextCoder
    ) throws(DecodingFailure) -> (text: String, encoding: FileEncoding) {
        let mark = coder.byteOrderMark
        let hasMark = !mark.isEmpty && bytes.starts(with: mark)
        let skipped = hasMark ? mark.count : 0
        do throws(DecodingFailure) {
            let text = try coder.decode(Data(bytes.dropFirst(skipped)))
            return (text, FileEncoding(name: coder.name, hasByteOrderMark: hasMark))
        } catch {
            throw DecodingFailure(byteOffset: error.byteOffset + skipped)
        }
    }
}
