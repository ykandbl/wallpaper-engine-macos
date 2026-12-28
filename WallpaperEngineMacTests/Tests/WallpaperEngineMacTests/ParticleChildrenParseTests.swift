//
//  ParticleChildrenParseTests.swift
//  WallpaperEngineMacTests
//
//  Property tests covering particle-children-and-spritetrail
//  document-layer parsing (Properties P1, P2 partial). Children loader
//  semantics (P3-P8: DFS, depth limit, cycle detection, sibling
//  failure, origin inheritance) require a Metal device and are tested
//  in the Xcode integration target (`Wallpaper Engine for macOSTests`),
//  not here.
//

import XCTest
import Foundation
@testable import WallpaperEngineMacSourcesUnderTest

final class ParticleChildrenParseTests: XCTestCase {

    // MARK: - P1: Children round-trip

    /// Decode → encode → decode produces an equal document. nil children
    /// is encoded as absent (encodeIfPresent), [] children is encoded as
    /// an empty array, [entries] preserved verbatim. Type values are
    /// preserved (validation happens in the loader, not the parser).
    /// _Validates: Requirements 1.1, 1.2, 1.7_
    func test_P1_childrenRoundTrip_variousShapes() throws {
        let cases: [(label: String, json: String)] = [
            ("nil children",
             #"{"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[]}"#),
            ("explicit null children",
             #"{"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[],"children":null}"#),
            ("empty children",
             #"{"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[],"children":[]}"#),
            ("one static child",
             #"{"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[],"children":[{"id":1,"name":"a.json","type":"static"}]}"#),
            ("one eventfollow child",
             #"{"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[],"children":[{"id":2,"name":"b.json","type":"eventfollow"}]}"#),
            ("two children mixed types",
             #"{"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[],"children":[{"id":3,"name":"c.json","type":"static"},{"id":4,"name":"d.json","type":"eventfollow"}]}"#),
            ("child without type field",
             #"{"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[],"children":[{"id":5,"name":"e.json"}]}"#),
            ("child with unknown type (preserved verbatim — loader fallback)",
             #"{"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[],"children":[{"id":6,"name":"f.json","type":"customtype"}]}"#),
        ]
        let enc = JSONEncoder()
        let dec = JSONDecoder()
        for c in cases {
            let doc1 = try dec.decode(WEParticleDocument.self, from: c.json.data(using: .utf8)!)
            let bytes = try enc.encode(doc1)
            let doc2 = try dec.decode(WEParticleDocument.self, from: bytes)
            XCTAssertEqual(doc1.children, doc2.children, "round-trip diverged: \(c.label)")
        }
    }

    /// Property check: encoded JSON for a nil-children document does NOT
    /// contain a "children" key (encodeIfPresent semantics — preservation
    /// 1.7 / 11.4). This protects existing wallpapers from being surprised
    /// by a new optional key in their re-encoded JSON.
    func test_P1_nilChildren_omittedInEncoding() throws {
        let json = #"{"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[]}"#
        let doc = try JSONDecoder().decode(WEParticleDocument.self, from: json.data(using: .utf8)!)
        XCTAssertNil(doc.children)
        let bytes = try JSONEncoder().encode(doc)
        let str = String(data: bytes, encoding: .utf8) ?? ""
        XCTAssertFalse(str.contains("children"), "nil children must not appear in encoded JSON: \(str)")
    }

    /// Property check: `instanceoverride` field on a child is silently
    /// dropped during decode (deferred per Requirement 1.6). The decoder
    /// must not throw, and the round-tripped child must equal a child
    /// without `instanceoverride`. This guards against the Phase 2
    /// extension accidentally landing as a breaking change.
    func test_P1_childInstanceOverride_silentlyDropped() throws {
        let withOverride = #"""
        {"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[],
         "children":[{"id":7,"name":"g.json","type":"static","instanceoverride":{"size":2.0}}]}
        """#
        let withoutOverride = #"""
        {"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[],
         "children":[{"id":7,"name":"g.json","type":"static"}]}
        """#
        let dec = JSONDecoder()
        let docA = try dec.decode(WEParticleDocument.self, from: withOverride.data(using: .utf8)!)
        let docB = try dec.decode(WEParticleDocument.self, from: withoutOverride.data(using: .utf8)!)
        XCTAssertEqual(docA.children, docB.children,
            "instanceoverride should be dropped during decode (Requirement 1.6 deferred)")
    }

    /// Property check: empty children array round-trips as an empty array
    /// (not collapsed to nil). This is the contract that lets a wallpaper
    /// declare "I'm aware of children but have none" — distinct from nil.
    /// Behaviour matches `encodeIfPresent` of `[]`.
    func test_P1_emptyChildrenArray_preserved() throws {
        let json = #"{"material":"x","maxcount":1,"starttime":0,"emitter":[],"initializer":[],"operator":[],"children":[]}"#
        let doc = try JSONDecoder().decode(WEParticleDocument.self, from: json.data(using: .utf8)!)
        XCTAssertEqual(doc.children, [])
        let bytes = try JSONEncoder().encode(doc)
        let str = String(data: bytes, encoding: .utf8) ?? ""
        XCTAssertTrue(str.contains("\"children\":[]"), "empty children should round-trip as []: \(str)")
    }

    // MARK: - WEParticleChildDocument standalone round-trip

    /// Direct round-trip on the child struct (no parent wrapper). Covers
    /// the Codable boilerplate of `WEParticleChildDocument` itself.
    func test_P1_childDocument_directRoundTrip() throws {
        let cases: [WEParticleChildDocument] = [
            WEParticleChildDocument(id: 0, name: "a.json", type: nil),
            WEParticleChildDocument(id: 1, name: "b.json", type: "static"),
            WEParticleChildDocument(id: 2, name: "c.json", type: "eventfollow"),
            WEParticleChildDocument(id: 99, name: "particles/presets/rain_screen_fast_child.json", type: "eventfollow"),
            WEParticleChildDocument(
                id: 8,
                name: "particles/workshop/2128373241/Rain_Splash_2_Drops_copy1.json",
                type: "eventspawn",
                maxcount: 350,
                scale: SIMD3<Float>(2, 2, 2)
            ),
        ]
        let enc = JSONEncoder()
        let dec = JSONDecoder()
        for c in cases {
            let bytes = try enc.encode(c)
            let decoded = try dec.decode(WEParticleChildDocument.self, from: bytes)
            XCTAssertEqual(c, decoded, "child round-trip diverged: id=\(c.id)")
        }
    }

    func test_eventSpawnChildMaxCountAndScaleOverridesDecodeFromParentJSON() throws {
        let json = #"""
        {"material":"x","maxcount":350,"starttime":2,"emitter":[],"initializer":[],"operator":[],
         "children":[{"id":8,"maxcount":350,"name":"particles/Rain_Splash_2_Drops_copy1.json","scale":"2 2 2","type":"eventspawn"}]}
        """#
        let doc = try JSONDecoder().decode(WEParticleDocument.self, from: json.data(using: .utf8)!)
        let child = try XCTUnwrap(doc.children?.first)
        XCTAssertEqual(child.type, "eventspawn")
        XCTAssertEqual(child.maxcount, 350)
        XCTAssertEqual(child.scale, SIMD3<Float>(2, 2, 2))
    }
}
