import Foundation
import CryptoKit
import Darwin

/// One private stdin pipe per interactive attempt. Never use arguments,
/// the environment, a temporary file or a shell for interactive input.
final class WorkshopInput: @unchecked Sendable {
    let pipe = Pipe()
    init() {
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }
    func send(_ line: String) throws {
        guard !line.isEmpty, line.utf8.count <= 256, !line.contains("\0"),
              line.rangeOfCharacter(from: .newlines) == nil else { throw WorkshopError.signIn }
        var bytes = Data(line.utf8)
        bytes.append(10)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        try pipe.fileHandleForWriting.write(contentsOf: bytes)
    }
    func close() { try? pipe.fileHandleForWriting.close() }
}

enum WorkshopDownload {
    private enum EndSignIn: Error { case authenticated }
    static var installed: Bool { fm.fileExists(atPath: helper.path) }

    static let release = URL(string: "https://github.com/SteamRE/DepotDownloader/releases/tag/DepotDownloader_3.4.0")!
    private static let archive = URL(string: "https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_3.4.0/DepotDownloader-macos-arm64.zip")!
    private static let zipSHA = "60e80c7c496f3f9a079cd3c62036b35d088c27bc0149baf38f009eb57a52f6a5"
    private static let exeSHA = "e5588dff802b7395b22b308ee796dd57bacbbbb2decddb12fd94101cb4f40fa5"
    private static let fm = FileManager.default

    static var base: URL {
        WallpaperLibrary.directoryURL.deletingLastPathComponent().appendingPathComponent("Workshop")
    }

    static var helper: URL {
        base.appendingPathComponent("3.4.0/DepotDownloader")
    }

    static func localFolder(id: String, library: URL) -> URL? {
        guard WorkshopItem.parseID(id) == id else { return nil }
        let steam = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam/steamapps/workshop/content/431960")
        for root in [library,steam] {
            let dir = root.appendingPathComponent(id, isDirectory: true)
            if fm.fileExists(atPath: dir.path) { return dir }
        }
        return nil
    }

    private static func verify(_ file: URL, size: Int, digest: String) throws {
        let v = try file.resourceValues(forKeys: [.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard v.isRegularFile == true, v.isSymbolicLink == false, v.fileSize == size else { throw WorkshopError.package }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw WorkshopError.package
        }
    }

    /// Called only after explicit confirmation. A release change needs a reviewed hash update.
    static func prepare(allowInstall: Bool) async throws {
        let folder = helper.deletingLastPathComponent()
        if !fm.fileExists(atPath: helper.path) {
            guard allowInstall else { throw WorkshopError.provider }
            let request = URLRequest(url: archive, timeoutInterval: 90)
            let (zip, response) = try await URLSession.shared.download(for: request)
            defer { try? fm.removeItem(at: zip) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw WorkshopError.provider }
            try verify(zip, size: 32_245_964, digest: zipSHA)
            try Task.checkCancellation()
            let scratch = base.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: scratch) }
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-x","-k",zip.path,scratch.path]
            try unzip.run()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0 else { throw WorkshopError.package }
            let bin = scratch.appendingPathComponent("DepotDownloader")
            try verify(bin, size: 85_785_824, digest: exeSHA)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bin.path)
            try Task.checkCancellation()
            try fm.moveItem(at: scratch, to: folder)
        }
        try verify(helper, size: 85_785_824, digest: exeSHA)
    }

    /// Only the cache used by this app's optional persistent sessions.
    static func forgetAccount() throws {
        let account = base.appendingPathComponent("Account")
        if fm.fileExists(atPath: account.path) {
            try fm.removeItem(at: account)
        }
    }

    /// Standalone sign-in uses manifest-only mode and stops on successful
    /// authentication, before fetching any wallpaper or game files.
    static func signIn(login: WorkshopLogin, input: WorkshopInput?,
                       event: @escaping @Sendable (WorkshopConsole.Event) async -> Void) async throws {
        try await prepare(allowInstall: false)
        let temp = base.appendingPathComponent("SignIn-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        try await run(id: nil, into: temp, login: login, input: input, event: event)
    }

    /// The signed-in session is managed by the verified provider only.
    static func run(id: String?, into output: URL, login: WorkshopLogin, input: WorkshopInput? = nil,
                    event: @escaping @Sendable (WorkshopConsole.Event) async -> Void) async throws {
        // .NET uses Core Foundation to locate its account cache on macOS.
        // One-time QR logins get a disposable home, separate from other clients.
        let home = base.appendingPathComponent(login.remember ? "Account" : UUID().uuidString)
        try fm.createDirectory(at: home.appendingPathComponent("Library/Application Support"),
                               withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { if !login.remember { try? fm.removeItem(at: home) } }
        let pipe = Pipe()
        let proc = Process()
        proc.executableURL = helper
        proc.currentDirectoryURL = base
        proc.arguments = try login.arguments(id: id, folder: output)
        guard login.interactive == (input != nil) else { throw WorkshopError.signIn }
        if let input { proc.standardInput = input.pipe }
        else { proc.standardInput = FileHandle.nullDevice }
        defer { input?.close() }
        proc.standardOutput = pipe
        proc.standardError = pipe
        proc.environment = [
            "HOME":home.path, "CFFIXED_USER_HOME":home.path, "DOTNET_CLI_HOME":home.path,
            "DOTNET_BUNDLE_EXTRACT_BASE_DIR":base.appendingPathComponent("runtime").path,
            "TMPDIR":NSTemporaryDirectory(), "PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8"
        ]
        try Task.checkCancellation()
        try proc.run()
        // A quiet pipe must not prevent cancellation. Read available blocks on
        // a dedicated queue rather than waiting for a buffered async line read.
        let (events, sink) = AsyncThrowingStream<WorkshopConsole.Event, Error>.makeStream()
        let handshake = Task {
            try await Task.sleep(nanoseconds: 45_000_000_000)
            sink.finish(throwing: WorkshopError.timeout)
        }
        let watchdog = Task {
            try await Task.sleep(nanoseconds: 1_800_000_000_000)
            sink.finish(throwing: WorkshopError.timeout)
        }
        defer { handshake.cancel(); watchdog.cancel() }
        DispatchQueue.global(qos: .utility).async {
            var parser = WorkshopConsole(requiresQR: login.usesQR)
            var buffer = Data()
            let handle = pipe.fileHandleForReading
            defer { sink.finish() }
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 10) {
                    let line = String(decoding: buffer[..<end], as: UTF8.self)
                        .trimmingCharacters(in: .newlines)
                    buffer.removeSubrange(...end)
                    // The interactive password prompt and the following newline
                    // can be coalesced. The provider already has its private stdin.
                    if login.interactive && line.contains("Enter account password for") { continue }
                    guard let e = parser.consume(line) else { continue }
                    handshake.cancel()
                    if case .terminated = sink.yield(e) { return }
                }
                if !buffer.isEmpty, buffer.count < 4096, buffer.last == 32,
                   let prompt = WorkshopConsole.prompt(String(decoding: buffer, as: UTF8.self)) {
                    buffer.removeAll(keepingCapacity: true)
                    if prompt == .guardCode || !login.interactive {
                        handshake.cancel()
                        if case .terminated = sink.yield(prompt) { return }
                    }
                }
                if buffer.count > 65536 {
                    sink.finish(throwing: WorkshopError.incomplete)
                    return
                }
            }
            // Some helpers close stdout before completing their final writes.
            proc.waitUntilExit()
        }
        do {
            for try await e in events {
                try Task.checkCancellation()
                switch e {
                case .expired: throw login.interactive ? WorkshopError.signIn : WorkshopError.expired
                case .guardCode where !login.interactive: throw WorkshopError.expired
                case .authenticated where id == nil:
                    await event(e)
                    throw EndSignIn.authenticated
                case .denied: throw WorkshopError.denied
                default: await event(e)
                }
            }
            try Task.checkCancellation()
            guard id != nil, proc.terminationStatus == 0 else { throw WorkshopError.denied }
        } catch {
            sink.finish()
            // Only stop our own helper. Wait for it to exit before the caller
            // removes its private session and partially downloaded files.
            if proc.isRunning {
                proc.terminate()
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global(qos: .utility).async {
                        for _ in 0..<20 where proc.isRunning {
                            Thread.sleep(forTimeInterval: 0.05)
                        }
                        if proc.isRunning { _ = Darwin.kill(proc.processIdentifier, SIGKILL) }
                        proc.waitUntilExit()
                        done.resume()
                    }
                }
            }
            if error is EndSignIn { return }
            throw error
        }
    }

    static func fetch(item: WorkshopItem, install: Bool, login: WorkshopLogin, input: WorkshopInput? = nil,
                      expectedKind: String? = nil, event: @escaping @Sendable (WorkshopConsole.Event) async -> Void) async throws -> WEWallpaper {
        guard WorkshopItem.parseID(item.id) == item.id else { throw WorkshopError.invalid }
        let library = WallpaperLibrary.directoryURL
        let temp = base.appendingPathComponent("Download-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let source: URL
        if let local = localFolder(id: item.id, library: library) {
            source = local
        } else {
            try await prepare(allowInstall: install)
            try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try await run(id: item.id, into: temp, login: login, input: input, event: event)
            source = temp
        }
        try Task.checkCancellation()
        let (url, project) = try WorkshopLibrary.install(from: source, id: item.id, library: library) {
            let project = try JSONDecoder().decode(WEProject.self, from: $0)
            if let expectedKind, project.type.lowercased() != expectedKind.lowercased() { throw WorkshopError.unsupported }
            return project
        }
        return WEWallpaper(using: project, where: url)
    }
}

// MARK: - User-local Workshop command transport

import AppKit

/// The notification carries only a nonce. Arguments and replies live in a
/// one-use, private directory under this user's cache, never in a URL handler.
@MainActor
enum WorkshopCLI {
    typealias Reply = [String: Any]
    private static let channel = "org.openwallpaperengine.mac.workshop.v1."
    private static let fm = FileManager.default
    private static var cache: URL {
        fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(channel + "requests")
    }

    private static func failure(_ code: String) -> Reply { ["ok": false, "error": code] }

    private static func privateFolder(_ url: URL) -> Bool {
        guard let a = try? fm.attributesOfItem(atPath: url.path) else { return false }
        return a[.type] as? FileAttributeType == .typeDirectory &&
            a[.ownerAccountID] as? UInt32 == getuid() && a[.posixPermissions] as? Int == 0o700
    }

    static func run(_ args: [String]) async -> Never {
        if args.isEmpty || args == ["--help"] || args == ["help"] {
            print(WorkshopCommand.help)
            exit(0)
        }
        let reply: Reply
        do {
            let command = try WorkshopCommand(args)
            if command.action == .list {
                let url = command.filters.url(query: command.query, page: command.page)
                let result = try await WorkshopModel.load(url, filters: command.filters)
                let items: [Reply] = result.items.map {
                    ["id": $0.id, "title": $0.title, "kind": $0.kind, "bytes": $0.bytes, "url": $0.url.absoluteString]
                }
                reply = ["ok": true, "items": items, "page": command.page, "pages": result.pages, "total": result.total]
            } else {
                reply = try await send(args)
            }
        } catch is WorkshopCommand.Invalid {
            reply = failure("invalid_arguments")
        } catch is URLError {
            reply = failure("network")
        } catch WorkshopError.catalog {
            reply = failure("catalog")
        } catch {
            reply = failure("app_unavailable")
        }
        let data = (try? JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data(#"{"ok":false,"error":"encoding"}"#.utf8)
        FileHandle.standardOutput.write(data + Data([10]))
        exit(reply["ok"] as? Bool == true ? 0 : 1)
    }

    private static func send(_ args: [String]) async throws -> Reply {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app", let identifier = Bundle.main.bundleIdentifier else {
            return failure("app_unavailable")
        }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .filter { $0.processIdentifier != getpid() && $0.bundleURL?.standardizedFileURL == bundle.standardizedFileURL }
        let host: NSRunningApplication
        if let app = running.first {
            host = app
        } else {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.createsNewApplicationInstance = true
            host = try await NSWorkspace.shared.openApplication(at: bundle, configuration: config)
        }
        guard host.processIdentifier != getpid() else { return failure("app_unavailable") }
        try fm.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let nonce = UUID().uuidString
        let dir = cache.appendingPathComponent(nonce)
        guard privateFolder(cache) else { return failure("private_cache") }
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let request = dir.appendingPathComponent("request")
        let payload = Envelope(pid: getpid(), host: host.processIdentifier, created: Date(), arguments: args)
        try JSONEncoder().encode(payload).write(to: request, options: .atomic)
        for tick in 0..<7600 {
            if let data = try? Data(contentsOf: dir.appendingPathComponent("response")),
               let value = try JSONSerialization.jsonObject(with: data) as? Reply { return value }
            if host.isTerminated { return failure("app_exited") }
            if fm.fileExists(atPath: request.path) {
                if tick >= 80 { return failure("app_unavailable") }
                if tick % 2 == 0 {
                    DistributedNotificationCenter.default().postNotificationName(
                        .init(channel + String(host.processIdentifier)), object: nonce, userInfo: nil, deliverImmediately: true)
                }
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        return failure("timeout")
    }

    private struct Envelope: Codable {
        let pid: Int32
        let host: Int32
        let created: Date
        let arguments: [String]
    }

    static func listen() -> NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(
            forName: .init(channel + String(getpid())), object: nil, queue: .main
        ) { note in
            guard let nonce = note.object as? String, UUID(uuidString: nonce)?.uuidString == nonce else { return }
            Task { @MainActor in await receive(nonce) }
        }
    }

    private static func receive(_ nonce: String) async {
        let dir = cache.appendingPathComponent(nonce)
        let request = dir.appendingPathComponent("request")
        let claimed = dir.appendingPathComponent("claimed")
        guard privateFolder(cache), privateFolder(dir),
              let info = try? request.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? Int.max) < 100_000,
              (try? fm.moveItem(at: request, to: claimed)) != nil,
              let bytes = try? Data(contentsOf: claimed), let payload = try? JSONDecoder().decode(Envelope.self, from: bytes),
              payload.host == getpid(), payload.pid > 1, abs(payload.created.timeIntervalSinceNow) < 25,
              let command = try? WorkshopCommand(payload.arguments) else { return }
        let connected = { fm.fileExists(atPath: claimed.path) && Darwin.kill(payload.pid, 0) == 0 }
        guard connected() else { return }
        let reply = await execute(command, connected: connected)
        guard connected(), let data = try? JSONSerialization.data(withJSONObject: reply) else { return }
        try? data.write(to: dir.appendingPathComponent("response"), options: .atomic)
    }

    private static func execute(_ command: WorkshopCommand, connected: @escaping () -> Bool) async -> Reply {
        let app = AppDelegate.shared
        let player = app.wallpaperViewModel
        let model = app.workshop
        if command.action == .open {
            model.query = command.query
            model.filters = command.filters
            model.browse(command.page)
            app.contentViewModel.topTabBarSelection = 2
            app.mainWindowController.window?.deminiaturize(nil)
            app.mainWindowController.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return ["ok": true, "opened": true, "page": command.page]
        }
        guard let id = command.id else { return failure("invalid_arguments") }
        let target = WallpaperLibrary.directoryURL.appendingPathComponent(id).standardizedFileURL.path
        func selected() -> Bool { player.currentWallpaper.wallpaperDirectory.standardizedFileURL.path == target }
        if command.action == .apply {
            guard !model.busy, !model.showingLogin else { return failure("busy") }
            let original = player.currentWallpaper.wallpaperDirectory
            do {
                let wallpaper = try await model.fetchCommand(id: id, kind: command.filters.kind, connected: connected)
                guard connected(), player.currentWallpaper.wallpaperDirectory == original else { return failure("interrupted") }
                app.contentViewModel.applyWorkshopWallpaper(wallpaper, player: player)
            } catch WorkshopError.signIn, WorkshopError.expired { return failure("login_required") }
            catch WorkshopError.unsupported { return failure("wrong_type") }
            catch WorkshopError.denied { return failure("denied") }
            catch WorkshopError.timeout { return failure("timeout") }
            catch is CancellationError { return failure("cancelled") }
            catch { return failure("download_or_import") }
        }
        // A scene can be selected while the old framebuffer is still visible.
        // Only acknowledge playback for this exact scene's first committed frame.
        for _ in 0..<240 {
            guard connected(), selected() else { return failure("not_current") }
            let kind = player.currentWallpaper.project.type.lowercased()
            var result: Reply = ["ok": true, "id": id, "kind": kind, "pid": getpid(), "phase": "selected"]
            guard kind == "scene" else { return result }
            if player.rendererResourcesSuspended { return failure("suspended") }
            if let selection = player.sceneViewModel.diagnosticSelection, selection.identity == target {
                let snapshot = selection.journal.snapshot
                result["phase"] = snapshot.phase.rawValue
                result["issues"] = snapshot.issues.map { ["kind": $0.code.kind.rawValue, "context": $0.context] }
                result["truncated"] = snapshot.truncated
                if snapshot.phase == .failed {
                    result["ok"] = false
                    result["error"] = "render_failed"
                }
                if command.action == .status || snapshot.phase == .playing || snapshot.phase == .failed { return result }
            } else if command.action == .status { return result }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return failure("first_frame_timeout")
    }
}
