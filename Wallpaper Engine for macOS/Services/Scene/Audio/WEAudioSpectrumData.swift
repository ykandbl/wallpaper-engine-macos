/// Immutable snapshot of audio spectrum data for one frame.
/// All arrays are value types. Thread-safe to copy between threads.
public struct WEAudioSpectrumData: Sendable {
    public var audio16: [Float]  // 16 elements, [0.0, 1.0]
    public var audio32: [Float]  // 32 elements, [0.0, 1.0]
    public var audio64: [Float]  // 64 elements, [0.0, 1.0]

    public static let zero = WEAudioSpectrumData(
        audio16: [Float](repeating: 0, count: 16),
        audio32: [Float](repeating: 0, count: 32),
        audio64: [Float](repeating: 0, count: 64)
    )
}
