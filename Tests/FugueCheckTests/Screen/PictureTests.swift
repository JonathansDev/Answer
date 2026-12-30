import AppKit
import FugueCheck
import Testing

/// A line of text at a place, on white. Flipped, so `origin` counts from the top left.
private final class Page: NSView {
    var text = "Fugue 測試 a."
    var origin = NSPoint(x: 10, y: 10)
    var ink = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1).setFill()
        bounds.fill()
        text.draw(at: origin, withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: ink])
    }
}

/// A red square in the top left corner, on white.
private final class Corner: NSView {
    let flips: Bool

    init(flips: Bool) {
        self.flips = flips
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { flips }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1).setFill()
        bounds.fill()
        NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
        NSRect(x: 0, y: flips ? 0 : 10, width: 10, height: 10).fill()
    }
}

/// White, `width` by 10, with black columns.
private func stripes(_ columns: [Int], width: Int = 12, grey: UInt8 = 0) -> ScreenPicture? {
    var pixels = [UInt8](repeating: 255, count: width * 10 * 4)
    for y in 0..<10 {
        for x in columns {
            for channel in 0..<3 { pixels[(y * width + x) * 4 + channel] = grey }
        }
    }
    return ScreenPicture(width: width, height: 10, pixels: pixels)
}

@MainActor
@Suite struct FugueCheckScreenPictureTests {
    private func picture(_ change: (Page) -> Void = { _ in }) throws -> ScreenPicture {
        let page = Page(frame: NSRect(x: 0, y: 0, width: 160, height: 40))
        change(page)
        return try ScreenPicture.of(page)
    }

    @Test func fugueCheckScreenR1APictureHasTwoPixelsToThePointFromTheTop() throws {
        for flips in [true, false] {
            let drawn = try ScreenPicture.of(Corner(flips: flips))
            #expect(drawn.width == 40)
            #expect(drawn.height == 40)
            let topLeft = Array(drawn.pixels[0..<4])
            let bottomLeft = Array(drawn.pixels[(39 * 40 * 4)..<(39 * 40 * 4 + 4)])
            #expect(topLeft[0] > 240 && topLeft[1] < 20 && topLeft[2] < 20, "flipped: \(flips)")
            #expect(bottomLeft == [255, 255, 255, 255], "flipped: \(flips)")
        }
    }

    @Test func fugueCheckScreenR2TheSameViewMatchesAndSoDoesASliverOfAPointAway() throws {
        let expected = try picture()
        #expect(try comparePictures(expected: expected, found: picture()).matches)
        #expect(try comparePictures(expected: expected, found: picture { $0.origin.x += 0.1 }).matches)
    }

    @Test func fugueCheckScreenR3AMovedLineAMissingCharacterAndAWrongColourAreFound() throws {
        let expected = try picture()
        let changes: [(String, (Page) -> Void)] = [
            ("moved down by a point", { $0.origin.y += 1 }),
            ("moved right by two points", { $0.origin.x += 2 }),
            ("a character missing", { $0.text = "Fugue 測 a." }),
            ("a full stop missing", { $0.text = "Fugue 測試 a" }),
            ("red ink", { $0.ink = NSColor(srgbRed: 0.8, green: 0, blue: 0, alpha: 1) }),
            ("grey ink", { $0.ink = NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1) }),
        ]
        for (name, change) in changes {
            let difference = try comparePictures(expected: expected, found: picture(change))
            #expect(!difference.matches, "\(name)")
            #expect(difference.marked != nil, "\(name)")
        }
    }

    // Worked by hand: with a reach of 1, a stripe one pixel aside still has its value next door, and two
    // pixels aside has only white around the old place.
    @Test func fugueCheckScreenR3OnePixelPassesAndTwoDoNot() throws {
        let expected = try #require(stripes([4, 5]))
        #expect(comparePictures(expected: expected, found: try #require(stripes([5, 6]))).matches)
        #expect(!comparePictures(expected: expected, found: try #require(stripes([6, 7]))).matches)
        #expect(!comparePictures(expected: expected, found: try #require(stripes([]))).matches)
        #expect(!comparePictures(expected: try #require(stripes([])), found: expected).matches)
        #expect(!comparePictures(expected: expected, found: try #require(stripes([4, 5], grey: 128))).matches)
        #expect(comparePictures(expected: expected, found: try #require(stripes([4, 5], grey: 20))).matches)
    }

    @Test func fugueCheckScreenR3AnotherSizeNeverMatches() throws {
        let difference = comparePictures(
            expected: try #require(stripes([])), found: try #require(stripes([], width: 13)))
        #expect(difference.sizeDiffers)
        #expect(!difference.matches)
        #expect(difference.marked == nil)
        #expect(ScreenPicture(width: 2, height: 2, pixels: [0]) == nil)
    }

    @Test func fugueCheckScreenR4R5ReferencesStandByGenerationAndAreNeverWrittenByACheck() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "screen-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let kept = root.appending(path: "References")
        let store = ReferencePictures(references: kept, output: root.appending(path: "found"), generation: 26)
        let right = try #require(stripes([4, 5]))
        let wrong = try #require(stripes([8, 9]))

        guard case .missing(let found) = try store.check(right, name: "stripes") else {
            Issue.record("a picture without a reference passed")
            return
        }
        #expect(found.path.hasSuffix("found/macOS-26/stripes.light.png"))
        #expect(!FileManager.default.fileExists(atPath: kept.path))

        let folder = kept.appending(path: "macOS-26")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: found, to: folder.appending(path: "stripes.light.png"))
        #expect(try store.check(right, name: "stripes") == .matched)

        guard case .different(let pixels, let files) = try store.check(wrong, name: "stripes") else {
            Issue.record("another picture passed")
            return
        }
        // Columns 4, 5, 8 and 9 over 10 rows.
        #expect(pixels == 40)
        #expect(
            files.map(\.lastPathComponent)
                == ["stripes.light.png", "stripes.light.expected.png", "stripes.light.marked.png"])
        #expect(try ScreenPicture(contentsOf: files[1]) == right)

        let other = ReferencePictures(references: kept, output: root.appending(path: "found"), generation: 27)
        guard case .missing = try other.check(right, name: "stripes") else {
            Issue.record("the other generation's reference was used")
            return
        }
    }
}
