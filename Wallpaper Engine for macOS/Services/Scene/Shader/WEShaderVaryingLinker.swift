//
//  WEShaderVaryingLinker.swift
//  Wallpaper Engine for macOS
//
//  Pair-aware Metal varying location reconciliation.
//

import Foundation

/// Reconciles `[[user(locnN)]]` locations across a vertex/fragment MSL pair.
///
/// glslang assigns interface locations before spirv-cross emits MSL.  The raw
/// locations are normally already link-compatible, even when the fragment
/// compiler removes an input that is inactive for the selected combo.  A
/// previous single-stage post-process compacted each stage independently;
/// when one stage retained a strict subset of varyings, that compaction moved
/// the shared names to different locations and created a Metal link failure.
///
/// The vertex interface is the producer and therefore the canonical layout.
/// This helper never rewrites it. When a fragment input has the same name and
/// type as a vertex output but a different location, only that fragment field
/// is moved to the producer's existing location. Wallpaper Engine also permits
/// a wider producer vector (for example `vec4`) to feed a narrower consumer
/// (`vec2`). Metal requires an exact interface type, so the fragment field is
/// widened and its reads are explicitly swizzled back to the authored width.
/// This preserves intentional holes and the occupied ranges of matrix/array
/// fields instead of compacting either interface independently.
enum WEShaderVaryingLinker {
    struct Result {
        let vertexMSL: String
        let fragmentMSL: String
        let didRelink: Bool
    }

    static func link(vertexMSL: String, fragmentMSL: String) -> Result {
        let vertexVaryings = parseVaryings(vertexMSL)
        let fragmentVaryings = parseVaryings(fragmentMSL)

        let vertexByName = Dictionary(
            vertexVaryings.map { ($0.name, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Compatible fields inherit the producer's exact start location; no
        // compaction means matrix/array location ranges and DCE holes remain
        // intact.
        var canonicalFragmentLocations: [String: Int] = Dictionary(
            uniqueKeysWithValues: fragmentVaryings.compactMap { fragment in
                guard let vertex = vertexByName[fragment.name],
                      vertex.typeSignature == fragment.typeSignature,
                      vertex.location != fragment.location else {
                    return nil
                }
                return (fragment.name, vertex.location)
            }
        )

        // Bridge only the shared prefix. Never invent missing components
        // if the fragment actually reads beyond the producer's width.
        let widthBridges = fragmentVaryings.compactMap { fragment -> WidthBridge? in
            guard let vertex = vertexByName[fragment.name],
                  let producerType = decomposeScalarVector(vertex.typeSignature),
                  let consumerType = decomposeScalarVector(fragment.typeSignature),
                  producerType.base == consumerType.base,
                  producerType.width != consumerType.width else {
                return nil
            }
            if producerType.width < consumerType.width {
                guard producerType.width >= 2,
                      readsOnlyPrefix(fragment, width: producerType.width, in: fragmentMSL) else {
                    return nil
                }
            }
            if vertex.location != fragment.location {
                canonicalFragmentLocations[fragment.name] = vertex.location
            }
            return WidthBridge(
                fragment: fragment,
                producerType: vertex.typeSignature,
                consumerWidth: consumerType.width
            )
        }

        guard !canonicalFragmentLocations.isEmpty || !widthBridges.isEmpty else {
            return Result(
                vertexMSL: vertexMSL,
                fragmentMSL: fragmentMSL,
                didRelink: false
            )
        }

        let bridgedFragment = bridgeFragmentInputs(
            in: fragmentMSL,
            bridges: widthBridges
        )
        return Result(
            vertexMSL: vertexMSL,
            fragmentMSL: rewriteLocations(
                in: bridgedFragment,
                varyings: fragmentVaryings,
                canonicalLocations: canonicalFragmentLocations
            ),
            didRelink: true
        )
    }

    private struct Varying {
        let name: String
        let typeSignature: String
        let location: Int
    }

    private struct ScalarVectorType {
        let base: String
        let width: Int
    }

    private struct WidthBridge {
        let fragment: Varying
        let producerType: String
        let consumerWidth: Int
    }

    private static func decomposeScalarVector(_ type: String) -> ScalarVectorType? {
        let supportedBases: Set<String> = [
            "float", "half", "int", "uint", "short", "ushort", "bool",
        ]
        if supportedBases.contains(type) {
            return ScalarVectorType(base: type, width: 1)
        }
        guard let last = type.last,
              let width = Int(String(last)),
              (2...4).contains(width) else { return nil }
        let base = String(type.dropLast())
        guard supportedBases.contains(base) else { return nil }
        return ScalarVectorType(base: base, width: width)
    }

    /// SPIRV-Cross sometimes retains a float4 declaration for a float2 UV.
    /// Narrow it only when every access is an explicit, in-bounds swizzle.
    private static func readsOnlyPrefix(_ field: Varying, width: Int, in msl: String) -> Bool {
        guard let input = stageInputParameterName(in: msl) else { return false }
        let member = NSRegularExpression.escapedPattern(for: field.name)
        let parameter = NSRegularExpression.escapedPattern(for: input)
        let pattern = #"\b\#(parameter)\s*\.\s*\#(member)\b(?:\s*\.\s*(\w+))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let uses = regex.matches(in: msl, range: NSRange(msl.startIndex..., in: msl))
        let allowed = "xyzw".prefix(width)
        return !uses.isEmpty && uses.allSatisfy { match in
            guard let range = Range(match.range(at: 1), in: msl) else { return false }
            return msl[range].allSatisfy { allowed.contains($0) }
        }
    }

    private static func bridgeFragmentInputs(
        in msl: String,
        bridges: [WidthBridge]
    ) -> String {
        guard !bridges.isEmpty,
              let inputName = stageInputParameterName(in: msl) else { return msl }

        var result = msl
        for bridge in bridges {
            let fragment = bridge.fragment
            let declaration = "\(fragment.typeSignature) \(fragment.name) [[user(locn\(fragment.location))]]"
            let linkedDeclaration = "\(bridge.producerType) \(fragment.name) [[user(locn\(fragment.location))]]"
            guard result.contains(declaration) else { continue }
            result = result.replacingOccurrences(
                of: declaration,
                with: linkedDeclaration
            )

            // A narrower declaration already has explicit, verified swizzles.
            guard let producer = decomposeScalarVector(bridge.producerType),
                  producer.width > bridge.consumerWidth else { continue }
            let swizzle = String("xyzw".prefix(bridge.consumerWidth))
            let escapedInput = NSRegularExpression.escapedPattern(for: inputName)
            let escapedName = NSRegularExpression.escapedPattern(for: fragment.name)
            let pattern = "(?<![A-Za-z0-9_])\(escapedInput)\\.\(escapedName)(?![A-Za-z0-9_])"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(
                in: result,
                range: range,
                withTemplate: "(\(inputName).\(fragment.name).\(swizzle))"
            )
        }
        return result
    }

    private static func stageInputParameterName(in msl: String) -> String? {
        let pattern = #"main0_in\s+([A-Za-z_][A-Za-z0-9_]*)\s+\[\[stage_in\]\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                in: msl,
                range: NSRange(msl.startIndex..<msl.endIndex, in: msl)
              ),
              let range = Range(match.range(at: 1), in: msl) else { return nil }
        return String(msl[range])
    }

    private static func parseVaryings(_ msl: String) -> [Varying] {
        var result: [Varying] = []
        var seenNames: Set<String> = []

        for line in msl.components(separatedBy: "\n") {
            guard let annotation = line.range(of: "[[user(locn") else { continue }

            let declaration = line[..<annotation.lowerBound]
                .trimmingCharacters(in: .whitespaces)
            guard let nameSlice = declaration
                .split(whereSeparator: { $0.isWhitespace })
                .last,
                  let nameRange = declaration.range(
                    of: nameSlice,
                    options: .backwards
                  ) else { continue }
            let name = String(nameSlice)
            let typeSignature = declaration[..<nameRange.lowerBound]
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
            guard !typeSignature.isEmpty else { continue }

            let locationStart = annotation.upperBound
            let suffix = line[locationStart...]
            guard let closingParen = suffix.firstIndex(of: ")"),
                  let location = Int(suffix[..<closingParen]),
                  seenNames.insert(name).inserted else { continue }

            result.append(Varying(
                name: name,
                typeSignature: typeSignature,
                location: location
            ))
        }

        return result
    }

    private static func rewriteLocations(
        in msl: String,
        varyings: [Varying],
        canonicalLocations: [String: Int]
    ) -> String {
        var result = msl

        // Two passes avoid collisions such as locn0 <-> locn1 swaps.
        let rewrittenVaryings = varyings.filter {
            canonicalLocations[$0.name] != nil
        }
        for (index, varying) in rewrittenVaryings.enumerated() {
            let original = "\(varying.name) [[user(locn\(varying.location))]]"
            let placeholder = "\(varying.name) [[user(WE_LINK_PLACEHOLDER_\(index))]]"
            result = result.replacingOccurrences(of: original, with: placeholder)
        }

        for (index, varying) in rewrittenVaryings.enumerated() {
            guard let location = canonicalLocations[varying.name] else { continue }
            let placeholder = "\(varying.name) [[user(WE_LINK_PLACEHOLDER_\(index))]]"
            let replacement = "\(varying.name) [[user(locn\(location))]]"
            result = result.replacingOccurrences(of: placeholder, with: replacement)
        }

        return result
    }
}
