import Foundation

/// Big5 as Taiwan's Windows writes it (code page 950). Never yields private use characters that the bytes do
/// not hold, and never puts a stand-in for a character Big5 lacks.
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
        if let scalar = convertedScalar(lead: lead, trail: trail),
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
        if let pair = convertedPair(for: scalar), convertedScalar(lead: pair.lead, trail: pair.trail) == scalar {
            result = pair
        }
        written.updateValue(result, forKey: scalar)
        return result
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
