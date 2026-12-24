import Foundation
import XCTest

/// Never fall back to someone else's local wallpaper library.
enum TestEnvironment {
    static func path(_ variable: String, _ suffix: String = "") -> String {
        let base = ProcessInfo.processInfo.environment[variable] ?? ""
        guard base.hasPrefix("/") else { return "" }
        return suffix.isEmpty ? base : URL(fileURLWithPath: base).appendingPathComponent(suffix).path
    }
    static func tool(_ name: String) -> String {
        let dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return (dirs + ["/opt/homebrew/bin", "/usr/local/bin"]).filter { $0.hasPrefix("/") }
            .map { $0 + "/" + name }.first(where: FileManager.default.isExecutableFile(atPath:)) ?? ""
    }
}

/// The image model only needs string and byte storage. No macOS preference
/// domains are created by these repeated property tests.
final class TestPreferences: UserDefaults, @unchecked Sendable {
    private var values = [String: Any]()
    override func object(forKey key: String) -> Any? { values[key] }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
}
