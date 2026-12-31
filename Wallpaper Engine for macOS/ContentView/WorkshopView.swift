import SwiftUI
import AppKit

@MainActor
final class WorkshopModel: ObservableObject {
    @Published var query = ""
    @Published var filters = WorkshopFilters()
    @Published var page = 1
    @Published var pages = 1
    @Published var total = 0
    @Published var items: [WorkshopItem] = []
    @Published var loading = false
    @Published var browseError: String?
    @Published private(set) var active: WorkshopItem?
    @Published private(set) var qr: [[Bool]]?
    @Published private(set) var status = ""
    @Published private(set) var progress: Int?
    @Published var problem: String?
    @Published var showingLogin = false
    @Published var installed = WorkshopDownload.installed
    @Published var preparing = false
    @Published var mode: Mode = .idle
    @Published var remember = false
    @Published var saved = UserDefaults.standard.string(forKey: "workshop.rememberedAccount") ?? ""
    @Published var loginError: String?
    @Published private(set) var pending: WorkshopItem?
    enum Mode { case idle, qr, password, mobile, code, associate }
    private var fetch: Task<Void, Never>?
    private var download: Task<Void, Never>?
    private var installer: Task<Void, Never>?
    private var generation = 0
    private var submitted = ""
    private var input: WorkshopInput?
    private var onApply: ((WEWallpaper) -> Void)?
    private var authenticated = false
    private var resolvedAccount = ""
    var browseURL: URL { filters.url(query: submitted, page: page) }
    var direct: Bool { WorkshopItem.parseID(submitted) != nil }
    var busy: Bool { download != nil || preparing || commandDownload != nil }


    // Keep interactive sign-in, GUI downloads and CLI downloads mutually exclusive.
    private var commandDownload: Task<WEWallpaper, Error>?
    func fetchCommand(id: String, kind: String, connected: @escaping () -> Bool) async throws -> WEWallpaper {
        let local = WorkshopDownload.localFolder(id: id, library: WallpaperLibrary.directoryURL) != nil
        guard local || (!saved.isEmpty && WorkshopDownload.installed) else { throw WorkshopError.signIn }
        let login = WorkshopLogin(account: local ? "" : saved, useSaved: !local)
        let item = WorkshopItem(id: id, title: "Steam Workshop · " + id, preview: nil, bytes: 0, kind: kind)
        active = item
        problem = nil
        progress = nil
        status = String(localized: "Checking local files and connecting to Steam…")
        let job = Task {
            try await WorkshopDownload.fetch(item: item, install: false, login: login, expectedKind: kind) { _ in }
        }
        commandDownload = job
        let watcher = Task {
            while !Task.isCancelled {
                if !connected() { job.cancel(); return }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        defer {
            watcher.cancel()
            commandDownload = nil
            active = nil
            status = ""
        }
        let result = try await job.value
        try Task.checkCancellation()
        guard !job.isCancelled else { throw CancellationError() }
        return result
    }

    private(set) var requestedFilters = WorkshopFilters()
    func browse(_ target: Int = 1, submit: Bool = true, debounce: Bool = false) {
        requestedFilters = filters
        fetch?.cancel()
        if submit { submitted = query.trimmingCharacters(in: .whitespacesAndNewlines) }
        page = max(1, target)
        if target == 1 { pages = 1 }
        browseError = nil
        items = []
        total = 0
        if let id = WorkshopItem.parseID(submitted) {
            items = [WorkshopItem(id: id, title: "Steam Workshop · " + id, preview: nil, bytes: 0, kind: "Workshop")]
            total = 1
            loading = false
            return
        }
        if submitted.contains("://") {
            browseError = String(localized: "Enter a Steam Workshop item link or ID.")
            loading = false
            return
        }
        loading = true
        let url = browseURL, snapshot = filters
        fetch = Task {
            do {
                if debounce { try await Task.sleep(nanoseconds: 280_000_000) }
                let result = try await Self.load(url, filters: snapshot)
                try Task.checkCancellation()
                items = result.items
                pages = result.pages
                total = result.total
            } catch {
                if Task.isCancelled { return }
                browseError = WorkshopError.catalog.localizedDescription
            }
            loading = false
        }
    }

    nonisolated static func load(_ url: URL, filters: WorkshopFilters) async throws -> WorkshopPage {
        let (bytes, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 22))
        guard response.url?.scheme == "https", response.url?.host == "steamcommunity.com",
              (response as? HTTPURLResponse)?.statusCode == 200 else { throw WorkshopError.catalog }
        return try WorkshopPage.decode(bytes, kind: filters.kind, rating: filters.rating)
    }

    func request(_ item: WorkshopItem, apply: @escaping (WEWallpaper) -> Void) {
        guard !busy, item.canApply else { return }
        let local = WorkshopDownload.localFolder(id: item.id, library: WallpaperLibrary.directoryURL)
        pending = item
        onApply = apply
        remember = !saved.isEmpty
        if local != nil {
            begin(.init(account: "", useSaved: false))
        } else if !saved.isEmpty && WorkshopDownload.installed {
            begin(.init(account: saved, useSaved: true))
        } else {
            openLogin(forDownload: true)
        }
    }

    func openLogin(forDownload: Bool = false) {
        guard !busy else { return }
        if !forDownload { pending = nil; onApply = nil; remember = true }
        problem = nil
        loginError = nil
        status = ""
        installed = WorkshopDownload.installed
        showingLogin = true
        if installed { scan() }
    }

    func install() {
        guard !busy, showingLogin else { return }
        preparing = true
        loginError = nil
        installer = Task {
            do {
                try await WorkshopDownload.prepare(allowInstall: true)
                try Task.checkCancellation()
                guard showingLogin else { return }
                preparing = false
                installed = true
                scan()
            } catch {
                guard !Task.isCancelled else { return }
                preparing = false
                loginError = (error as? WorkshopError ?? .provider).localizedDescription
            }
        }
    }

    func scan() {
        guard installed, showingLogin, !preparing, mode != .associate else { return }
        begin(.init(account: "", useSaved: false, persist: remember))
    }

    func signIn(account: String, password: String) {
        let name = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let login = WorkshopLogin(account: name, useSaved: false, interactive: true, persist: remember)
        guard showingLogin, installed, !preparing, mode == .idle || mode == .qr else { return }
        guard login.valid else { loginError = String(localized: "Enter your Steam account name, not a profile name or password."); return }
        let channel = WorkshopInput()
        do { try channel.send(password) }
        catch { channel.close(); loginError = WorkshopError.signIn.localizedDescription; return }
        begin(login, channel: channel)
    }

    func submitCode(_ value: String) {
        guard mode == .code, let input else { return }
        do {
            try input.send(value.trimmingCharacters(in: .whitespacesAndNewlines))
            mode = .password
        } catch { loginError = WorkshopError.signIn.localizedDescription }
    }

    private func begin(_ login: WorkshopLogin, channel: WorkshopInput? = nil) {
        guard login.valid else { loginError = WorkshopError.signIn.localizedDescription; return }
        let previous = download
        previous?.cancel()
        generation &+= 1
        let ticket = generation, item = pending, apply = onApply
        input = channel
        loginError = nil
        problem = nil
        progress = nil
        authenticated = false
        resolvedAccount = login.account
        active = item
        qr = nil
        mode = showingLogin ? (login.interactive ? .password : .qr) : .idle
        status = String(localized: "Checking local files and connecting to Steam…")
        download = Task { [weak self] in
            defer { channel?.close() }
            await previous?.value
            guard let self, self.generation == ticket, !Task.isCancelled else { return }
            defer {
                if self.generation == ticket {
                    self.active = nil; self.qr = nil; self.progress = nil
                    self.input = nil; self.download = nil
                    if self.mode != .associate { self.mode = .idle }
                    if !self.showingLogin { self.onApply = nil; self.pending = nil }
                }
            }
            let event: @Sendable (WorkshopConsole.Event) async -> Void = { [weak self] e in
                await self?.receive(e, ticket: ticket, login: login)
            }
            do {
                if let item {
                    let wallpaper = try await WorkshopDownload.fetch(item: item, install: false, login: login, input: channel, event: event)
                    try Task.checkCancellation()
                    guard ticket == self.generation else { return }
                    apply?(wallpaper)
                    self.status = String(localized: "Imported and applied: ") + wallpaper.project.title
                } else {
                    try await WorkshopDownload.signIn(login: login, input: channel, event: event)
                    try Task.checkCancellation()
                    guard ticket == self.generation else { return }
                    self.status = String(localized: "Steam connected")
                }
                if self.mode != .associate { self.showingLogin = false }
                self.onApply = nil
            } catch {
                guard !Task.isCancelled, ticket == self.generation else { return }
                self.status = ""
                let text = (error as? WorkshopError)?.localizedDescription
                    ?? (error is URLError ? WorkshopError.provider.localizedDescription : WorkshopError.incomplete.localizedDescription)
                if login.useSaved && !self.authenticated {
                    self.showingLogin = true
                    self.loginError = text
                } else if self.showingLogin { self.loginError = text }
                else { self.problem = text }
            }
        }
    }

    private func receive(_ event: WorkshopConsole.Event, ticket: Int, login: WorkshopLogin) {
        guard ticket == generation else { return }
        switch event {
        case .qr(let pixels): qr = pixels
        case .mobile: mode = .mobile
        case .guardCode: mode = .code
        case .account(let name): resolvedAccount = name
        case .authenticated:
            qr = nil
            if !authenticated {
                authenticated = true
                if login.remember && !resolvedAccount.isEmpty { save(resolvedAccount) }
                if login.remember && resolvedAccount.isEmpty { mode = .associate }
                else { showingLogin = false; mode = .idle }
            }
            if active != nil { status = String(localized: "Downloading from Steam…") }
        case .progress(let percent):
            guard authenticated, active != nil else { return }
            progress = percent
        case .expired, .denied: break
        }
    }

    func save(_ name: String) {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, WorkshopLogin(account: value, useSaved: true).valid else { return }
        UserDefaults.standard.set(value, forKey: "workshop.rememberedAccount")
        saved = value
        if mode == .associate { mode = .idle; showingLogin = false }
    }

    func forgetAccount() {
        guard !busy else { return }
        do {
            try WorkshopDownload.forgetAccount()
            UserDefaults.standard.removeObject(forKey: "workshop.rememberedAccount")
            saved = ""
            problem = nil
            status = String(localized: "Cleared saved Steam sign-in data for this app.")
        } catch { problem = String(localized: "Could not clear sign-in data. Check file permissions.") }
    }

    func closeLogin() {
        showingLogin = false
        if mode == .associate { mode = .idle; return }
        cancel()
    }

    func cancel() {
        commandDownload?.cancel()
        installer?.cancel()
        preparing = false
        showingLogin = false
        generation &+= 1
        let ticket = generation, old = download
        old?.cancel()
        qr = nil; mode = .idle; loginError = nil; pending = nil; onApply = nil; input = nil
        status = old == nil ? "" : String(localized: "Cancelling…")
        Task {
            await old?.value
            guard ticket == generation else { return }
            download = nil; active = nil; progress = nil; status = ""
        }
    }
}

/// This is Wallpaper Engine's own connection panel, not a Steam web page.
/// Only the verified SteamRE tool talks to the Steam authentication service.
private struct WorkshopSignIn: View {
    @ObservedObject var model: WorkshopModel
    @State private var name = ""
    @State private var password = ""
    @State private var code = ""
    private let cyan = Color(red: 0.46, green: 0.84, blue: 1)
    private let muted = Color(red: 0.69, green: 0.76, blue: 0.84)
    private var canType: Bool { model.mode == .qr || model.mode == .idle }
    private var validName: Bool {
        !name.isEmpty && WorkshopLogin(account: name, useSaved: false, interactive: true).valid
    }
    private func submit() {
        guard validName, !password.isEmpty, model.installed, canType else { return }
        model.signIn(account: name, password: password)
        password = ""
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Wallpaper Engine").font(.caption.weight(.medium)).foregroundStyle(muted)
                    Text("Connect to Steam").font(.system(size: 22, weight: .semibold))
                }
                Spacer()
                Button { model.closeLogin() } label: {
                    Image(systemName: "xmark").font(.system(size: 12,weight: .semibold))
                        .frame(width: 28,height: 28).background(.white.opacity(0.08),in:Circle())
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Close")
            }.padding(.bottom, 24)
            HStack(alignment: .top, spacing: 28) {
                qrColumn.frame(width: 220)
                Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 264)
                form.frame(width: 296,alignment: .leading)
            }
            if let text = model.loginError {
                Label(text, systemImage: "exclamationmark.circle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false,vertical: true).padding(.top,12)
            }
            Divider().padding(.vertical, 15)
            HStack(spacing: 7) {
                Image(systemName: "lock.shield").foregroundStyle(cyan)
                if model.installed { Text("Steam sign-in handled locally by").foregroundStyle(muted) }
                else { Text("First use: download from GitHub").foregroundStyle(muted) }
                Link(model.installed ? "DepotDownloader 3.4.0" : "DepotDownloader · 32 MB", destination: WorkshopDownload.release)
                    .foregroundStyle(cyan)
                Spacer()
                if let item = model.pending {
                    Text(item.title).lineLimit(1).truncationMode(.tail).foregroundStyle(muted).help(item.title)
                }
            }.font(.caption)
        }
        .padding(.horizontal, 30).padding(.top, 24).padding(.bottom, 18)
        .background(LinearGradient(colors: [Color(red:0.10,green:0.19,blue:0.27), Color(red:0.075,green:0.104,blue:0.16)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing))
        .frame(width: 633)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .interactiveDismissDisabled()
        .onDisappear { password = ""; code = "" }
        .onChange(of: model.mode) { newMode in
            if newMode != .code { code = "" }
            if newMode == .associate || newMode == .mobile { password = "" }
        }
    }

    private var qrColumn: some View {
        VStack(spacing: 12) {
            Label("Scan to sign in",systemImage:"qrcode.viewfinder").font(.headline).foregroundStyle(cyan)
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.white)
                if let pixels = model.qr {
                    Canvas { context, size in
                        let unit = size.width / CGFloat(pixels.count)
                        var path = Path()
                        for (y,row) in pixels.enumerated() {
                            for (x,dark) in row.enumerated() where dark {
                                path.addRect(CGRect(x: CGFloat(x)*unit, y: CGFloat(y)*unit, width: unit, height: unit))
                            }
                        }
                        context.fill(path, with: .color(.black), style: FillStyle(antialiased: false))
                    }.frame(width: 174, height: 174).accessibilityLabel("Steam sign-in QR code")
                } else if model.preparing || model.mode == .qr {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text(model.preparing ? LocalizedStringKey("Preparing the download tool…") : LocalizedStringKey("Getting QR code…")).font(.caption).foregroundStyle(Color.gray)
                    }.environment(\.colorScheme,.light)
                } else if model.mode == .associate {
                    Image(systemName:"checkmark.circle.fill").font(.system(size:52)).foregroundStyle(.green)
                } else {
                    VStack(spacing:14) {
                        Image(systemName:"qrcode.viewfinder").font(.system(size:46,weight:.light)).foregroundStyle(Color.blue)
                        if model.installed {
                            Button("Refresh QR code") { model.scan() }
                                .buttonStyle(.plain).foregroundStyle(Color.blue)
                        } else {
                            Text("Get the tool to sign in").font(.caption)
                                .foregroundStyle(Color(red:0.24,green:0.31,blue:0.42))
                                .multilineTextAlignment(.center).frame(maxWidth:155)
                        }
                    }.environment(\.colorScheme,.light)
                }
            }.frame(width:184,height:184)
            if model.mode == .associate {
                Text("Steam connected").font(.callout).foregroundStyle(muted)
            } else if model.qr != nil {
                Text("Scan with the Steam mobile app").font(.callout).foregroundStyle(muted)
                    .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                Button("Refresh QR code") { model.scan() }.buttonStyle(.plain).foregroundStyle(cyan).font(.caption)
            }
        }
    }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Sign in with account",systemImage:"person.crop.circle").font(.headline).foregroundStyle(cyan)
            switch model.mode {
            case .mobile, .password:
                VStack(alignment:.leading,spacing:14) {
                    ProgressView().controlSize(.small)
                    Text(model.mode == .mobile ? LocalizedStringKey("Confirm this sign-in in Steam Mobile.") : LocalizedStringKey("Connecting to Steam…"))
                        .fixedSize(horizontal:false,vertical:true)
                    Button("Back to QR sign-in") { model.scan() }.buttonStyle(.link)
                }.frame(height:180,alignment:.leading)
            case .code:
                Text("Enter the Steam Guard code from Steam Mobile or email.").foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
                SecureField("Steam Guard", text:$code).textFieldStyle(.roundedBorder).controlSize(.large)
                    .onSubmit { model.submitCode(code); code = "" }
                action("Confirm", disabled: code.isEmpty) { model.submitCode(code); code = "" }
                Button("Back to QR sign-in") { model.scan() }.buttonStyle(.link)
            case .associate:
                Text("Signed in. Enter the Steam account name you just used to reuse this session.")
                    .foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
                TextField("Steam account name",text:$name).textFieldStyle(.roundedBorder).controlSize(.large)
                    .onSubmit { model.save(name) }
                action("Save account",disabled: !validName) { model.save(name) }
            default:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Steam account name").font(.callout).foregroundStyle(muted)
                    TextField("", text:$name).accessibilityLabel("Steam account name")
                        .textContentType(.username).textFieldStyle(.plain).padding(10)
                        .background(.black.opacity(0.28),in:RoundedRectangle(cornerRadius:6))
                    Text("Password").font(.callout).foregroundStyle(muted).padding(.top,4)
                    SecureField("", text:$password).accessibilityLabel("Password").textContentType(.password)
                        .textFieldStyle(.plain).padding(10)
                        .background(.black.opacity(0.28),in:RoundedRectangle(cornerRadius:6))
                        .onSubmit(submit)
                }.disabled(!model.installed)
                if model.pending != nil {
                    Toggle("Remember this account", isOn:$model.remember).toggleStyle(.checkbox).font(.callout)
                        .onChange(of:model.remember) { _ in if model.installed { model.scan() } }
                } else {
                    Text("Keep this session for Workshop downloads.").font(.caption).foregroundStyle(muted)
                }
                if model.installed {
                    action("Sign in", disabled: !validName || password.isEmpty, run:submit)
                } else {
                    action("Install and continue", disabled:model.preparing) { model.install() }
                }
                Link("Help with sign-in",destination:URL(string:"https://help.steampowered.com/")!)
                    .font(.caption).foregroundStyle(cyan)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func action(_ title: LocalizedStringKey, disabled: Bool, run: @escaping () -> Void) -> some View {
        Button(action:run) {
            Text(title).font(.headline).foregroundStyle(.white).frame(maxWidth:.infinity).frame(height:36)
                .background(LinearGradient(colors:[Color(red:0.05,green:0.57,blue:0.86), Color(red:0.10,green:0.35,blue:0.87)],
                                           startPoint:.leading,endPoint:.trailing),in:RoundedRectangle(cornerRadius:7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.52 : 1)
    }
}

private func workshopLabel(_ key: String) -> String {
    let value = NSLocalizedString("WorkshopTag." + key, value:key, comment:"Workshop filter")
    return value.replacingOccurrences(of:" x ",with:" × ")
}

private struct WorkshopSidebar: View {
    @Binding var filters: WorkshopFilters
    @State private var showFeatures = true
    @State private var showGenres = true
    @State private var showScript = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Workshop filters").font(.headline)
                Spacer()
                Button("Reset") { filters = WorkshopFilters() }.buttonStyle(.link)
            }.padding(12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    menu("Category", ["Wallpaper","Preset","Asset"], Binding(get:{filters.category},set:{filters.selectCategory($0)}), any:false)
                    if filters.category != "Asset" {
                        menu("Type",["Scene","Video","Web","Application"],$filters.kind)
                        menu("Resolution",WorkshopFilters.resolutions,$filters.resolution)
                    } else {
                        menu("Asset type",WorkshopFilters.assetTypes,$filters.assetType)
                    }
                    menu("Age rating", WorkshopAgeRating.allCases.map(\.rawValue), Binding(
                        get: { filters.rating.rawValue },
                        set: { if let rating = WorkshopAgeRating(rawValue: $0) { filters.rating = rating } }
                    ), any: false)
                    Divider()
                    if filters.category == "Asset" {
                        options("Asset genre",WorkshopFilters.assetGenres,$showGenres)
                        Divider()
                        options("Script type",WorkshopFilters.scriptTypes,$showScript)
                    } else {
                        options("Features",WorkshopFilters.features,$showFeatures)
                        Divider()
                        options("Genre",WorkshopFilters.genres,$showGenres)
                    }
                }.padding(12)
            }
        }
        .frame(width: 215)
        .background(.quaternary.opacity(0.36),in:RoundedRectangle(cornerRadius:10))
    }

    private func menu(_ title: LocalizedStringKey,_ options:[String],_ value:Binding<String>,any:Bool = true) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Menu {
                Picker(title,selection:value) {
                    if any { Text("Any filter value").tag("") }
                    ForEach(options,id:\.self) { key in Text(workshopLabel(key)).tag(key) }
                }.pickerStyle(.inline)
            } label: {
                HStack {
                    if value.wrappedValue.isEmpty { Text("Any filter value") }
                    else { Text(workshopLabel(value.wrappedValue)).lineLimit(1) }
                    Spacer(minLength: 2)
                    Image(systemName:"chevron.down").font(.caption2).foregroundStyle(.secondary)
                }.padding(.horizontal,9).frame(height:26)
                    .background(.quaternary.opacity(0.68),in:RoundedRectangle(cornerRadius:5))
                    .contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal:false,vertical:true)
        }
    }

    private func options(_ title: LocalizedStringKey,_ tags:[String],_ expanded:Binding<Bool>) -> some View {
        DisclosureGroup(isExpanded:expanded) {
            VStack(spacing:3) {
                ForEach(tags,id:\.self) { tag in
                    let inc = filters.included.contains(tag), exc = filters.excluded.contains(tag)
                    HStack {
                        Button { filters.toggle(tag,excluding:false) } label: {
                            HStack(spacing:7) {
                                Image(systemName: inc ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(inc ? Color.accentColor : Color.secondary)
                                Text(workshopLabel(tag)).lineLimit(1).strikethrough(exc)
                                Spacer(minLength:0)
                            }.frame(height:22).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Button { filters.toggle(tag,excluding:true) } label: {
                            Image(systemName:exc ? "minus.circle.fill" : "minus.circle")
                                .foregroundStyle(exc ? Color.red : Color.secondary.opacity(0.65)).frame(width:20,height:21)
                        }.buttonStyle(.plain).help("Exclude this tag").accessibilityLabel(Text("Exclude this tag") + Text(" " + workshopLabel(tag)))
                    }
                }
            }.padding(.top,5)
        } label: { Text(title).font(.headline) }
    }
}

struct WorkshopView: View {
    @ObservedObject var model: WorkshopModel
    @ObservedObject var library: ContentViewModel
    @ObservedObject var player: WallpaperViewModel
    @State private var showFilters = true

    private func request(_ item: WorkshopItem) {
        model.request(item) { [weak library, weak player] wallpaper in
            guard let player else { return }
            library?.applyWorkshopWallpaper(wallpaper, player: player)
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            toolbar
            HStack(alignment:.top,spacing:16) {
                if showFilters {
                    WorkshopSidebar(filters:$model.filters)
                }
                VStack(spacing:10) {
                    chips
                    activity
                    results
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            }
        }
        .padding(.vertical,5)
        .onAppear { if model.items.isEmpty && !model.loading { model.browse() } }
        .onChange(of:model.filters) { filters in
            guard filters != model.requestedFilters else { return }
            if model.direct { model.query = ""; model.browse(debounce:true) }
            else { model.browse(submit:false,debounce:true) }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)) { _ in model.cancel() }
        .sheet(isPresented:$model.showingLogin) { WorkshopSignIn(model:model) }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                searchControls
                sortControls
                accountControls
                detailToggle
            }
            VStack(spacing: 8) {
                HStack(spacing: 10) { searchControls; detailToggle }
                HStack(spacing: 10) { sortControls; Spacer(); accountControls }
            }
        }.controlSize(.large)
    }

    @ViewBuilder private var detailToggle: some View {
        if player.currentWallpaper.project != .invalid {
            let shown = library.showsWorkshopDetails(for: player.currentWallpaper)
            Button { library.toggleWorkshopDetails(for: player.currentWallpaper) } label: {
                Image(systemName: "sidebar.right")
                    .foregroundStyle(shown ? Color.accentColor : .primary)
            }
            .help(shown ? Text("Hide wallpaper details") : Text("Show wallpaper details"))
            .accessibilityLabel(shown ? Text("Hide wallpaper details") : Text("Show wallpaper details"))
        }
    }

    @ViewBuilder private var searchControls: some View {
            Button { showFilters.toggle() } label: {
                Label("Filters", systemImage:"sidebar.left").foregroundStyle(showFilters ? Color.accentColor : .primary)
            }
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Search Steam Workshop or paste a link or ID",text:$model.query)
                    .textFieldStyle(.plain).frame(minWidth: 140).onSubmit { model.browse() }
                if !model.query.isEmpty {
                    Button { model.query = ""; model.browse() } label: {
                        Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }.padding(.horizontal,9).frame(height:30)
                .background(.quaternary.opacity(0.55),in:RoundedRectangle(cornerRadius:7))
            Button("Search") { model.browse() }
    }

    @ViewBuilder private var sortControls: some View {
            Picker("Sort",selection:$model.filters.sort) {
                Text("Most popular").tag("trend")
                Text("Most recent").tag("mostrecent")
                Text("Most subscribed").tag("totaluniquesubscribers")
                Text("Last updated").tag("lastupdated")
                Text("Top rated").tag("toprated")
            }.labelsHidden().frame(width:126)
            if model.filters.sort == "trend" {
                Picker("Time period", selection:$model.filters.days) {
                    Text("Today").tag(1)
                    Text("Past week").tag(7)
                    Text("Past month").tag(30)
                    Text("3 months").tag(90)
                    Text("6 months").tag(180)
                    Text("Past year").tag(365)
                    Text("All time").tag(-1)
                }.labelsHidden().frame(width:108)
            }
    }

    @ViewBuilder private var accountControls: some View {
            if model.saved.isEmpty {
                Button { model.openLogin() } label: { Label("Steam sign-in",systemImage:"person.crop.circle") }
                    .disabled(model.busy)
            } else {
                Menu {
                    Button("Switch account") { model.openLogin() }
                    Button("Clear saved sign-in") { model.forgetAccount() }
                } label: { Label(model.saved,systemImage:"person.crop.circle.fill").lineLimit(1) }
                .frame(maxWidth:142).disabled(model.busy)
            }
    }

    private var chips: some View {
        HStack(spacing:8) {
            if model.direct {
                Button("Back to Workshop") { model.query = ""; model.browse() }.buttonStyle(.link)
            } else {
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:6) {
                        ForEach(model.filters.chips,id:\.self) { tag in
                            let excluded = model.filters.excluded.contains(tag)
                            Button { model.filters.remove(tag) } label: {
                                HStack(spacing:5) {
                                    if excluded { Image(systemName:"minus.circle") }
                                    Text(workshopLabel(tag)).lineLimit(1)
                                    Image(systemName:"xmark").font(.system(size:9,weight:.semibold))
                                }.font(.callout).padding(.vertical,4).padding(.horizontal,9)
                                    .foregroundStyle(excluded ? Color.red : Color.accentColor)
                                    .background((excluded ? Color.red : Color.accentColor).opacity(0.11),in:Capsule())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            Spacer(minLength: 1)
            if model.loading { ProgressView().controlSize(.small) }
            else if model.total > 0 { Label(model.total.formatted(), systemImage:"square.grid.2x2").monospacedDigit().foregroundStyle(.secondary).help("Results on Steam") }
            Link(destination:model.direct ? (model.items.first?.url ?? model.browseURL) : model.browseURL) {
                Image(systemName:"arrow.up.right.square")
            }.help("Open on Steam")
        }.frame(height:26)
    }

    @ViewBuilder private var activity: some View {
        if let item = model.active, !model.showingLogin {
            HStack {
                if let n = model.progress {
                    ProgressView(value:Double(n),total:100).frame(width:105)
                    Text("\(n)%").monospacedDigit()
                } else { ProgressView().controlSize(.small) }
                Text(item.title).lineLimit(1)
                Text(model.status).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.cancel() }
            }
        } else if let text = model.problem {
            HStack {
                Text(text).foregroundStyle(.orange)
                Spacer()
                Button("Close") { model.problem = nil }
            }
        } else if !model.status.isEmpty && !model.showingLogin {
            Label(model.status,systemImage:"checkmark.circle.fill").foregroundStyle(.green).lineLimit(1)
        }
    }

    @ViewBuilder private var results: some View {
        if model.loading {
            Spacer()
            ProgressView("Connecting to Steam Workshop…")
            Spacer()
        } else if model.items.isEmpty {
            Spacer()
            Image(systemName:"magnifyingglass").font(.largeTitle).foregroundStyle(.secondary)
            Text(model.browseError ?? String(localized:"No matching items"))
            HStack {
                Button("Retry") { model.browse(model.page,submit:false) }
                Button("Reset filters") { model.filters = WorkshopFilters(); model.query = ""; model.browse() }
                Link("Open on Steam",destination:model.browseURL)
            }
            if model.pages > 1 { pageBar }
            Spacer()
        } else {
            ScrollView {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:210,maximum:350),spacing:12)],spacing:14) {
                    ForEach(model.items) { item in tile(item) }
                }.padding(3)
            }.id(model.items.first?.id)
            if !model.direct { pageBar }
        }
    }

    private var pageBar: some View {
        HStack(spacing:14) {
            Button { model.browse(1,submit:false) } label:{Image(systemName:"chevron.backward.2")}.disabled(model.page<=1)
            Button("Previous") { model.browse(model.page-1,submit:false) }.disabled(model.page<=1)
            Text("\(model.page) / \(model.pages)").monospacedDigit().foregroundStyle(.secondary)
            Button("Next") { model.browse(model.page+1,submit:false) }.disabled(model.page>=model.pages)
            Button { model.browse(model.pages,submit:false) } label:{Image(systemName:"chevron.forward.2")}.disabled(model.page>=model.pages)
        }
    }
    private func tile(_ item: WorkshopItem) -> some View {
        let known = library.wallpapers.contains { $0.wallpaperDirectory.lastPathComponent == item.id }
        return VStack(alignment: .leading, spacing: 7) {
            Color.black.opacity(0.16)
                .aspectRatio(16/9, contentMode: .fit)
                .overlay {
                    AsyncImage(url: item.preview) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                        else { Image(systemName: "photo").font(.title).foregroundStyle(.secondary) }
                    }
                }.clipped().clipShape(RoundedRectangle(cornerRadius: 7))
                // scaledToFill can draw outside the preview's layout bounds.
                // Clipping affects pixels, not SwiftUI's hit-testing region.
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Link(destination: item.url) {
                Text(item.title).lineLimit(1).truncationMode(.tail).font(.headline)
            }.help(item.title)
            HStack {
                Text(item.bytes > 0 ? ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file) : item.id)
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if item.canApply {
                    Button(known ? String(localized: "Apply") : String(localized: "Download & Apply")) { request(item) }
                        .buttonStyle(.borderedProminent).disabled(model.busy)
                } else {
                    Link("Open on Steam",destination:item.url).font(.callout)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
