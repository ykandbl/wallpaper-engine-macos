
import Foundation
import os.log

public enum ChainedConditionEvaluator {

    /// Returns the property keys that can change panel visibility.
    ///
    /// Most scene sliders only change renderer uniforms. Re-evaluating the
    /// complete condition graph for those values is wasted main-actor work,
    /// especially while a continuous slider gesture is producing updates.
    public static func conditionDependencyKeys(
        in properties: [WEPropertyDescriptor]
    ) -> Set<String> {
        properties.reduce(into: []) { keys, property in
            if let rule = ConditionEvaluator.parse(property.condition) {
                keys.formUnion(rule.dependencies)
            }
        }
    }

    /// Filters a complete property list while sharing an O(1) descriptor
    /// lookup across every condition chain. The previous public entry point
    /// remains available for individual callers and uses the same evaluator.
    public static func visibleProperties(
        in properties: [WEPropertyDescriptor],
        values: [String: WEPropertyValue]
    ) -> [WEPropertyDescriptor] {
        let propertiesByID = propertyLookup(for: properties)
        return properties.filter {
            isVisibleInner(
                $0,
                propertiesByID: propertiesByID,
                values: values,
                visited: []
            )
        }
    }

    /// Top-level entry. Returns true iff `prop` should be visible
    /// given `currentValues`, taking transitive condition dependencies
    /// into account.
    public static func isVisible(
        _ prop: WEPropertyDescriptor,
        allProps: [WEPropertyDescriptor],
        values: [String: WEPropertyValue]
    ) -> Bool {
        isVisibleInner(
            prop,
            propertiesByID: propertyLookup(for: allProps),
            values: values,
            visited: []
        )
    }

    /// Recursive worker. `visited` tracks ids on the current path to
    /// detect cycles.
    private static func isVisibleInner(
        _ prop: WEPropertyDescriptor,
        propertiesByID: [String: WEPropertyDescriptor],
        values: [String: WEPropertyValue],
        visited: Set<String>
    ) -> Bool {
        // Empty / nil condition → always visible (preservation 3.4).
        guard let parsed = ConditionEvaluator.parse(prop.condition) else {
            return true
        }

        // A compound expression can reference a value from another tab.
        // A hidden tab is not a false value and must not veto its siblings.
        switch parsed {
        case .all, .any, .constant, .comparison:
            return ConditionEvaluator.evaluateParsed(parsed, values: values)
        default: break
        }

        // Cycle detection: if we have already visited this prop in the
        // current chain, return true (safe fallback) and warn once.
        if visited.contains(prop.id) {
            emitCycleWarning(prop.id)
            return true
        }

        // Identify the dependency key.
        guard let depKey = dependencyKey(in: parsed) else { return true }

        // If the dependency is itself a property in our set, recurse to
        // ensure chain visibility before evaluating our own condition.
        if let dep = propertiesByID[depKey] {
            var nextVisited = visited
            nextVisited.insert(prop.id)
            if !isVisibleInner(
                dep,
                propertiesByID: propertiesByID,
                values: values,
                visited: nextVisited
            ) {
                return false
            }
        }

        // Evaluate our own condition against current values.
        return ConditionEvaluator.evaluateParsed(parsed, values: values)
    }

    private static func dependencyKey(
        in parsed: ConditionEvaluator.Parsed
    ) -> String? {
        switch parsed {
        case .truthy(let key), .notTruthy(let key):
            return key
        case .equals(let key, _), .notEquals(let key, _):
            return key
        case .constant, .all, .any, .comparison:
            return nil
        }
    }

    /// Match the historical `first(where:)` behavior if malformed input
    /// contains duplicate ids instead of trapping in Dictionary(uniqueKeys:).
    private static func propertyLookup(
        for properties: [WEPropertyDescriptor]
    ) -> [String: WEPropertyDescriptor] {
        var result: [String: WEPropertyDescriptor] = [:]
        result.reserveCapacity(properties.count)
        for property in properties where result[property.id] == nil {
            result[property.id] = property
        }
        return result
    }

    // MARK: - Logger

    private static let logger = Logger(subsystem: "org.openwallpaperengine.mac", category: "ConditionEvaluator")
    private static let warningLock = NSLock()
    nonisolated(unsafe) private static var warnedCycleIds = Set<String>()

    private static func emitCycleWarning(_ id: String) {
        warningLock.lock()
        let isNew = warnedCycleIds.insert(id).inserted
        warningLock.unlock()
        if isNew {
            logger.warning("circular condition dependency at \(id, privacy: .public)")
        }
    }

    #if DEBUG
    public static func _resetCycleWarningDedupForTesting() {
        warningLock.lock()
        warnedCycleIds.removeAll()
        warningLock.unlock()
    }
    #endif
}
