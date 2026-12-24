
import XCTest
import Foundation
import simd
import WallpaperEngineMacSourcesUnderTest

// MARK: - Local mirror of production helper

/// Mirrors `SceneLoader.shouldSkipImageObjectLoad`. See the file-level
/// comment for the rationale of the local mirror.
private func shouldSkipImageObjectLoad(_ obj: WESceneObject) -> Bool {
    return !obj.visible && obj.visibleUserPropertyName == nil
}

// MARK: - Test class

final class WallpaperLoadPerfSkipStaticInvisible_PreservationTests: XCTestCase {

    // MARK: - mkObj helper

    /// Constructs a minimal WESceneObject for the helper-predicate tests.
    /// Only the two fields the predicate reads matter; all other fields
    /// take WESceneObject's `init` defaults.
    private static func mkObj(
        id: Int,
        visible: Bool,
        visibleUserPropertyName: String? = nil
    ) -> WESceneObject {
        return WESceneObject(
            id: id,
            name: nil,
            visible: visible,
            image: "materials/test.json",
            visibleUserPropertyName: visibleUserPropertyName
        )
    }


    func test_P1_static_invisible_no_propname_skipped() {
        for i in 0..<200 {
            let obj = Self.mkObj(id: i, visible: false, visibleUserPropertyName: nil)
            XCTAssertTrue(
                shouldSkipImageObjectLoad(obj),
                "obj \(i) (visible=false, propname=nil) MUST be skipped"
            )
        }
    }


    func test_P2_visible_true_objects_always_load() {
        for i in 0..<200 {
            let propname: String? = (i % 2 == 0) ? nil : "user_prop_\(i)"
            let obj = Self.mkObj(id: i, visible: true, visibleUserPropertyName: propname)
            XCTAssertFalse(
                shouldSkipImageObjectLoad(obj),
                "obj \(i) (visible=true) MUST NOT be skipped (propname=\(propname ?? "nil"))"
            )
        }
    }


    func test_P3_user_bound_invisible_objs_not_skipped() {
        let propnames = ["fontcolor", "language", "schemecolor", "theme", "showclock"]
        for i in 0..<200 {
            let propname = propnames[i % propnames.count]
            let obj = Self.mkObj(id: i, visible: false, visibleUserPropertyName: propname)
            XCTAssertFalse(
                shouldSkipImageObjectLoad(obj),
                "obj \(i) (visible=false, propname=\(propname)) MUST NOT be skipped"
            )
        }
    }


    func test_P4_helper_truth_table() {
        // (visible=true, propname=nil) → false (load)
        XCTAssertFalse(
            shouldSkipImageObjectLoad(Self.mkObj(id: 1, visible: true, visibleUserPropertyName: nil)),
            "(visible=true, propname=nil) → load"
        )
        // (visible=true, propname=set) → false (load)
        XCTAssertFalse(
            shouldSkipImageObjectLoad(Self.mkObj(id: 2, visible: true, visibleUserPropertyName: "x")),
            "(visible=true, propname=set) → load"
        )
        // (visible=false, propname=set) → false (load — runtime toggle path)
        XCTAssertFalse(
            shouldSkipImageObjectLoad(Self.mkObj(id: 3, visible: false, visibleUserPropertyName: "x")),
            "(visible=false, propname=set) → load (user can toggle)"
        )
        // (visible=false, propname=nil) → true (SKIP — only true case)
        XCTAssertTrue(
            shouldSkipImageObjectLoad(Self.mkObj(id: 4, visible: false, visibleUserPropertyName: nil)),
            "(visible=false, propname=nil) → SKIP (only true case)"
        )
    }

    // MARK: - P5 — Idempotency (pure function)
    //
    // Validates: idempotency invariant
    //
    // Repeated calls on the same input return the same result.

    func test_P5_idempotency() {
        for i in 0..<30 {
            let visible = (i % 3 == 0)
            let propname: String? = (i % 2 == 0) ? "p_\(i)" : nil
            let obj = Self.mkObj(id: i, visible: visible, visibleUserPropertyName: propname)
            let r1 = shouldSkipImageObjectLoad(obj)
            let r2 = shouldSkipImageObjectLoad(obj)
            XCTAssertEqual(r1, r2, "obj \(i) helper must be deterministic")
        }
    }


    func test_P6_real_wallpaper_3299228616_lonelycat() {
        struct Case {
            let id: Int
            let name: String
            let visible: Bool      // resolved value from scene.json's `value` field
            let condition: String
        }
        let cases: [Case] = [
            Case(id: 246,  name: "LonelyCAT ENG",  visible: true,  condition: "1"),
            Case(id: 239,  name: "LonelyCAT VIE",  visible: false, condition: "2"),
            Case(id: 1944, name: "LonelyCAT RUS",  visible: false, condition: "6"),
            Case(id: 547,  name: "LonelyCAT CN",   visible: false, condition: "3"),
            Case(id: 1155, name: "LonelyCAT Spa",  visible: false, condition: "4"),
            Case(id: 1514, name: "LonelyCAT Fren", visible: false, condition: "5"),
        ]
        for c in cases {
            let obj = Self.mkObj(
                id: c.id,
                visible: c.visible,
                visibleUserPropertyName: "language"
            )
            let skip = shouldSkipImageObjectLoad(obj)
            XCTAssertFalse(skip, "\(c.name) condition=\(c.condition) is dynamic")
        }

        // None may be permanently skipped: exactly one is selected at render
        // time, but every branch remains available for a later combo change.
        let skipCount = cases.filter {
            shouldSkipImageObjectLoad(Self.mkObj(
                id: $0.id, visible: $0.visible,
                visibleUserPropertyName: "language"
            ))
        }.count
        XCTAssertEqual(skipCount, 0, "all 6 dynamic branches must remain loadable")
    }

    // MARK: - P7 — Random combination invariant
    //
    // Validates: helper is the AND of two independent fields.
    // For random (visible, propname-set) pairs, helper = !visible AND
    // propname == nil.

    func test_P7_random_combination_matches_predicate() {
        for i in 0..<100 {
            let visible = (i & 1) == 1
            let hasProp = (i & 2) == 2
            let propname: String? = hasProp ? "test_prop_\(i)" : nil
            let obj = Self.mkObj(id: i, visible: visible, visibleUserPropertyName: propname)
            let expected = !visible && propname == nil
            XCTAssertEqual(
                shouldSkipImageObjectLoad(obj), expected,
                "obj \(i) (visible=\(visible), propname=\(propname ?? "nil")) expected skip=\(expected)"
            )
        }
    }
}
