
import XCTest
import Foundation
import WallpaperEngineMacSourcesUnderTest
import simd

final class WESceneObject_VisibleAlphaPreservationTests: XCTestCase {

    // MARK: - JSON Helpers

    /// Builds a minimal scene-object JSON containing only `id` plus the
    /// caller-supplied raw field literal. All other WESceneObject fields
    /// fall through to their decoder defaults.
    private func minimalObjectJSON(extra: String) -> Data {
        let s = "{\"id\":1,\(extra)}"
        return Data(s.utf8)
    }


    /// Raw `alpha` as a direct JSON Float number decodes byte-identical to
    /// the input Float.
    /// Validates: Requirements 3.3
    func test_P9_directFloat_roundTripsExact() {
        let alphaGen = Gen<Float> { rng in
            // Float(Int) / 100.0 ranges over {-10.00, -9.99, ..., 10.00}.
            // Any finite Float survives the JSON Float->Double->Float round
            // trip losslessly (Float bits are preserved through the wider
            // Double representation), so equality comparison is exact.
            Float(Int.random(in: -1000...1000, using: &rng)) / 100.0
        }
        forAllXCT(alphaGen, iterations: 200) { f in
            let json = self.minimalObjectJSON(extra: "\"alpha\":\(f)")
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(obj.alpha, f, "directFloat(\(f)) must roundtrip exactly")
        }
    }

    /// Raw `alpha` as a direct JSON integer decodes via Float(Int) cast —
    /// v1 path (decode(Float.self) accepts JSON ints).
    /// Validates: Requirements 3.3
    func test_P9_directInt_roundTrips() {
        let intGen = Gen<Int>.int(in: -100...100)
        forAllXCT(intGen, iterations: 200) { i in
            let json = self.minimalObjectJSON(extra: "\"alpha\":\(i)")
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(obj.alpha, Float(i), "directInt(\(i)) must decode as Float(\(i))")
        }
    }

    /// Raw `alpha` as a direct JSON string like "0.8" decodes via
    /// extractFloat .string -> Float(s) — v1 path.
    /// Validates: Requirements 3.3
    func test_P9_directString_roundTrips() {
        let valueGen = Gen<Float> { rng in
            Float(Int.random(in: 0...100, using: &rng)) / 100.0
        }
        forAllXCT(valueGen, iterations: 200) { f in
            // Float.description gives the shortest string that roundtrips
            // to the same Float, so Float(s) == f bit-identically.
            let s = String(f)
            let json = self.minimalObjectJSON(extra: "\"alpha\":\"\(s)\"")
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            let expected = Float(s) ?? 1.0
            XCTAssertEqual(obj.alpha, expected,
                           "directString(\"\(s)\") must decode as Float(\"\(s)\")")
        }
    }

    /// Raw `alpha` as `{"value": <float>}` decodes via extractFloat .object
    /// branch which recurses into dict["value"] — v1 path.
    /// Validates: Requirements 3.3
    func test_P9_wrappedValue_roundTrips() {
        let alphaGen = Gen<Float> { rng in
            Float(Int.random(in: 0...100, using: &rng)) / 100.0
        }
        forAllXCT(alphaGen, iterations: 200) { f in
            let json = self.minimalObjectJSON(extra: "\"alpha\":{\"value\":\(f)}")
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(obj.alpha, f,
                           "wrappedValue({value: \(f)}) must decode as \(f)")
        }
    }

    /// Raw `alpha` as `{"user": <propname>, "value": <float>}` — v1 takes
    /// the inline `value` field (extractFloat ignores the `user` key).
    /// This is preservation for alpha (bugfix.md §3.3) — the user-binding
    /// shape on alpha is NOT the bug condition; it's already handled.
    /// Validates: Requirements 3.3
    func test_P9_userBindingWrappedFloat_takesInlineValue() {
        let inputGen = Gen<(String, Float)> { rng in
            let n = Int.random(in: 0...999, using: &rng)
            let f = Float(Int.random(in: 0...100, using: &rng)) / 100.0
            return ("prop_\(n)", f)
        }
        forAllXCT(inputGen, iterations: 200) { tuple in
            let (name, f) = tuple
            let extra = "\"alpha\":{\"user\":\"\(name)\",\"value\":\(f)}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(obj.alpha, f,
                           "userBinding(propname=\(name), value=\(f)) must decode as \(f)")
        }
    }

    /// Raw `alpha` as `{"value": <float>, "script": "..."}` — v1 takes the
    /// inline `value` field and ignores the script key.
    /// Validates: Requirements 3.3
    func test_P9_wrappedValueWithScript_takesValue() {
        let alphaGen = Gen<Float> { rng in
            Float(Int.random(in: 0...100, using: &rng)) / 100.0
        }
        forAllXCT(alphaGen, iterations: 200) { f in
            let extra = "\"alpha\":{\"value\":\(f),\"script\":\"use strict;\"}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(obj.alpha, f,
                           "{value: \(f), script: ...} must decode as \(f)")
        }
    }


    /// Raw `visible` as a direct JSON bool decodes byte-identical to input.
    /// Validates: Requirements 3.4
    func test_P10_directBool_roundTrips() {
        forAllXCT(Gen<Bool>.bool, iterations: 200) { b in
            let json = self.minimalObjectJSON(extra: "\"visible\":\(b)")
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(obj.visible, b, "directBool(\(b)) must roundtrip")
        }
    }

    /// Raw `visible` as `{"value": <bool>}` decodes via extractBool .object
    /// branch — v1 path.
    /// Validates: Requirements 3.4
    func test_P10_wrappedValueBool_roundTrips() {
        forAllXCT(Gen<Bool>.bool, iterations: 200) { b in
            let json = self.minimalObjectJSON(extra: "\"visible\":{\"value\":\(b)}")
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(obj.visible, b,
                           "wrappedValue({value: \(b)}) must decode as \(b)")
        }
    }

    /// Raw `visible` as `{"value": <bool>, "script": "..."}` — v1 takes the
    /// inline `value` field. Mirrors the script-driven visible shape in
    /// WESceneRoundTripTests.test_objectWithScriptVisible_decodesAsTrue.
    /// Validates: Requirements 3.4
    func test_P10_wrappedValueBoolWithScript_takesValue() {
        forAllXCT(Gen<Bool>.bool, iterations: 200) { b in
            let extra = "\"visible\":{\"value\":\(b),\"script\":\"use strict;\"}"
            let json = self.minimalObjectJSON(extra: extra)
            let obj = try JSONDecoder().decode(WESceneObject.self, from: json)
            XCTAssertEqual(obj.visible, b,
                           "{value: \(b), script: ...} must decode as \(b)")
        }
    }


    /// Integer-valued SIMD3<Float> generator — survives WEVectorParser
    /// %.5f format -> parse roundtrip exactly because integer Floats up to
    /// |10000| are losslessly representable as fixed-point text.
    private static let integerOrigin3Gen: Gen<SIMD3<Float>> = Gen { rng in
        SIMD3<Float>(
            Float(Int.random(in: -10000...10000, using: &rng)),
            Float(Int.random(in: -10000...10000, using: &rng)),
            Float(Int.random(in: -10000...10000, using: &rng))
        )
    }

    private static let integerSize2Gen: Gen<SIMD2<Float>> = Gen { rng in
        SIMD2<Float>(
            Float(Int.random(in: 0...10000, using: &rng)),
            Float(Int.random(in: 0...10000, using: &rng))
        )
    }

    /// Generator for a complete WESceneObject with parent: nil.
    /// All defaulted-on-encode fields (scale=.one, angles=.zero, etc) are
    /// kept at their defaults so the encoder's "skip if default" branches
    /// are exercised. alpha includes 1.0 (encoder-skip) and other values
    /// (encoder-write) to cover both paths.
    private static func makeRandomObjectGen(parentMode: ParentMode) -> Gen<WESceneObject> {
        Gen<WESceneObject> { rng in
            let id = Int.random(in: 1...100_000, using: &rng)
            let visible = Bool.random(using: &rng)
            // alpha ∈ {0.0, 0.25, 0.5, 0.75, 1.0} — exactly representable
            // in Float; 1.0 hits encoder skip branch, others hit encode-Float
            // branch.
            let alpha = Float(Int.random(in: 0...4, using: &rng)) * 0.25
            let origin = integerOrigin3Gen.run(&rng)
            let size = integerSize2Gen.run(&rng)
            let parent: Int?
            switch parentMode {
            case .nilParent:
                parent = nil
            case .nonNilParent:
                parent = Int.random(in: 1...100_000, using: &rng)
            }
            return WESceneObject(
                id: id,
                name: "obj_\(id)",
                origin: origin,
                size: size,
                visible: visible,
                alpha: alpha,
                image: "models/obj_\(id).json",
                parent: parent
            )
        }
    }

    private enum ParentMode {
        case nilParent
        case nonNilParent
    }

    /// Random complete WESceneObject (parent: nil) survives Codable
    /// encode -> decode -> Equatable cycle byte-identically.
    /// Validates: Requirements 3.9
    func test_P15_codableRoundTrip_parentNil() {
        let gen = Self.makeRandomObjectGen(parentMode: .nilParent)
        forAllXCT(gen, iterations: 200) { original in
            let data = try JSONEncoder().encode(original)
            let decoded = try JSONDecoder().decode(WESceneObject.self, from: data)
            XCTAssertEqual(decoded, original,
                           "round-trip must produce byte-identical WESceneObject")
            // Targeted asserts for the bugfix's load-bearing fields.
            XCTAssertEqual(decoded.visible, original.visible)
            XCTAssertEqual(decoded.alpha, original.alpha)
            XCTAssertNil(decoded.parent)
        }
    }

    /// Random complete WESceneObject with parent: <Int> survives the
    /// round-trip; confirms the parent field is wired through encode +
    /// decode and does not leak into / duplicate via the extras path.
    /// Validates: Requirements 3.9
    func test_P15_codableRoundTrip_parentNonNil() {
        let gen = Self.makeRandomObjectGen(parentMode: .nonNilParent)
        forAllXCT(gen, iterations: 200) { original in
            let data = try JSONEncoder().encode(original)
            let decoded = try JSONDecoder().decode(WESceneObject.self, from: data)
            XCTAssertEqual(decoded, original)
            XCTAssertEqual(decoded.parent, original.parent)
            XCTAssertNil(decoded.extras["parent"],
                         "parent must not leak into extras")
        }
    }
}
