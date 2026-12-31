import Foundation
import Combine

/// One journal per load, including a failed load. This value never captures an
/// error description, JavaScript source, file name, account or wallpaper path.
final class SceneDiagnostics: ObservableObject, @unchecked Sendable {
    enum Phase: String, Sendable { case loading, waitingForFrame, playing, failed }
    enum Kind: String, Sendable, CaseIterable { case error, warning, audio }
    enum Code: String, Sendable {
        case sceneLoad, firstFrameTimeout, gpuCommand, imageLayer, textLayer
        case particle, particleChild, effect, effectPass, blendPass
        case scriptCreate, scriptInit, scriptTick, scriptEvent, scriptRead, scriptProperties
        case scriptHost, material, shaderTools, textureInput, puppetMesh, puppetMotion, puppetOpacity
        case clipping, particleMode, particleOperator, refraction, audioCapture, audioUnsupported

        var kind: Kind {
            switch self {
            case .audioCapture, .audioUnsupported: return .audio
            case .shaderTools, .textureInput, .puppetMotion, .puppetOpacity, .clipping, .particleMode,
                 .particleOperator: return .warning
            default: return .error
            }
        }
    }

    struct Issue: Hashable, Sendable, Identifiable {
        let code: Code
        let object: Int?
        let pass: Int?
        let effect: Int?
        let reason: Reason?
        var id: Self { self }
        enum Reason: String, Sendable {
            case package, parse, missingResource, texture, shader, metal, assets, shaderTools
            case typeError, referenceError, syntaxError, rangeError
            static func javascript(_ message: String) -> Self? {
                // Only recognise a closed set of exception classes. User-supplied
                // exception bodies often include URLs, local paths or tokens.
                if message.hasPrefix("TypeError:") { return .typeError }
                if message.hasPrefix("ReferenceError:") { return .referenceError }
                if message.hasPrefix("SyntaxError:") { return .syntaxError }
                if message.hasPrefix("RangeError:") { return .rangeError }
                return nil
            }
        }

        var context: String {
            var parts = [code.rawValue]
            if let object { parts.append("layer #\(object)") }
            if let effect { parts.append("effect #\(effect)") }
            if let pass { parts.append("pass \(pass)") }
            if let reason { parts.append(reason.rawValue) }
            return parts.joined(separator: " · ")
        }
    }

    struct Totals: Equatable, Sendable {
        let layers: Int
        let effects: Int
        let particles: Int
    }

    struct Snapshot: Equatable, Sendable {
        fileprivate(set) var phase: Phase = .loading
        fileprivate(set) var issues: [Issue] = []
        fileprivate(set) var truncated = false
        fileprivate(set) var totals: Totals?
        var hasErrors: Bool { issues.contains { $0.code.kind == .error } }
        var hasWarnings: Bool { issues.contains { $0.code.kind == .warning } }
        var hasAudioIssue: Bool { issues.contains { $0.code.kind == .audio } }

        func report(workshopID: String?, energySaving: Bool) -> String {
            let app = Bundle.main
            let version = app.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let build = app.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            let v = ProcessInfo.processInfo.operatingSystemVersion
            var lines = ["Wallpaper Engine · Scene Diagnostics", "App: \(version) (\(build))",
                         "macOS: \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
                         "Renderer: Metal / \(energySaving ? "energy-saving" : "pixel-exact")",
                         "State: \(phase.rawValue)"]
            if let raw = workshopID, let n = UInt64(raw), n > 0, String(n) == raw {
                lines.append("Workshop: \(n)")
            }
            if let totals {
                lines.append("Loaded: \(totals.layers) layers, \(totals.effects) effect passes, \(totals.particles) particle systems")
            }
            lines.append("Runtime signals only. Visual match with the original is not tested.")
            for item in issues { lines.append("[\(item.code.kind.rawValue)] \(item.context)") }
            if truncated { lines.append("Additional diagnostics omitted.") }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    let objectWillChange = ObservableObjectPublisher()
    private let lock = NSLock()
    private var state = Snapshot()
    private var seen = Set<Issue>()
    private var updatePending = false

    var snapshot: Snapshot { lock.withLock { state } }

    // Mutate under the lock on the loader, script or GPU completion thread.
    // Only a new finding or a state transition schedules a UI update.
    private func change(_ edit: () -> Bool) {
        let schedule = lock.withLock {
            guard edit(), !updatePending else { return false }
            updatePending = true
            return true
        }
        if schedule {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.updatePending = false }
                self.objectWillChange.send()
            }
        }
    }

    func record(_ code: Code, object: Int? = nil, pass: Int? = nil,
                effect: Int? = nil, reason: Issue.Reason? = nil) {
        let item = Issue(code: code, object: object, pass: pass, effect: effect, reason: reason)
        change {
            guard !seen.contains(item) else { return false }
            // Reserve space for a terminal or GPU failure even on very large scenes.
            if seen.count >= 64 && ![.sceneLoad, .firstFrameTimeout, .gpuCommand].contains(code)
                && state.issues.contains(where: { $0.code.kind == code.kind }) {
                guard !state.truncated else { return false }
                state.truncated = true
                return true
            }
            seen.insert(item)
            state.issues.append(item)
            return true
        }
    }

    func prepared(layers: Int, effects: Int, particles: Int) {
        change {
            guard state.phase == .loading else { return false }
            state.totals = Totals(layers: layers, effects: effects, particles: particles)
            state.phase = .waitingForFrame
            return true
        }
    }

    func presented() {
        change {
            guard state.phase == .waitingForFrame else { return false }
            state.phase = .playing
            return true
        }
    }

    func failed(timeout: Bool = false, reason: Issue.Reason? = nil) {
        record(timeout ? .firstFrameTimeout : .sceneLoad, reason: reason)
        change {
            guard state.phase != .failed else { return false }
            state.phase = .failed
            return true
        }
    }

    func audioRecovered() {
        change {
            guard state.hasAudioIssue else { return false }
            state.issues.removeAll { $0.code.kind == .audio }
            seen = Set(state.issues)
            return true
        }
    }
}
