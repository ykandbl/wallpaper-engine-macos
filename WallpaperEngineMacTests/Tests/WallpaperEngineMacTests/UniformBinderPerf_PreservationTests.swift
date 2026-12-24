
import XCTest
import Foundation
import simd

final class UniformBinderPerf_PreservationTests: XCTestCase {


    /// Pre-fix production implementation, kept verbatim as a baseline
    /// for byte-level equivalence checking.
    private static func toBytes_reference<T>(_ value: T, size: Int) -> [UInt8] {
        var v = value
        var bytes = [UInt8](repeating: 0, count: size)
        let copySize = min(MemoryLayout<T>.size, size)
        withUnsafeBytes(of: &v) { src in
            for i in 0..<copySize { bytes[i] = src[i] }
        }
        return bytes
    }

    /// Step 1 candidate implementation (memcpy replaces generic byte
    /// loop). Returns `[UInt8]` exactly as the reference does so the
    /// property `reference(value, size) == optimized(value, size)`
    /// can be asserted directly.
    private static func toBytes_optimized_step1<T>(_ value: T, size: Int) -> [UInt8] {
        var v = value
        var bytes = [UInt8](repeating: 0, count: size)
        let copySize = min(MemoryLayout<T>.size, size)
        withUnsafeBytes(of: &v) { (src: UnsafeRawBufferPointer) -> Void in
            bytes.withUnsafeMutableBufferPointer { (dst: inout UnsafeMutableBufferPointer<UInt8>) -> Void in
                _ = memcpy(dst.baseAddress!, src.baseAddress!, copySize)
            }
        }
        return bytes
    }

    // MARK: - Per-type byte-equivalence helper
    //
    // `forAllXCT` doesn't carry the static type `T` through the
    // closure, so we factor the per-type assertion out. Each call site
    // builds a generator for `(value, size)` and threads the value
    // through both helpers with the same `T`.

    private func assertBytesEqual<T>(
        _ value: T,
        size: Int,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        let reference = Self.toBytes_reference(value, size: size)
        let optimized = Self.toBytes_optimized_step1(value, size: size)
        XCTAssertEqual(
            reference, optimized,
            """
            toBytes byte mismatch:
              type      = \(T.self)
              size      = \(size)
              T size    = \(MemoryLayout<T>.size)
              reference = \(reference)
              optimized = \(optimized)
            """,
            file: file, line: line
        )
    }

    // MARK: - Property 1: Bug Condition — toBytes Byte-Level Equivalence
    //
    // ∀ uniform type T ∈ {Float, SIMD2<Float>, SIMD3<Float>,
    //                     SIMD4<Float>, simd_float4x4, Int32, Bool}
    // ∀ size ∈ [4...128] (covers exact, zero-fill tail, and truncation cases),
    //   toBytes_reference(value, size) == toBytes_optimized_step1(value, size).
    //
    // The size range deliberately exceeds `MemoryLayout<T>.size` for
    // the smaller types (zero-fill tail) and stays below
    // `MemoryLayout<simd_float4x4>.size = 64` for some samples
    // (truncation). The combined coverage exercises every clause of
    // `let copySize = min(MemoryLayout<T>.size, size)`.
    //
    // Iterations: 200 per type to give the property test enough
    // signal across the random `(value, size)` space (design.md
    // §"Property-Based Tests", task 1 spec).

    /// Validates: Requirements 2.4, 3.1, 3.5 (Float)
    func test_property01_floatBytesEquivalent() {
        let gen = Gen<Float>.float
            .zip(Gen<Int>.int(in: 4...128))
        forAllXCT(gen, iterations: 200) { (value, size) in
            self.assertBytesEqual(value, size: size)
        }
    }

    /// Validates: Requirements 2.4, 3.1, 3.5 (SIMD2<Float>)
    func test_property01_simd2FloatBytesEquivalent() {
        let gen = Gen<SIMD2<Float>>.simd2Float
            .zip(Gen<Int>.int(in: 4...128))
        forAllXCT(gen, iterations: 200) { (value, size) in
            self.assertBytesEqual(value, size: size)
        }
    }

    /// Validates: Requirements 2.4, 3.1, 3.5 (SIMD3<Float>)
    func test_property01_simd3FloatBytesEquivalent() {
        let gen = Gen<SIMD3<Float>>.simd3Float
            .zip(Gen<Int>.int(in: 4...128))
        forAllXCT(gen, iterations: 200) { (value, size) in
            self.assertBytesEqual(value, size: size)
        }
    }

    /// Validates: Requirements 2.4, 3.1, 3.5 (SIMD4<Float>)
    func test_property01_simd4FloatBytesEquivalent() {
        let gen = Gen<SIMD4<Float>>.simd4Float
            .zip(Gen<Int>.int(in: 4...128))
        forAllXCT(gen, iterations: 200) { (value, size) in
            self.assertBytesEqual(value, size: size)
        }
    }

    /// Validates: Requirements 2.4, 3.1, 3.5 (simd_float4x4)
    func test_property01_simdFloat4x4BytesEquivalent() {
        // Mix sizes that span 16 (truncation), 64 (exact), and 128
        // (zero-fill tail) to exercise every `copySize` branch.
        let gen = Gen<simd_float4x4>.float4x4
            .zip(Gen<Int>.int(in: 16...128))
        forAllXCT(gen, iterations: 200) { (value, size) in
            self.assertBytesEqual(value, size: size)
        }
    }

    /// Validates: Requirements 2.4, 3.1, 3.5 (Int32)
    func test_property01_int32BytesEquivalent() {
        let gen = Gen<Int32>.int32
            .zip(Gen<Int>.int(in: 4...128))
        forAllXCT(gen, iterations: 200) { (value, size) in
            self.assertBytesEqual(value, size: size)
        }
    }

    /// Validates: Requirements 2.4, 3.1, 3.5 (Bool)
    func test_property01_boolBytesEquivalent() {
        let gen = Gen<Bool>.bool
            .zip(Gen<Int>.int(in: 4...128))
        forAllXCT(gen, iterations: 200) { (value, size) in
            self.assertBytesEqual(value, size: size)
        }
    }


    private func assertDirectBytesEqual<T>(
        _ value: T,
        size: Int,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        let copySize = Swift.min(MemoryLayout<T>.size, size)
        let reference = Self.toBytes_reference(value, size: size)
        var v = value
        let directHead: [UInt8] = withUnsafeBytes(of: &v) { src in
            Array(src.prefix(copySize))
        }
        let referenceHead = Array(reference.prefix(copySize))
        XCTAssertEqual(
            referenceHead, directHead,
            """
            direct withUnsafeBytes head differs from toBytes_reference head:
              type           = \(T.self)
              size           = \(size)
              copySize       = \(copySize)
              reference head = \(referenceHead)
              direct head    = \(directHead)
            """,
            file: file, line: line
        )
    }

    /// Validates: Requirements 2.5, 3.1, 3.7 (Step 2 direct path).
    ///
    /// Confirms `withUnsafeBytes(of: &value)` produces the same bytes
    /// as the reference implementation for the leading
    /// `min(size, MemoryLayout<T>.size)` byte window — i.e. the
    /// window that `setFragmentBytes(_:length: size)` will read.
    func test_property01_directBytesMatchReferenceHead() {
        // Only the dominant types are sampled here; covers every
        // numeric / vector / matrix shape used by `standardUniformBytes`.
        let floatGen = Gen<Float>.float
            .zip(Gen<Int>.int(in: 4...32))
            .map { (FloatBox($0.0), $0.1) }
        let simd4Gen = Gen<SIMD4<Float>>.simd4Float
            .zip(Gen<Int>.int(in: 16...64))
            .map { (Simd4Box($0.0), $0.1) }
        let mat4Gen = Gen<simd_float4x4>.float4x4
            .zip(Gen<Int>.int(in: 64...128))
            .map { (Mat4Box($0.0), $0.1) }

        forAllXCT(floatGen, iterations: 200) { (boxed, size) in
            self.assertDirectBytesEqual(boxed.value, size: size)
        }
        forAllXCT(simd4Gen, iterations: 200) { (boxed, size) in
            self.assertDirectBytesEqual(boxed.value, size: size)
        }
        forAllXCT(mat4Gen, iterations: 200) { (boxed, size) in
            self.assertDirectBytesEqual(boxed.value, size: size)
        }
    }

    // MARK: - Known-value sanity checks (unit tests beside the PBT)
    //
    // Float(1.0) bit pattern in IEEE-754 little-endian is
    //   0x00 0x00 0x80 0x3F
    // (mantissa 0x000000, exponent 127 → 0x3F80_0000 → reversed in LE).
    // These pin the implementation to the actual bit layout the GPU
    // expects so a regression in either helper would surface here.

    /// Validates: Requirements 2.4, 3.1 (known Float bytes)
    func test_knownValue_float1_0_littleEndian() {
        let bytes = Self.toBytes_optimized_step1(Float(1.0), size: 4)
        XCTAssertEqual(bytes, [0x00, 0x00, 0x80, 0x3F])
    }

    /// Validates: Requirements 2.4, 3.1 (known Float bytes via reference)
    func test_knownValue_float1_0_referenceMatches() {
        let bytes = Self.toBytes_reference(Float(1.0), size: 4)
        XCTAssertEqual(bytes, [0x00, 0x00, 0x80, 0x3F])
    }

    /// Validates: Requirements 2.4, 3.1 (zero-fill tail)
    func test_zeroFillTail_floatIn16ByteSlot() {
        // Float occupies 4 bytes; the remaining 12 bytes of a 16-byte
        // uniform slot must be zero-padded.
        let bytes = Self.toBytes_optimized_step1(Float(1.0), size: 16)
        XCTAssertEqual(bytes.count, 16)
        XCTAssertEqual(Array(bytes.prefix(4)), [0x00, 0x00, 0x80, 0x3F])
        XCTAssertEqual(Array(bytes.suffix(12)), [UInt8](repeating: 0, count: 12))
    }

    /// Validates: Requirements 2.4, 3.1 (truncation)
    func test_truncation_simdFloat4x4InEightByteSlot() {
        // simd_float4x4 occupies 64 bytes; if a caller asks for 8
        // bytes only, the result is the first 8 bytes of the matrix.
        let m = simd_float4x4(diagonal: SIMD4<Float>(1, 2, 3, 4))
        let bytes = Self.toBytes_optimized_step1(m, size: 8)
        var mCopy = m
        let expected: [UInt8] = withUnsafeBytes(of: &mCopy) { src in
            Array(src.prefix(8))
        }
        XCTAssertEqual(bytes, expected)
    }


    /// Reference implementation — verbatim mirror of
    /// `WEUniformBinder.audioSpectrumBytesForUBO` (~lines 403-437),
    /// inner copy via the generic byte loop:
    ///   `for j in 0..<4 { bytes[offset + j] = src[j] }`.
    /// Kept as the byte-equivalence baseline.
    private static func audioSpectrumBytesForUBO_reference(
        values: [Float],
        arrayLength: Int,
        arrayStride: Int,
        totalSize: Int
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: totalSize)
        let stride = arrayStride > 0 ? arrayStride : 16
        for (i, val) in values.prefix(arrayLength).enumerated() {
            var f = val
            let offset = i * stride
            guard offset + 4 <= bytes.count else { break }
            withUnsafeBytes(of: &f) { src in
                for j in 0..<4 { bytes[offset + j] = src[j] }
            }
        }
        return bytes
    }

    /// Optimized candidate — same packing contract, inner copy via
    /// `memcpy(dst + offset, src, 4)`. Mirrors the Step 1 technique
    /// applied to the audio spectrum path. If/when the production
    /// path is rewritten, this is the shape it should take.
    private static func audioSpectrumBytesForUBO_optimized(
        values: [Float],
        arrayLength: Int,
        arrayStride: Int,
        totalSize: Int
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: totalSize)
        let stride = arrayStride > 0 ? arrayStride : 16
        for (i, val) in values.prefix(arrayLength).enumerated() {
            var f = val
            let offset = i * stride
            guard offset + 4 <= bytes.count else { break }
            withUnsafeBytes(of: &f) { src in
                bytes.withUnsafeMutableBufferPointer { dst in
                    _ = memcpy(dst.baseAddress!.advanced(by: offset),
                               src.baseAddress!, 4)
                }
            }
        }
        return bytes
    }

    /// Helper that asserts reference/optimized output byte-equality
    /// for one `(values, arrayLength)` pair at std140 stride 16.
    private func assertAudioSpectrumBytesEqual(
        values: [Float],
        arrayLength: Int,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        let stride = 16
        let totalSize = arrayLength * stride
        let reference = Self.audioSpectrumBytesForUBO_reference(
            values: values, arrayLength: arrayLength,
            arrayStride: stride, totalSize: totalSize
        )
        let optimized = Self.audioSpectrumBytesForUBO_optimized(
            values: values, arrayLength: arrayLength,
            arrayStride: stride, totalSize: totalSize
        )
        XCTAssertEqual(reference.count, totalSize, file: file, line: line)
        XCTAssertEqual(
            reference, optimized,
            """
            audioSpectrumBytesForUBO byte mismatch:
              arrayLength = \(arrayLength)
              stride      = \(stride)
              totalSize   = \(totalSize)
              valuesCount = \(values.count)
            """,
            file: file, line: line
        )
    }

    // MARK: - Property 2: audio spectrum byte equivalence at std140 stride

    /// Validates: Requirements 3.1, 3.5 (audio16 — std140 vec4 stride)
    func test_property02_audioSpectrum16BytesEquivalent() {
        let valuesGen = Gen<[Float]>.array(
            of: Gen<Float>.float, length: 16...16
        )
        forAllXCT(valuesGen, iterations: 100) { values in
            self.assertAudioSpectrumBytesEqual(values: values, arrayLength: 16)
        }
    }

    /// Validates: Requirements 3.1, 3.5 (audio32 — std140 vec4 stride)
    func test_property02_audioSpectrum32BytesEquivalent() {
        let valuesGen = Gen<[Float]>.array(
            of: Gen<Float>.float, length: 32...32
        )
        forAllXCT(valuesGen, iterations: 100) { values in
            self.assertAudioSpectrumBytesEqual(values: values, arrayLength: 32)
        }
    }

    /// Validates: Requirements 3.1, 3.5 (audio64 — std140 vec4 stride)
    func test_property02_audioSpectrum64BytesEquivalent() {
        let valuesGen = Gen<[Float]>.array(
            of: Gen<Float>.float, length: 64...64
        )
        forAllXCT(valuesGen, iterations: 100) { values in
            self.assertAudioSpectrumBytesEqual(values: values, arrayLength: 64)
        }
    }

    // MARK: - Known-pattern checks for std140 stride packing

    /// Validates: Requirements 3.1, 3.5 (known std140 array layout).
    ///
    /// For input `[1.0, 2.0, ..., 16.0]` at stride=16, slot `i` must
    /// contain the IEEE-754 little-endian bytes of `Float(i+1)` at
    /// offset 0 and zeros at offsets 4..15.
    func test_audioSpectrum16_knownPattern() {
        let arrayLength = 16
        let stride = 16
        let totalSize = arrayLength * stride
        let values: [Float] = (1...arrayLength).map { Float($0) }
        let bytes = Self.audioSpectrumBytesForUBO_optimized(
            values: values, arrayLength: arrayLength,
            arrayStride: stride, totalSize: totalSize
        )
        XCTAssertEqual(bytes.count, totalSize)
        for i in 0..<arrayLength {
            let slotOffset = i * stride
            // Float at offset 0 of the slot.
            var expected = Float(i + 1)
            let expectedFourBytes: [UInt8] = withUnsafeBytes(of: &expected) {
                Array($0)
            }
            let actualHead = Array(bytes[slotOffset..<(slotOffset + 4)])
            XCTAssertEqual(
                actualHead, expectedFourBytes,
                "slot \(i) head mismatch (Float(\(i + 1)) expected)"
            )
            // Zero padding at offsets 4..15.
            let actualTail = Array(bytes[(slotOffset + 4)..<(slotOffset + stride)])
            XCTAssertEqual(
                actualTail, [UInt8](repeating: 0, count: stride - 4),
                "slot \(i) tail must be zero-padded"
            )
        }
    }

    /// Validates: Requirements 3.1, 3.5 (under-fill leaves trailing
    /// slots zero). When fewer values than `arrayLength` are
    /// supplied, the unfilled slots — and the per-slot tails — must
    /// remain all zeros, matching ref `CPass.cpp:673-678` behavior.
    func test_audioSpectrum16_underFillLeavesTrailingZero() {
        let arrayLength = 16
        let stride = 16
        let totalSize = arrayLength * stride
        // Only 4 values provided; slots 4..15 must remain zero.
        let values: [Float] = [10, 20, 30, 40]
        let bytes = Self.audioSpectrumBytesForUBO_optimized(
            values: values, arrayLength: arrayLength,
            arrayStride: stride, totalSize: totalSize
        )
        XCTAssertEqual(bytes.count, totalSize)
        // Slots 0..3 contain the floats with zero tails.
        for i in 0..<values.count {
            let slotOffset = i * stride
            var expected = values[i]
            let expectedFourBytes: [UInt8] = withUnsafeBytes(of: &expected) {
                Array($0)
            }
            XCTAssertEqual(
                Array(bytes[slotOffset..<(slotOffset + 4)]),
                expectedFourBytes
            )
            XCTAssertEqual(
                Array(bytes[(slotOffset + 4)..<(slotOffset + stride)]),
                [UInt8](repeating: 0, count: stride - 4)
            )
        }
        // Slots 4..15 are entirely zero.
        let trailingStart = values.count * stride
        XCTAssertEqual(
            Array(bytes[trailingStart..<totalSize]),
            [UInt8](repeating: 0, count: totalSize - trailingStart)
        )
    }
}

// MARK: - Boxes for direct-bytes property
//
// `forAllXCT` and `Gen.zip` need a single concrete type for the
// closure value; we can't thread an existential `Any` through
// `assertDirectBytesEqual<T>` and keep static `MemoryLayout<T>.size`.
// Tiny single-field boxes give each call site a distinct concrete
// `value: T` so the generic helper specializes correctly.

private struct FloatBox { let value: Float; init(_ v: Float) { self.value = v } }
private struct Simd4Box { let value: SIMD4<Float>; init(_ v: SIMD4<Float>) { self.value = v } }
private struct Mat4Box { let value: simd_float4x4; init(_ v: simd_float4x4) { self.value = v } }

// MARK: - Generators

extension Gen where T == Float {
    /// Float generator covering positive, negative, near-zero, and
    /// large magnitudes. Excludes NaN / infinity since `toBytes` is
    /// purely a byte copy and the reference / optimized implementations
    /// agree bit-exactly on every Float regardless — so dedicating
    /// generator entropy to NaN/Inf adds no signal.
    static var float: Gen<Float> {
        Gen<Float> { rng in
            // Spread across roughly ±10^6 with sub-unit precision.
            let raw = Double.random(in: -1_000_000.0...1_000_000.0, using: &rng)
            return Float(raw)
        }
    }
}

extension Gen where T == SIMD2<Float> {
    static var simd2Float: Gen<SIMD2<Float>> {
        Gen<SIMD2<Float>> { rng in
            SIMD2<Float>(
                Float.random(in: -1_000.0...1_000.0, using: &rng),
                Float.random(in: -1_000.0...1_000.0, using: &rng)
            )
        }
    }
}

extension Gen where T == SIMD3<Float> {
    static var simd3Float: Gen<SIMD3<Float>> {
        Gen<SIMD3<Float>> { rng in
            SIMD3<Float>(
                Float.random(in: -1_000.0...1_000.0, using: &rng),
                Float.random(in: -1_000.0...1_000.0, using: &rng),
                Float.random(in: -1_000.0...1_000.0, using: &rng)
            )
        }
    }
}

extension Gen where T == SIMD4<Float> {
    static var simd4Float: Gen<SIMD4<Float>> {
        Gen<SIMD4<Float>> { rng in
            SIMD4<Float>(
                Float.random(in: -1_000.0...1_000.0, using: &rng),
                Float.random(in: -1_000.0...1_000.0, using: &rng),
                Float.random(in: -1_000.0...1_000.0, using: &rng),
                Float.random(in: -1_000.0...1_000.0, using: &rng)
            )
        }
    }
}

extension Gen where T == simd_float4x4 {
    /// 4×4 matrix with each component uniformly sampled. Plenty of
    /// entropy for byte-equivalence checking; the reference and
    /// optimized helpers don't care about matrix structure (rotation,
    /// projection, etc.) — only bit-pattern fidelity.
    static var float4x4: Gen<simd_float4x4> {
        Gen<simd_float4x4> { rng in
            func col() -> SIMD4<Float> {
                SIMD4<Float>(
                    Float.random(in: -1_000.0...1_000.0, using: &rng),
                    Float.random(in: -1_000.0...1_000.0, using: &rng),
                    Float.random(in: -1_000.0...1_000.0, using: &rng),
                    Float.random(in: -1_000.0...1_000.0, using: &rng)
                )
            }
            return simd_float4x4(col(), col(), col(), col())
        }
    }
}

extension Gen where T == Int32 {
    static var int32: Gen<Int32> {
        Gen<Int32> { rng in
            Int32.random(in: Int32.min...Int32.max, using: &rng)
        }
    }
}
