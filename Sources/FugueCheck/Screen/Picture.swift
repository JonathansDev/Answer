import AppKit
import ImageIO

/// What a picture or a recorded operation could not do.
public enum ScreenError: Error, Hashable, Sendable {
    /// The view has no size, or a picture of this size cannot be made.
    case noPicture(String)
    case unreadable(String)
    case unwritable(String)
    /// The step at this index, counted from 0, calls the input method and the focused view takes no text.
    case noTextInput(step: Int)
    /// The system made no event for the step at this index.
    case noEvent(step: Int)
}

public enum ScreenAppearance: String, Hashable, Sendable, CaseIterable {
    case light, dark

    var appearance: NSAppearance? {
        NSAppearance(named: self == .light ? .aqua : .darkAqua)
    }
}

/// Pixels in sRGB, four bytes each (red, green, blue, alpha, premultiplied), rows from the top.
public struct ScreenPicture: Hashable, Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    /// Nil unless both sides are positive and `pixels` holds exactly `width * height * 4` bytes.
    public init?(width: Int, height: Int, pixels: [UInt8]) {
        guard width > 0, height > 0, pixels.count == width * height * 4 else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// The view and what is in it, drawn offscreen at `scale` pixels to the point, whatever screen there is.
    @MainActor
    public static func of(_ view: NSView, scale: Int = 2, appearance: ScreenAppearance = .light) throws -> ScreenPicture {
        _ = NSApplication.shared
        let former = view.appearance
        view.appearance = appearance.appearance
        defer { view.appearance = former }
        view.layoutSubtreeIfNeeded()

        let bounds = view.bounds
        let width = Int((bounds.width * CGFloat(scale)).rounded())
        let height = Int((bounds.height * CGFloat(scale)).rounded())
        guard width > 0, height > 0 else { throw ScreenError.noPicture("the view has no size") }
        let blank = unsafe NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let bitmap = blank?.retagging(with: .sRGB) else { throw ScreenError.noPicture("no bitmap") }
        bitmap.size = bounds.size
        view.cacheDisplay(in: bounds, to: bitmap)
        guard let image = bitmap.cgImage else { throw ScreenError.noPicture("nothing was drawn") }
        return try ScreenPicture(image)
    }

    init(_ image: CGImage) throws {
        let width = image.width
        let height = image.height
        let count = width * height * 4
        guard count > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw ScreenError.noPicture("an empty image")
        }
        let memory = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        unsafe memory.initialize(repeating: 0, count: count)
        defer { unsafe memory.deallocate() }
        let made = unsafe CGContext(
            data: memory, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let context = made else { throw ScreenError.noPicture("no context") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.flush()
        self.width = width
        self.height = height
        self.pixels = unsafe [UInt8](UnsafeBufferPointer(start: memory, count: count))
    }

    /// Reads a PNG file.
    public init(contentsOf url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw ScreenError.unreadable(url.lastPathComponent) }
        try self.init(image)
    }

    /// Writes a PNG file, over one that is there.
    public func write(to url: URL) throws {
        let information = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: Data(pixels) as CFData),
            let image = unsafe CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: space, bitmapInfo: information, provider: provider, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent),
            let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { throw ScreenError.unwritable(url.lastPathComponent) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ScreenError.unwritable(url.lastPathComponent) }
    }
}
