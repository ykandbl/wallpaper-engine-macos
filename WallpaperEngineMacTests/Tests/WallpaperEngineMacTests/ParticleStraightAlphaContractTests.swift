//
//  ParticleStraightAlphaContractTests.swift
//  WallpaperEngineMacTests
//
//  Regression guard for the particle shader/blend alpha contract.
//


import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class ParticleStraightAlphaContractTests: XCTestCase {

    func test_additiveParticleFragment_keepsStraightAlpha() throws {
        // Additive materials apply source alpha in the fixed-function blend
        // stage, so the fragment shader must not premultiply RGB first.
        XCTAssertEqual(WEBlendMode.additive.sourceRGB, .sourceAlpha)

        let testFile = URL(fileURLWithPath: #filePath)
        let repositoryRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let pipelineURL = repositoryRoot
            .appendingPathComponent("Wallpaper Engine for macOS")
            .appendingPathComponent("Services/Scene/Particles/WEParticlePipeline.swift")
        let source = try String(contentsOf: pipelineURL, encoding: .utf8)

        guard let fragmentStart = source.range(
            of: "fragment float4 we_particle_fragment("
        ), let fragmentEnd = source.range(
            of: "\n    }\n    \"\"\"",
            range: fragmentStart.lowerBound..<source.endIndex
        ) else {
            return XCTFail("Unable to isolate non-refract particle fragment source")
        }

        let fragment = source[fragmentStart.lowerBound..<fragmentEnd.upperBound]
        XCTAssertTrue(fragment.contains("return result;"))
        XCTAssertFalse(
            fragment.contains("result.rgb *= result.a"),
            "sourceAlpha blending plus shader premultiplication squares subtle particle alpha"
        )
    }
}
