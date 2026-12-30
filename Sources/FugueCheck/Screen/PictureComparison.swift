/// How much two pictures may differ and still be the same.
public struct PictureTolerance: Hashable, Sendable {
    /// How far a channel, 0 to 255, may lie outside what stands around the same place in the other picture.
    public var channel: Int
    /// How many pixels around a place count as "around" it.
    public var reach: Int
    /// How many pixels may differ.
    public var pixels: Int

    public init(channel: Int = 24, reach: Int = 1, pixels: Int = 2) {
        self.channel = channel
        self.reach = reach
        self.pixels = pixels
    }
}

public struct PictureDifference: Hashable, Sendable {
    public let sizeDiffers: Bool
    /// Pixels that differ; all of the larger picture's when the sizes differ.
    public let differingPixels: Int
    public let matches: Bool
    /// The found picture faded, with the differing pixels in magenta. Nil when the pictures match
    /// or their sizes differ.
    public let marked: ScreenPicture?
}

/// A pixel differs when, in either direction, a channel of it lies outside the lowest and highest value of
/// that channel around the same place in the other picture, by more than the tolerance. A softened edge
/// lies between its neighbours and passes; ink that is gone, moved by more than `reach` or of another
/// colour does not.
public func comparePictures(
    expected: ScreenPicture, found: ScreenPicture, tolerance: PictureTolerance = PictureTolerance()
) -> PictureDifference {
    guard expected.width == found.width, expected.height == found.height else {
        let count = max(expected.width * expected.height, found.width * found.height)
        return PictureDifference(sizeDiffers: true, differingPixels: count, matches: false, marked: nil)
    }
    let width = expected.width
    let height = expected.height
    let reach = max(0, tolerance.reach)

    func lies(_ one: [UInt8], x: Int, y: Int, within other: [UInt8]) -> Bool {
        let index = (y * width + x) * 4
        for channel in 0..<4 {
            let value = Int(one[index + channel])
            var low = 255
            var high = 0
            for row in max(0, y - reach)...min(height - 1, y + reach) {
                for column in max(0, x - reach)...min(width - 1, x + reach) {
                    let near = Int(other[(row * width + column) * 4 + channel])
                    low = min(low, near)
                    high = max(high, near)
                }
            }
            if value < low - tolerance.channel || value > high + tolerance.channel { return false }
        }
        return true
    }

    var differing: [Int] = []
    for y in 0..<height {
        for x in 0..<width {
            let index = (y * width + x) * 4
            // Most pixels are the same at the same place, and need no look around.
            var same = true
            for channel in 0..<4
            where abs(Int(expected.pixels[index + channel]) - Int(found.pixels[index + channel])) > tolerance.channel {
                same = false
            }
            if same { continue }
            if lies(expected.pixels, x: x, y: y, within: found.pixels),
                lies(found.pixels, x: x, y: y, within: expected.pixels)
            {
                continue
            }
            differing.append(index)
        }
    }

    let matches = differing.count <= tolerance.pixels
    var marked: ScreenPicture?
    if !matches {
        var pixels = found.pixels.map { UInt8(Int($0) / 4 + 191) }
        for index in differing {
            pixels[index] = 255
            pixels[index + 1] = 0
            pixels[index + 2] = 255
            pixels[index + 3] = 255
        }
        marked = ScreenPicture(width: width, height: height, pixels: pixels)
    }
    return PictureDifference(sizeDiffers: false, differingPixels: differing.count, matches: matches, marked: marked)
}
