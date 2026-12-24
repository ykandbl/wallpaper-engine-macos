
import XCTest
import Foundation

final class SceneVolumeUserBinding_PreservationTests: XCTestCase {

    // MARK: - Test-only mirrors of production helpers

    /// Test-only mirror of WESceneSettingValue. Production type lives in
    /// the Xcode app target; we replicate just enough cases to exercise
    /// the decode-or-wrapped paths.
    private indirect enum TestSettingValue: Decodable {
        case bool(Bool)
        case int(Int)
        case double(Double)
        case string(String)
        case object([String: TestSettingValue])

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let b = try? c.decode(Bool.self) { self = .bool(b); return }
            if let i = try? c.decode(Int.self) { self = .int(i); return }
            if let d = try? c.decode(Double.self) { self = .double(d); return }
            if let s = try? c.decode(String.self) { self = .string(s); return }
            if let o = try? c.decode([String: TestSettingValue].self) {
                self = .object(o); return
            }
            throw DecodingError.typeMismatch(
                TestSettingValue.self,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Unsupported TestSettingValue"
                )
            )
        }
    }

    /// Test-only mirror of `WESceneObject.decodeFloatOrWrapped` (line
    /// 240-251 verbatim, retyped against TestSettingValue).
    private static func decodeFloatOrWrapped<K: CodingKey>(
        from c: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> Float? {
        if let v = try? c.decodeIfPresent(Float.self, forKey: key) {
            return v
        }
        if let val = try? c.decodeIfPresent(TestSettingValue.self, forKey: key) {
            return Self.extractFloat(from: val)
        }
        return nil
    }

    /// Test-only mirror of `WESceneObject.extractFloat` (line ~280
    /// verbatim, retyped against TestSettingValue). Recursive on the
    /// `value` field of object envelopes.
    private static func extractFloat(from value: TestSettingValue) -> Float? {
        switch value {
        case .double(let d): return Float(d)
        case .int(let i): return Float(i)
        case .string(let s): return Float(s)
        case .object(let dict):
            if let inner = dict["value"] {
                return extractFloat(from: inner)
            }
            return nil
        default: return nil
        }
    }

    // MARK: - Decode helpers

    /// Wraps a JSON literal of the form `{"volume": <inner>}` and
    /// runs `decodeFloatOrWrapped`. Returns the Float? result, or
    /// rethrows decode errors so Property 1 can assert typeMismatch.
    private struct VolumeContainer {
        let value: Float?
    }

    private enum VolumeKeys: String, CodingKey { case volume }

    /// Run mirrored helper against arbitrary inner JSON.
    private static func decodeMirrored(innerJSON: String) throws -> Float? {
        let json = "{\"volume\":\(innerJSON)}"
        let data = Data(json.utf8)
        let decoder = JSONDecoder()
        return try decoder.decode(MirroredHolder.self, from: data).volume
    }

    private struct MirroredHolder: Decodable {
        let volume: Float?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: VolumeKeys.self)
            self.volume = try SceneVolumeUserBinding_PreservationTests
                .decodeFloatOrWrapped(from: c, forKey: .volume)
        }
    }

    /// Run a strict raw Float decode against arbitrary inner JSON
    /// (mirrors the pre-fix WESceneObject:545 call). Property 1
    /// asserts this throws on envelope inputs.
    private struct RawFloatHolder: Decodable {
        let volume: Float?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: VolumeKeys.self)
            self.volume = try c.decodeIfPresent(Float.self, forKey: .volume)
        }
    }

    private static func decodeRawFloat(innerJSON: String) throws -> Float? {
        let json = "{\"volume\":\(innerJSON)}"
        let data = Data(json.utf8)
        return try JSONDecoder().decode(RawFloatHolder.self, from: data).volume
    }

    // MARK: - Generators

    private static let floatGen: Gen<Float> = Gen { rng in
        Float(Double.random(in: -1000.0...1000.0, using: &rng))
    }

    /// 4-16 char ASCII alphabet propname for `user` field.
    private static let propnameGen: Gen<String> = Gen { rng in
        let len = Int.random(in: 4...16, using: &rng)
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<len).map { _ in
            alphabet[Int.random(in: 0..<alphabet.count, using: &rng)]
        })
    }

    /// Format a Float into JSON-stable text. We use %.6f for stable
    /// precision; the helper's String→Float fallback handles any minor
    /// rounding in the parse. The outer assertion uses XCTAssertEqual
    /// with accuracy where needed.
    private static func formatFloat(_ v: Float) -> String {
        String(format: "%.6f", v)
    }

    // MARK: - Property 1: Bug Detection — raw Float decode on envelope throws

    /// Validates: bug condition baseline. Confirms the failure mode
    /// the fix targets. The pre-fix WESceneObject:545 call mirrored
    /// in `decodeRawFloat` SHALL throw `DecodingError.typeMismatch`
    /// when given a `{user, value}` envelope.
    func test_property01_rawDecodeThrowsOnUserBindingEnvelope() {
        let gen = Self.floatGen.zip(Self.propnameGen)
        forAllXCT(gen, iterations: 200) { (value, propname) in
            let inner = "{\"user\":\"\(propname)\",\"value\":\(Self.formatFloat(value))}"
            do {
                _ = try Self.decodeRawFloat(innerJSON: inner)
                XCTFail("Expected typeMismatch but raw decode succeeded for envelope \(inner)")
            } catch DecodingError.typeMismatch(_, _) {
                // Expected — captures the bug condition.
            } catch {
                XCTFail("Expected typeMismatch but got \(error) for envelope \(inner)")
            }
        }
    }

    // MARK: - Property 2: Fix Correctness — mirrored helper extracts inner value

    /// Validates: Requirement 2.3. The mirrored helper SHALL extract
    /// the inner `value` field from a `{user, value}` envelope and
    /// return it as Float, byte-equivalent to the raw Float.
    func test_property02_mirroredHelperExtractsInnerValueFromEnvelope() {
        let gen = Self.floatGen.zip(Self.propnameGen)
        forAllXCT(gen, iterations: 200) { (value, propname) in
            let inner = "{\"user\":\"\(propname)\",\"value\":\(Self.formatFloat(value))}"
            do {
                let decoded = try Self.decodeMirrored(innerJSON: inner)
                XCTAssertNotNil(decoded, "Expected non-nil decode for envelope \(inner)")
                if let decoded = decoded {
                    XCTAssertEqual(decoded, value, accuracy: 1e-3,
                        "Decoded \(decoded) != input \(value) for envelope \(inner)")
                }
            } catch {
                XCTFail("Mirrored helper threw for envelope \(inner): \(error)")
            }
        }
    }

    // MARK: - Property 3: Preservation — raw Float path unchanged

    /// Validates: Requirement 2.2 / 3.3. Raw Float JSON SHALL decode
    /// to the same Float through the mirrored helper as it would
    /// through a direct `decodeIfPresent(Float.self)` call.
    func test_property03_preservationRawFloatPathUnchanged() {
        forAllXCT(Self.floatGen, iterations: 200) { value in
            let inner = Self.formatFloat(value)
            do {
                let raw = try Self.decodeRawFloat(innerJSON: inner)
                let mirrored = try Self.decodeMirrored(innerJSON: inner)
                XCTAssertEqual(raw, mirrored,
                    "raw decode \(String(describing: raw)) != mirrored \(String(describing: mirrored))")
                if let raw = raw {
                    XCTAssertEqual(raw, value, accuracy: 1e-3,
                        "raw decode \(raw) != input \(value)")
                }
            } catch {
                XCTFail("Raw Float decode threw for input \(inner): \(error)")
            }
        }
    }

    // MARK: - Property 4: Preservation — absent key returns nil

    /// Validates: Requirement 2.4. When the `volume` key is absent
    /// from the JSON object entirely, the mirrored helper SHALL
    /// return nil.
    func test_property04_preservationAbsentKeyReturnsNil() {
        // No iterations needed — single deterministic case.
        let json = "{}"
        let data = Data(json.utf8)
        do {
            let holder = try JSONDecoder().decode(MirroredHolder.self, from: data)
            XCTAssertNil(holder.volume,
                "Expected nil volume for absent-key JSON, got \(String(describing: holder.volume))")
        } catch {
            XCTFail("Mirrored helper threw on absent-key JSON: \(error)")
        }

        // Sanity: raw decode also returns nil on absent key.
        do {
            let holder = try JSONDecoder().decode(RawFloatHolder.self, from: data)
            XCTAssertNil(holder.volume)
        } catch {
            XCTFail("Raw decode threw on absent-key JSON: \(error)")
        }
    }

    // MARK: - Bonus: nested {value: ...} envelope (no `user` field)
    //
    // The production extractFloat recurses on `{value: ...}` even
    // without `user`. Tested as a non-iteration deterministic check
    // to lock in this inherent helper behavior.

    func test_nestedValueEnvelope_decodesCorrectly() {
        let inner = "{\"value\":0.42}"
        do {
            let decoded = try Self.decodeMirrored(innerJSON: inner)
            XCTAssertNotNil(decoded)
            if let decoded = decoded {
                XCTAssertEqual(decoded, Float(0.42), accuracy: Float(1e-3))
            }
        } catch {
            XCTFail("Mirrored helper threw for nested-value envelope: \(error)")
        }
    }

    func test_doubleNestedValueEnvelope_decodesCorrectly() {
        let inner = "{\"value\":{\"value\":-1.5}}"
        do {
            let decoded = try Self.decodeMirrored(innerJSON: inner)
            XCTAssertNotNil(decoded)
            if let decoded = decoded {
                XCTAssertEqual(decoded, Float(-1.5), accuracy: Float(1e-3))
            }
        } catch {
            XCTFail("Mirrored helper threw for double-nested envelope: \(error)")
        }
    }
}
