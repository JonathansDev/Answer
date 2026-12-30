import Foundation

/// Big5 as Taiwan's Windows writes it (code page 950). A code Windows leaves to the person is the private use
/// character Windows gives it, and is written back as it was. Never puts a stand-in for a character Big5 lacks.
///
/// Code page 950 is stateless: a byte below 0x80 is ASCII, any other character is a pair of bytes. A pair is
/// read only when writing its character gives the same pair, and a character is written only when reading the
/// result gives the same character. So a file read and saved unchanged keeps its bytes, and text saved reads
/// back as it was. A pair whose character has another code is refused when reading.
public struct Big5Coder: TextCoder {
    public init() {}
    public var name: String { "Big5" }
    public var byteOrderMark: [UInt8] { [] }

    public func decode(_ bytes: Data) throws(DecodingFailure) -> String {
        let units = [UInt8](bytes)
        let table = Big5Table()
        var scalars = String.UnicodeScalarView()
        var index = 0
        while index < units.count {
            let lead = units[index]
            if lead < 0x80 {
                scalars.append(Unicode.Scalar(lead))
                index += 1
                continue
            }
            guard index + 1 < units.count, let scalar = table?.scalar(lead: lead, trail: units[index + 1]) else {
                throw DecodingFailure(byteOffset: index)
            }
            scalars.append(scalar)
            index += 2
        }
        return String(scalars)
    }

    public func encode(_ text: String) throws(EncodingFailure) -> Data {
        let table = Big5Table()
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count)
        var refused: [Range<Int>] = []
        var index = 0
        for character in text {
            var fits = true
            for scalar in character.unicodeScalars {
                if scalar.isASCII {
                    bytes.append(UInt8(scalar.value))
                } else if let pair = table?.pair(for: scalar) {
                    bytes.append(pair.lead)
                    bytes.append(pair.trail)
                } else {
                    fits = false
                }
            }
            if !fits {
                if let last = refused.last, last.upperBound == index {
                    refused[refused.count - 1] = last.lowerBound..<(index + 1)
                } else {
                    refused.append(index..<(index + 1))
                }
            }
            index += 1
        }
        guard refused.isEmpty else { throw EncodingFailure(characters: refused) }
        return Data(bytes)
    }
}

/// The pairs of code page 950 as the system's converter gives them, checked both ways and remembered for one
/// call. Not shared between threads.
private final class Big5Table {
    struct Pair: Equatable {
        let lead: UInt8
        let trail: UInt8
    }

    private let reader: SystemConverter
    private let writer: SystemConverter
    private var read: [UInt16: Unicode.Scalar?] = [:]
    private var written: [Unicode.Scalar: Pair?] = [:]

    /// Nil when the system has no such converter; everything outside ASCII then fails.
    init?() {
        guard let reader = SystemConverter(from: "CP950", to: "UTF-32LE"),
            let writer = SystemConverter(from: "UTF-32LE", to: "CP950")
        else { return nil }
        self.reader = reader
        self.writer = writer
    }

    func scalar(lead: UInt8, trail: UInt8) -> Unicode.Scalar? {
        let key = UInt16(lead) << 8 | UInt16(trail)
        if let known = read[key] { return known }
        var result: Unicode.Scalar?
        if let scalar = userDefinedScalar(lead: lead, trail: trail) {
            result = scalar
        } else if let scalar = convertedScalar(lead: lead, trail: trail),
            convertedPair(for: scalar) == Pair(lead: lead, trail: trail)
        {
            result = scalar
        }
        read.updateValue(result, forKey: key)
        return result
    }

    func pair(for scalar: Unicode.Scalar) -> Pair? {
        if let known = written[scalar] { return known }
        var result: Pair?
        if let pair = userDefinedPair(for: scalar) {
            result = pair
        } else if let pair = convertedPair(for: scalar), convertedScalar(lead: pair.lead, trail: pair.trail) == scalar {
            result = pair
        }
        written.updateValue(result, forKey: scalar)
        return result
    }

    /// The codes Windows leaves to the person, as rows of 157: the first lead byte, how many, and the first private
    /// use character. The last row starts in the middle, at the trail byte 0xA1.
    private static let userDefined: [(lead: UInt32, rows: UInt32, skipped: UInt32, first: UInt32)] = [
        (0xFA, 5, 0, 0xE000), (0x8E, 19, 0, 0xE311), (0x81, 13, 0, 0xEEB8), (0xC6, 3, 63, 0xF6B1),
    ]

    /// Nil for a code outside those rows, and for one the system has a character of its own for.
    private func userDefinedScalar(lead: UInt8, trail: UInt8) -> Unicode.Scalar? {
        let column: UInt32
        switch trail {
        case 0x40...0x7E: column = UInt32(trail) - 0x40
        case 0xA1...0xFE: column = UInt32(trail) - 0xA1 + 63
        default: return nil
        }
        for part in Self.userDefined where (part.lead..<(part.lead + part.rows)).contains(UInt32(lead)) {
            let place = (UInt32(lead) - part.lead) * 157 + column
            guard place >= part.skipped, convertedScalar(lead: lead, trail: trail) == nil else { return nil }
            return Unicode.Scalar(part.first + place - part.skipped)
        }
        return nil
    }

    private func userDefinedPair(for scalar: Unicode.Scalar) -> Pair? {
        for part in Self.userDefined {
            let count = part.rows * 157 - part.skipped
            guard (part.first..<(part.first + count)).contains(scalar.value) else { continue }
            let place = scalar.value - part.first + part.skipped
            let column = place % 157
            let lead = UInt8(part.lead + place / 157)
            let trail = UInt8(column < 63 ? 0x40 + column : 0xA1 + column - 63)
            return userDefinedScalar(lead: lead, trail: trail) == scalar ? Pair(lead: lead, trail: trail) : nil
        }
        return nil
    }

    private func convertedScalar(lead: UInt8, trail: UInt8) -> Unicode.Scalar? {
        guard (0x81...0xFE).contains(lead), let bytes = reader.convert([lead, trail]), bytes.count == 4 else {
            return nil
        }
        var value: UInt32 = 0
        for (place, byte) in bytes.enumerated() {
            value |= UInt32(byte) << (8 * UInt32(place))
        }
        guard value >= 0x80, let scalar = Unicode.Scalar(value), scalar.properties.generalCategory != .privateUse
        else { return nil }
        return scalar
    }

    private func convertedPair(for scalar: Unicode.Scalar) -> Pair? {
        let value = scalar.value
        let input = (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) }
        guard scalar.properties.generalCategory != .privateUse, let bytes = writer.convert(input), bytes.count == 2,
            (0x81...0xFE).contains(bytes[0])
        else { return nil }
        return Pair(lead: bytes[0], trail: bytes[1])
    }
}
