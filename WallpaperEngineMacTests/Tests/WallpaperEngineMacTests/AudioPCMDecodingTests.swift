import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class AudioPCMDecodingTests: XCTestCase {
    func testEncodingRecognitionRejectsUnsupportedLayouts() {
        XCTAssertEqual(
            WEPCMEncoding(isFloat: true, isSignedInteger: false, bitsPerChannel: 32),
            .float32
        )
        XCTAssertEqual(
            WEPCMEncoding(isFloat: false, isSignedInteger: true, bitsPerChannel: 24),
            .signedInteger24
        )
        XCTAssertNil(
            WEPCMEncoding(isFloat: false, isSignedInteger: false, bitsPerChannel: 16)
        )
    }

    func testFloatAndIntegerSamplesNormalizeToExpectedRange() {
        var floatValue: Float = -0.25
        let decodedFloat = withUnsafeBytes(of: &floatValue) { bytes in
            decodeNormalizedPCMSample(
                from: bytes.baseAddress!, byteOffset: 0, encoding: .float32
            )
        }
        XCTAssertEqual(decodedFloat, -0.25, accuracy: 0.000_001)

        var int16Value = Int16.max.littleEndian
        let decodedInt16 = withUnsafeBytes(of: &int16Value) { bytes in
            decodeNormalizedPCMSample(
                from: bytes.baseAddress!, byteOffset: 0, encoding: .signedInteger16
            )
        }
        XCTAssertEqual(decodedInt16, Float(Int16.max) / 32_768, accuracy: 0.000_001)
    }

    func testPackedSigned24BitSignExtension() {
        let negativeFullScale: [UInt8] = [0x00, 0x00, 0x80]
        let decoded = negativeFullScale.withUnsafeBytes { bytes in
            decodeNormalizedPCMSample(
                from: bytes.baseAddress!, byteOffset: 0, encoding: .signedInteger24
            )
        }
        XCTAssertEqual(decoded, -1, accuracy: 0.000_001)
    }

    func testNonFiniteFloatIsSilenceAndOvershootIsClamped() {
        var nan = Float.nan
        let decodedNaN = withUnsafeBytes(of: &nan) { bytes in
            decodeNormalizedPCMSample(
                from: bytes.baseAddress!, byteOffset: 0, encoding: .float32
            )
        }
        XCTAssertEqual(decodedNaN, 0)

        var overshoot: Float = 2.5
        let decodedOvershoot = withUnsafeBytes(of: &overshoot) { bytes in
            decodeNormalizedPCMSample(
                from: bytes.baseAddress!, byteOffset: 0, encoding: .float32
            )
        }
        XCTAssertEqual(decodedOvershoot, 1)
    }
}
