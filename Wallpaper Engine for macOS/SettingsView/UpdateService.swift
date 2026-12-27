import AppKit
import Combine
import Sparkle

/// Sparkle validates the signed feed and archive and owns download, replacement
/// and relaunch. Only this object starts a scheduler; opening Settings does not.
@MainActor
final class UpdateService: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = UpdateService()
    static let releases = URL(string: "https://github.com/ykandbl/wallpaper-engine-macos/releases")!
    @Published private(set) var ready = false
    @Published private(set) var checking = false
    @Published private(set) var canCheck = false
    @Published private(set) var message: String?
    @Published private(set) var lastCheck: Date?
    private var observation: NSKeyValueObservation?
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
    )
    private var updater: SPUUpdater { controller.updater }
    var automatic: Bool { ready && updater.automaticallyChecksForUpdates }

    func start() {
        guard !ready else { return }
        do {
            try updater.start()
            ready = true
            lastCheck = updater.lastUpdateCheckDate
            canCheck = updater.canCheckForUpdates
            observation = updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.canCheck = self.updater.canCheckForUpdates
                }
            }
        } catch {
            message = String(localized: "Updates could not start. Download the latest release from GitHub.")
        }
    }

    func setAutomatic(_ value: Bool) {
        guard ready, automatic != value else { return }
        updater.automaticallyChecksForUpdates = value
    }

    @objc func checkForUpdates() {
        guard ready, canCheck, !checking else { return }
        // A release predating Sparkle may not have a feed yet. Do not claim
        // "up to date" for an absent feed, and never install an unsigned fallback.
        guard !updater.sessionInProgress, let url = updater.feedURL else {
            updater.checkForUpdates()
            return
        }
        message = nil
        checking = true
        Task {
            defer { checking = false }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            request.httpMethod = "HEAD"
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                if (response as? HTTPURLResponse)?.statusCode == 404 {
                    message = String(localized: "No update feed has been published yet. See GitHub Releases.")
                    if AppDelegate.shared.settingsSession?.pane != .updates {
                        let alert = NSAlert()
                        alert.messageText = String(localized: "Check for Updates…")
                        alert.informativeText = message ?? ""
                        alert.addButton(withTitle: String(localized: "OK"))
                        alert.addButton(withTitle: String(localized: "View Releases"))
                        if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(Self.releases) }
                    }
                    return
                }
            } catch {
                // Some hosts reject HEAD. Sparkle handles the real GET and errors.
            }
            if updater.canCheckForUpdates { updater.checkForUpdates() }
        }
    }

    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        message = nil
        lastCheck = Date()
    }
}

extension UpdateService: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        ready && canCheck && !checking
    }
}
