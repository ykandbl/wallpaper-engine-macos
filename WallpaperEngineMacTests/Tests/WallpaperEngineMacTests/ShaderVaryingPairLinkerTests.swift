import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class ShaderVaryingPairLinkerTests: XCTestCase {
    func testShakeSubsetKeepsCompatibleRawLocations() {
        let vertex = """
        struct main0_out
        {
            float4 v_TexCoord [[user(locn0)]];
            float2 v_Bounds [[user(locn1)]];
            float v_AudioPulse [[user(locn2)]];
            float4 gl_Position [[position]];
        };
        """
        let fragment = """
        struct main0_in
        {
            float4 v_TexCoord [[user(locn0)]];
            float v_AudioPulse [[user(locn2)]];
        };
        """

        let linked = WEShaderVaryingLinker.link(
            vertexMSL: vertex,
            fragmentMSL: fragment
        )

        XCTAssertFalse(linked.didRelink)
        XCTAssertEqual(linked.vertexMSL, vertex)
        XCTAssertEqual(linked.fragmentMSL, fragment)
        XCTAssertTrue(Self.sharedNamesHaveMatchingLocations(linked))

        // Counterexample for the removed single-stage algorithm: compacting
        // each subset alphabetically moves v_TexCoord to locn2 in vertex but
        // locn1 in fragment, creating the observed Metal user(locn1) error.
        let independentlyCompacted = WEShaderVaryingLinker.Result(
            vertexMSL: Self.compactIndependently(vertex),
            fragmentMSL: Self.compactIndependently(fragment),
            didRelink: true
        )
        XCTAssertFalse(Self.sharedNamesHaveMatchingLocations(independentlyCompacted))
    }

    func testMismatchedStageOrdersKeepVertexCanonicalAndRewriteOnlyFragment() {
        let vertex = """
        struct main0_out
        {
            float2 v_UV [[user(locn0)]];
            float4 v_Color [[user(locn1)]];
            float4 gl_Position [[position]];
        };
        """
        let fragment = """
        struct main0_in
        {
            float4 v_Color [[user(locn0)]];
            float2 v_UV [[user(locn1)]];
        };
        """

        let linked = WEShaderVaryingLinker.link(
            vertexMSL: vertex,
            fragmentMSL: fragment
        )

        XCTAssertTrue(linked.didRelink)
        XCTAssertEqual(linked.vertexMSL, vertex)
        XCTAssertTrue(Self.sharedNamesHaveMatchingLocations(linked))
        XCTAssertEqual(Self.locations(in: linked.vertexMSL)["v_Color"], 1)
        XCTAssertEqual(Self.locations(in: linked.vertexMSL)["v_UV"], 0)
        XCTAssertEqual(Self.locations(in: linked.fragmentMSL)["v_Color"], 1)
        XCTAssertEqual(Self.locations(in: linked.fragmentMSL)["v_UV"], 0)
    }

    func testHolesAndMatrixArrayOccupiedLocationsAreNotCompacted() {
        let vertex = """
        struct main0_out
        {
            float2 v_UV [[user(locn0)]];
            float4x4 v_Transform [[user(locn4)]];
            array<float4, 2> v_Weights [[user(locn8)]];
            float v_Tail [[user(locn12)]];
            float4 gl_Position [[position]];
        };
        """
        let fragment = """
        struct main0_in
        {
            array<float4, 2> v_Weights [[user(locn0)]];
            float v_Tail [[user(locn1)]];
            float4x4 v_Transform [[user(locn2)]];
        };
        """

        let linked = WEShaderVaryingLinker.link(
            vertexMSL: vertex,
            fragmentMSL: fragment
        )

        XCTAssertTrue(linked.didRelink)
        XCTAssertEqual(linked.vertexMSL, vertex)
        XCTAssertEqual(Self.locations(in: linked.fragmentMSL)["v_Transform"], 4)
        XCTAssertEqual(Self.locations(in: linked.fragmentMSL)["v_Weights"], 8)
        XCTAssertEqual(Self.locations(in: linked.fragmentMSL)["v_Tail"], 12)
        XCTAssertFalse(linked.fragmentMSL.contains("WE_LINK_PLACEHOLDER"))
    }

    func testNarrowProducerOnlySuppliesExplicitlyReadComponents() {
        let vertex = "float2 coord [[user(locn3)]];"
        let fragment = """
        struct main0_in {
            float4 coord [[user(locn0)]];
        };
        fragment float4 main0(main0_in args [[stage_in]]) {
            return float4(args.coord.xy, args.coord.x, args.coord.y);
        }
        """
        let result = WEShaderVaryingLinker.link(vertexMSL: vertex, fragmentMSL: fragment)
        XCTAssertTrue(result.didRelink)
        XCTAssertEqual(result.vertexMSL, vertex)
        XCTAssertTrue(result.fragmentMSL.contains("float2 coord [[user(locn3)]];"))
        XCTAssertTrue(result.fragmentMSL.contains("args.coord.xy, args.coord.x, args.coord.y"))
        for unsafe in ["args.coord", "args.coord.z", "args.coord.xw", "args.coord[0]"] {
            let source = fragment.replacingOccurrences(of: "args.coord.y)", with: unsafe + ")")
            let rejected = WEShaderVaryingLinker.link(vertexMSL: vertex, fragmentMSL: source)
            XCTAssertFalse(rejected.didRelink)
            XCTAssertEqual(rejected.fragmentMSL, source)
        }
    }

    func testWiderProducerBridgesNarrowFragmentConsumer() {
        let vertex = """
        struct main0_out
        {
            float4 v_TexCoord [[user(locn0)]];
            float4 gl_Position [[position]];
        };
        """
        let fragment = """
        struct main0_in
        {
            float2 v_TexCoord [[user(locn0)]];
        };

        fragment float4 main0(main0_in in [[stage_in]])
        {
            float2 uv = in.v_TexCoord;
            float x = in.v_TexCoord.x;
            return float4(uv, x, 1.0);
        }
        """

        let linked = WEShaderVaryingLinker.link(
            vertexMSL: vertex,
            fragmentMSL: fragment
        )

        XCTAssertTrue(linked.didRelink)
        XCTAssertEqual(linked.vertexMSL, vertex)
        XCTAssertTrue(linked.fragmentMSL.contains(
            "float4 v_TexCoord [[user(locn0)]];"
        ))
        XCTAssertTrue(linked.fragmentMSL.contains(
            "float2 uv = (in.v_TexCoord.xy);"
        ))
        XCTAssertTrue(linked.fragmentMSL.contains(
            "float x = (in.v_TexCoord.xy).x;"
        ))
        XCTAssertFalse(linked.fragmentMSL.contains(
            "float2 v_TexCoord [[user(locn0)]];"
        ))
    }

    func testSameNameWithIncompatibleBaseTypeIsNotGuessed() {
        let vertex = "float4 v_Color [[user(locn7)]];"
        let fragment = "int3 v_Color [[user(locn1)]];"

        let linked = WEShaderVaryingLinker.link(
            vertexMSL: vertex,
            fragmentMSL: fragment
        )

        XCTAssertFalse(linked.didRelink)
        XCTAssertEqual(linked.vertexMSL, vertex)
        XCTAssertEqual(linked.fragmentMSL, fragment)
    }

    func testFragmentOnlyFieldsRemainByteIdenticalWhileSharedFieldMoves() {
        let vertex = """
        float2 shared [[user(locn5)]];
        """
        let fragment = """
        float fragmentOnly [[user(locn2)]];
        float2 shared [[user(locn0)]];
        """

        let linked = WEShaderVaryingLinker.link(
            vertexMSL: vertex,
            fragmentMSL: fragment
        )

        XCTAssertEqual(linked.vertexMSL, vertex)
        XCTAssertTrue(linked.fragmentMSL.contains(
            "float fragmentOnly [[user(locn2)]];"
        ))
        XCTAssertTrue(linked.fragmentMSL.contains(
            "float2 shared [[user(locn5)]];"
        ))
    }

    func testAlreadyLinkedPairAndNoVaryingPairAreByteIdentical() {
        let alignedVertex = "float2 v_UV [[user(locn3)]];"
        let alignedFragment = "float2 v_UV [[user(locn3)]];"
        let aligned = WEShaderVaryingLinker.link(
            vertexMSL: alignedVertex,
            fragmentMSL: alignedFragment
        )
        XCTAssertFalse(aligned.didRelink)
        XCTAssertEqual(aligned.vertexMSL, alignedVertex)
        XCTAssertEqual(aligned.fragmentMSL, alignedFragment)

        let noVaryingVertex = "vertex float4 main0() { return 0; }"
        let noVaryingFragment = "fragment float4 main0() { return 0; }"
        let noVarying = WEShaderVaryingLinker.link(
            vertexMSL: noVaryingVertex,
            fragmentMSL: noVaryingFragment
        )
        XCTAssertFalse(noVarying.didRelink)
        XCTAssertEqual(noVarying.vertexMSL, noVaryingVertex)
        XCTAssertEqual(noVarying.fragmentMSL, noVaryingFragment)
    }

    private static func sharedNamesHaveMatchingLocations(
        _ pair: WEShaderVaryingLinker.Result
    ) -> Bool {
        let vertex = locations(in: pair.vertexMSL)
        let fragment = locations(in: pair.fragmentMSL)
        let vertexTypes = types(in: pair.vertexMSL)
        let fragmentTypes = types(in: pair.fragmentMSL)
        return fragment.allSatisfy { name, location in
            guard let vertexLocation = vertex[name] else { return true }
            return vertexLocation == location && vertexTypes[name] == fragmentTypes[name]
        }
    }

    private static func locations(in msl: String) -> [String: Int] {
        var result: [String: Int] = [:]
        for line in msl.components(separatedBy: "\n") {
            guard let annotation = line.range(of: "[[user(locn") else { continue }
            let declaration = line[..<annotation.lowerBound]
                .trimmingCharacters(in: .whitespaces)
            guard let name = declaration.split(whereSeparator: { $0.isWhitespace }).last,
                  let end = line[annotation.upperBound...].firstIndex(of: ")"),
                  let location = Int(line[annotation.upperBound..<end]) else { continue }
            result[String(name)] = location
        }
        return result
    }

    private static func types(in msl: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in msl.components(separatedBy: "\n") {
            guard let annotation = line.range(of: "[[user(locn") else { continue }
            let declaration = line[..<annotation.lowerBound]
                .trimmingCharacters(in: .whitespaces)
                .split(whereSeparator: { $0.isWhitespace })
            guard declaration.count >= 2 else { continue }
            result[String(declaration[declaration.count - 1])] =
                String(declaration[declaration.count - 2])
        }
        return result
    }

    /// Mirrors the previous per-stage alphabetical compaction solely to make
    /// the concrete regression observable in this test.
    private static func compactIndependently(_ msl: String) -> String {
        let existing = locations(in: msl)
        let mapping = Dictionary(
            uniqueKeysWithValues: existing.keys.sorted().enumerated().map {
                ($0.element, $0.offset)
            }
        )
        var result = msl
        for (index, item) in existing.sorted(by: { $0.key < $1.key }).enumerated() {
            let old = "\(item.key) [[user(locn\(item.value))]]"
            let placeholder = "\(item.key) [[user(TEST_PLACEHOLDER_\(index))]]"
            result = result.replacingOccurrences(of: old, with: placeholder)
        }
        for (index, item) in existing.sorted(by: { $0.key < $1.key }).enumerated() {
            let placeholder = "\(item.key) [[user(TEST_PLACEHOLDER_\(index))]]"
            let replacement = "\(item.key) [[user(locn\(mapping[item.key]!))]]"
            result = result.replacingOccurrences(of: placeholder, with: replacement)
        }
        return result
    }
}
