import Foundation

public enum PictureCheck: Hashable, Sendable {
    case matched
    /// The files written: found, expected and, for pictures of one size, marked.
    case different(pixels: Int, files: [URL])
    /// There is no reference yet; the file written is the one to look at and keep.
    case missing(found: URL)
}

/// Reference pictures, one folder for each macOS generation, since each draws text its own way:
/// `<references>/macOS-<major>/<name>.<appearance>.png`. A check never writes there. What it found goes to
/// `<output>/macOS-<major>/` under the reference's own file name, so a person who has looked at it takes
/// it over by copying that file.
public struct ReferencePictures: Sendable {
    private let references: URL
    private let output: URL
    private let generation: Int

    /// `output` defaults to the folder the variable `FUGUE_PICTURES` names, or one among the temporary files.
    /// `generation` defaults to the major version of the macOS running.
    public init(references: URL, output: URL? = nil, generation: Int? = nil) {
        self.references = references
        if let output {
            self.output = output
        } else if let path = ProcessInfo.processInfo.environment["FUGUE_PICTURES"], !path.isEmpty {
            self.output = URL(filePath: path, directoryHint: .isDirectory)
        } else {
            self.output = FileManager.default.temporaryDirectory.appending(path: "FuguePictures")
        }
        self.generation = generation ?? ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    }

    public func check(
        _ picture: ScreenPicture, name: String, appearance: ScreenAppearance = .light,
        tolerance: PictureTolerance = PictureTolerance()
    ) throws -> PictureCheck {
        let folder = "macOS-\(generation)"
        let file = "\(name).\(appearance.rawValue)"
        let reference = references.appending(path: "\(folder)/\(file).png")
        let target = output.appending(path: folder)
        let found = target.appending(path: "\(file).png")

        var expected: ScreenPicture?
        var difference: PictureDifference?
        if FileManager.default.fileExists(atPath: reference.path) {
            let kept = try ScreenPicture(contentsOf: reference)
            let result = comparePictures(expected: kept, found: picture, tolerance: tolerance)
            if result.matches { return .matched }
            expected = kept
            difference = result
        }

        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try picture.write(to: found)
        guard let expected, let difference else { return .missing(found: found) }
        var files = [found]
        let expectedCopy = target.appending(path: "\(file).expected.png")
        try expected.write(to: expectedCopy)
        files.append(expectedCopy)
        if let marked = difference.marked {
            let markedCopy = target.appending(path: "\(file).marked.png")
            try marked.write(to: markedCopy)
            files.append(markedCopy)
        }
        return .different(pixels: difference.differingPixels, files: files)
    }
}
