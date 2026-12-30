import Darwin

/// One descriptor of the system's `iconv`, closed when the object goes. Every call into `iconv` is here.
///
/// The functions are looked up in `/usr/lib/libiconv.2.dylib` when first used, because the package does not
/// link that library.
@safe
final class SystemConverter {
    private typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?
    private typealias Convert =
        @convention(c) (
            UnsafeMutableRawPointer,
            UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, UnsafeMutablePointer<Int>?,
            UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, UnsafeMutablePointer<Int>?
        ) -> Int
    private typealias Close = @convention(c) (UnsafeMutableRawPointer) -> Int32

    private static let inputCapacity = 8
    private static let outputCapacity = 16

    private let descriptor: UnsafeMutableRawPointer
    private let function: Convert
    private let closer: Close
    private let input: UnsafeMutablePointer<CChar>
    private let output: UnsafeMutablePointer<CChar>

    init?(from source: String, to target: String) {
        guard let library = unsafe dlopen("/usr/lib/libiconv.2.dylib", RTLD_NOW),
            let openSymbol = unsafe dlsym(library, "iconv_open"),
            let convertSymbol = unsafe dlsym(library, "iconv"),
            let closeSymbol = unsafe dlsym(library, "iconv_close")
        else { return nil }
        let open = unsafe unsafeBitCast(openSymbol, to: Open.self)
        // `iconv_open` answers -1, not nil, when it fails.
        guard let opened = unsafe open(target, source), unsafe Int(bitPattern: opened) != -1 else { return nil }
        unsafe descriptor = opened
        unsafe function = unsafeBitCast(convertSymbol, to: Convert.self)
        unsafe closer = unsafeBitCast(closeSymbol, to: Close.self)
        unsafe input = .allocate(capacity: Self.inputCapacity)
        unsafe output = .allocate(capacity: Self.outputCapacity)
    }

    deinit {
        _ = unsafe closer(descriptor)
        unsafe input.deallocate()
        unsafe output.deallocate()
    }

    /// The converted bytes; nil when any byte was not read or anything was not converted exactly.
    func convert(_ bytes: [UInt8]) -> [UInt8]? {
        guard bytes.count <= Self.inputCapacity else { return nil }
        for (place, byte) in bytes.enumerated() {
            unsafe input[place] = CChar(bitPattern: byte)
        }
        // Back to the initial state.
        _ = unsafe function(descriptor, nil, nil, nil, nil)
        var source: UnsafeMutablePointer<CChar>? = unsafe input
        var sourceLeft = bytes.count
        var target: UnsafeMutablePointer<CChar>? = unsafe output
        var targetLeft = Self.outputCapacity
        // The answer is -1 on an error and otherwise the number of characters replaced by stand-ins.
        let replaced = unsafe function(descriptor, &source, &sourceLeft, &target, &targetLeft)
        guard replaced == 0, sourceLeft == 0 else { return nil }
        return (0..<(Self.outputCapacity - targetLeft)).map { UInt8(bitPattern: unsafe output[$0]) }
    }
}
