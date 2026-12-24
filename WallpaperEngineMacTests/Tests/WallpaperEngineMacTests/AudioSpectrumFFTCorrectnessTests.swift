import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class AudioSpectrumFFTCorrectnessTests: XCTestCase {
    private let sampleCount = 1024

    func testReducedBandsUseOfficialNativeAdjacentMaxPooling() {
        let audio64 = (0..<64).map { index -> Float in
            switch index % 4 {
            case 0: return Float(index) / 100
            case 1: return Float(index + 20) / 100
            case 2: return Float(index + 10) / 100
            default: return Float(index) / 100
            }
        }

        let spectrum = makeSpectrumData(fromAudio64: audio64)

        XCTAssertEqual(spectrum.audio64, audio64)
        for band in 0..<32 {
            XCTAssertEqual(
                spectrum.audio32[band],
                max(audio64[band * 2], audio64[band * 2 + 1]),
                accuracy: 0.000_001
            )
        }
        for band in 0..<16 {
            XCTAssertEqual(
                spectrum.audio16[band],
                max(spectrum.audio32[band * 2], spectrum.audio32[band * 2 + 1]),
                accuracy: 0.000_001
            )
        }
    }

    func testNyquistPackingDoesNotPolluteDCBand() {
        let dcSamples = [Float](repeating: 0.01, count: sampleCount)
        let dcSpectrum = computeSpectrumBands(samples: dcSamples)
        XCTAssertGreaterThan(dcSpectrum.audio64[0], 0)

        // Alternating samples contain only the Nyquist frequency. vDSP packs
        // that value into imagPart[0], alongside the DC bin in realPart[0].
        let nyquistSamples = (0..<sampleCount).map { index -> Float in
            index.isMultiple(of: 2) ? 1 : -1
        }
        let nyquistSpectrum = computeSpectrumBands(samples: nyquistSamples)

        XCTAssertEqual(nyquistSpectrum.audio64.max() ?? -1, 0, accuracy: 0.000_001)
        XCTAssertEqual(nyquistSpectrum.audio32.max() ?? -1, 0, accuracy: 0.000_001)
        XCTAssertEqual(nyquistSpectrum.audio16.max() ?? -1, 0, accuracy: 0.000_001)
    }

    func testForwardRealFFTUsesConventionalHalfAmplitudeScaling() {
        let amplitude: Float = 0.25
        let fftBin = 2
        let samples = (0..<sampleCount).map { index -> Float in
            amplitude * cos(
                2 * Float.pi * Float(fftBin) * Float(index) / Float(sampleCount)
            )
        }

        let spectrum = computeSpectrumBands(samples: samples)

        // A real cosine contributes N*A/2 to each of its two conjugate DFT
        // bins. vDSP_zrip reports twice that value, so the production 0.5
        // correction must recover this conventional coefficient.
        let conventionalCoefficient = Float(sampleCount) * amplitude / 2
        let magnitude = conventionalCoefficient * conventionalCoefficient
        let logMagnitude: Float = 0.35 * log10(magnitude)
        let band = 1 // computeSpectrumBands samples FFT index band * 2.
        let weight = Float(
            2.0 - exp(Double((1.0 - Float(band) / 63.0) - 0.5))
        )
        let expected = min(1, max(0, logMagnitude * weight))

        XCTAssertEqual(spectrum.audio64[band], expected, accuracy: 0.000_01)
    }

    func testInputVolumeCalibrationClampsAndUsesPercentGain() {
        XCTAssertEqual(
            WEAudioSpectrumCalibration.clampedInputVolumePercent(-1),
            0
        )
        XCTAssertEqual(
            WEAudioSpectrumCalibration.clampedInputVolumePercent(250),
            200
        )
        XCTAssertEqual(
            WEAudioSpectrumCalibration.inputGain(forVolumePercent: 0),
            0,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            WEAudioSpectrumCalibration.inputGain(forVolumePercent: 50),
            0.5,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            WEAudioSpectrumCalibration.inputGain(forVolumePercent: 100),
            1,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            WEAudioSpectrumCalibration.inputGain(forVolumePercent: 250),
            2,
            accuracy: 0.000_001
        )
    }

    func testInputGainIsAppliedBeforeMagnitudeAndLogTransfer() {
        let amplitude: Float = 0.25
        let fftBin = 2
        let samples = (0..<sampleCount).map { index -> Float in
            amplitude * cos(
                2 * Float.pi * Float(fftBin) * Float(index) / Float(sampleCount)
            )
        }

        let unity = computeSpectrumBands(samples: samples, inputGain: 1)
        let half = computeSpectrumBands(samples: samples, inputGain: 0.5)
        let muted = computeSpectrumBands(samples: samples, inputGain: 0)

        let band = 1
        let conventionalCoefficient = Float(sampleCount) * amplitude / 2
        let halfMagnitude = pow(conventionalCoefficient * 0.5, 2)
        let weight = Float(
            2.0 - exp(Double((1.0 - Float(band) / 63.0) - 0.5))
        )
        let expectedHalf = min(
            1,
            max(0, 0.35 * log10(halfMagnitude) * weight)
        )

        XCTAssertEqual(half.audio64[band], expectedHalf, accuracy: 0.000_01)
        XCTAssertLessThan(half.audio64[band], unity.audio64[band])
        XCTAssertEqual(muted.audio64.max() ?? -1, 0, accuracy: 0.000_001)
        XCTAssertEqual(muted.audio32.max() ?? -1, 0, accuracy: 0.000_001)
        XCTAssertEqual(muted.audio16.max() ?? -1, 0, accuracy: 0.000_001)
    }

    func testReusableWorkspaceMatchesStatelessResultsAcrossSignalsAndGains() {
        let workspace = WEAudioSpectrumFFTWorkspace()
        let signals: [[Float]] = [
            [Float](repeating: 0, count: sampleCount),
            (0..<sampleCount).map { index in
                0.25 * cos(2 * .pi * 2 * Float(index) / Float(sampleCount))
            },
            (0..<sampleCount).map { index in
                0.1 * sin(2 * .pi * 37 * Float(index) / Float(sampleCount))
                    + 0.2 * cos(2 * .pi * 8 * Float(index) / Float(sampleCount))
            }
        ]

        for signal in signals {
            for gain: Float in [0, 0.5, 1, 2] {
                let expected = computeSpectrumBands(
                    samples: signal,
                    inputGain: gain
                )
                let actual = workspace.computeSpectrumBands(
                    samples: signal,
                    inputGain: gain
                )
                XCTAssertEqual(actual.audio64, expected.audio64)
                XCTAssertEqual(actual.audio32, expected.audio32)
                XCTAssertEqual(actual.audio16, expected.audio16)
            }
        }
    }

    func testReusableWorkspaceDoesNotLeakPreviousTransformState() {
        let workspace = WEAudioSpectrumFFTWorkspace()
        let signal = (0..<sampleCount).map { index in
            0.5 * cos(2 * .pi * 12 * Float(index) / Float(sampleCount))
        }

        XCTAssertGreaterThan(
            workspace.computeSpectrumBands(samples: signal).audio64.max() ?? 0,
            0
        )

        let silence = workspace.computeSpectrumBands(
            samples: [Float](repeating: 0, count: sampleCount)
        )
        XCTAssertEqual(silence.audio64, WEAudioSpectrumData.zero.audio64)
        XCTAssertEqual(silence.audio32, WEAudioSpectrumData.zero.audio32)
        XCTAssertEqual(silence.audio16, WEAudioSpectrumData.zero.audio16)
    }
}
