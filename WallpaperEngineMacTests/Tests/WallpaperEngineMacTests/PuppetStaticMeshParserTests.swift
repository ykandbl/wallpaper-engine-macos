import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class PuppetStaticMeshParserTests: XCTestCase {
    func testParsesMDLV23SkinMeshIntoPositionsUVsAndTriangles() throws {
        let vertices: [(SIMD3<Float>, SIMD2<Float>)] = [
            (SIMD3(-10, -20, 0), SIMD2(0.1, 0.2)),
            (SIMD3(30, -20, 0), SIMD2(0.8, 0.2)),
            (SIMD3(5, 40, 0), SIMD2(0.5, 0.9)),
        ]
        let data = makeMDLV23(vertices: vertices, indices: [0, 1, 2])

        let mesh = try WEPuppetStaticMeshParser.parse(data)

        XCTAssertEqual(mesh.vertices.count, 3)
        XCTAssertEqual(mesh.vertices[0].position, SIMD3(-10, -20, 0))
        XCTAssertEqual(mesh.vertices[2].texCoord, SIMD2(0.5, 0.9))
        XCTAssertEqual(mesh.indices, [0, 1, 2])
    }

    func testRejectsUnsupportedVersion() {
        var data = makeMDLV23(vertices: [(SIMD3.zero, SIMD2.zero)], indices: [0, 0, 0])
        data.replaceSubrange(0..<8, with: Data("MDLV0022".utf8))
        XCTAssertThrowsError(try WEPuppetStaticMeshParser.parse(data)) { error in
            XCTAssertEqual(error as? WEPuppetStaticMeshError, .unsupportedVersion("MDLV0022"))
        }
    }

    func testRejectsMissingPrimaryUV() {
        let data = makeMDLV23(
            vertices: [(SIMD3.zero, SIMD2.zero)],
            indices: [0, 0, 0],
            meshFlag: 0x0180_0000
        )
        XCTAssertThrowsError(try WEPuppetStaticMeshParser.parse(data)) { error in
            XCTAssertEqual(error as? WEPuppetStaticMeshError, .missingPrimaryUV)
        }
    }

    func testRejectsOutOfRangeIndex() {
        let data = makeMDLV23(
            vertices: [(SIMD3.zero, SIMD2.zero)],
            indices: [0, 1, 0]
        )
        XCTAssertThrowsError(try WEPuppetStaticMeshParser.parse(data)) { error in
            XCTAssertEqual(error as? WEPuppetStaticMeshError, .indexOutOfRange(1))
        }
    }

    func testRejectsTruncatedData() {
        let full = makeMDLV23(vertices: [(SIMD3.zero, SIMD2.zero)], indices: [0, 0, 0])
        XCTAssertThrowsError(try WEPuppetStaticMeshParser.parse(full.dropLast())) { error in
            XCTAssertEqual(error as? WEPuppetStaticMeshError, .truncated)
        }
    }

    func testStaticScenePartsUseIndependentVerticesAndMaterialPaths() throws {
        let file = makeStaticParts()
        let parts = try WEPuppetStaticMeshParser.staticParts(file)
        XCTAssertEqual(parts.map(\.material), ["materials/p0.json", "materials/p1.json"])
        XCTAssertEqual(parts.map { $0.vertices.count }, [144, 144])
        XCTAssertEqual(parts.map { $0.indices.count }, [6, 6])
        let sliced = (Data([9, 8]) + file).dropFirst(2)
        XCTAssertEqual(try WEPuppetStaticMeshParser.staticParts(sliced).count, 2)
        XCTAssertThrowsError(try WEPuppetStaticMeshParser.parse(file))
    }

    func testStaticScenePartsRejectMalformedStreams() {
        let valid = makeStaticParts()
        for end in 0..<valid.count {
            XCTAssertThrowsError(try WEPuppetStaticMeshParser.staticParts(valid.prefix(end)))
        }
        for invalid in [makeStaticParts(lastIndex: 3), makeStaticParts(count: 0),
                        makeStaticParts(count: 129), makeStaticParts(value: .nan),
                        makeStaticParts(materialPrefix: "materials/../"), valid + Data([1])] {
            XCTAssertThrowsError(try WEPuppetStaticMeshParser.staticParts(invalid))
        }
    }

    func testPerspectiveModelParticipatesInTransformGraph() throws {
        let data = Data(#"{"id":7,"model":"models/sample.mdl","origin":"1 2 3"}"#.utf8)
        let object = try JSONDecoder().decode(WESceneObject.self, from: data)
        let result = SceneObjectParentResolver.resolve(objects: [object])
        let matrix = try XCTUnwrap(result.modelMatricesByID[7])
        XCTAssertEqual(matrix.columns.3, SIMD4<Float>(1, 2, 3, 1))
    }

    private func makeStaticParts(
        lastIndex: UInt16 = 2, count: UInt32 = 2, value: Float = 1,
        materialPrefix: String = "materials/"
    ) -> Data {
        var data = Data("MDLV0023\0".utf8)
        for v: UInt32 in [15, 1, count] { append(v, to: &data) }
        for i in 0..<min(2, count) {
            data.append(Data("\(materialPrefix)p\(i).json\0".utf8))
            append(UInt32(0), to: &data)
            data.append(Data(repeating: 0, count: 24))
            append(UInt32(15), to: &data)
            append(UInt32(144), to: &data)
            for _ in 0..<36 { append(value, to: &data) }
            append(UInt32(6), to: &data)
            for index: UInt16 in [0, 1, lastIndex] { append(index, to: &data) }
            data.append(Data(repeating: 0, count: 6))
        }
        data.append(0)
        return data
    }

    private func makeMDLV23(
        vertices: [(SIMD3<Float>, SIMD2<Float>)],
        indices: [UInt16],
        meshFlag: UInt32 = 0x0180_0008
    ) -> Data {
        var data = Data("MDLV0023\0".utf8)
        append(UInt32(0x0180_0009), to: &data)
        append(UInt32(1), to: &data)
        append(UInt32(1), to: &data)
        data.append(Data("materials/test.json\0".utf8))
        append(UInt32(0), to: &data)
        for value: Float in [0, 0, 0, 1, 1, 1] { append(value, to: &data) }
        append(meshFlag, to: &data)

        let hasUV = meshFlag & 0x28 != 0
        let stride = 12 + 16 + 16 + (hasUV ? 8 : 0)
        append(UInt32(vertices.count * stride), to: &data)
        for (position, uv) in vertices {
            append(position.x, to: &data)
            append(position.y, to: &data)
            append(position.z, to: &data)
            for value: UInt32 in [0, 0, 0, 0] { append(value, to: &data) }
            for value: Float in [1, 0, 0, 0] { append(value, to: &data) }
            if hasUV {
                append(uv.x, to: &data)
                append(uv.y, to: &data)
            }
        }
        append(UInt32(indices.count * 2), to: &data)
        for index in indices { append(index, to: &data) }
        return data
    }

    private func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private func append(_ value: Float, to data: inout Data) {
        append(value.bitPattern, to: &data)
    }
}
