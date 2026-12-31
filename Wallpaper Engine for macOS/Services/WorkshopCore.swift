import Foundation

/// Public Steam Community metadata, not a Steam login or a source of download URLs.
struct WorkshopItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let preview: URL?
    let bytes: Int64
    let kind: String
    var canApply: Bool { ["Scene","Video","Workshop"].contains(kind) }

    var url: URL { URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=" + id)! }

    static func parseID(_ input: String) -> String? {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var value = raw
        if let c = URLComponents(string: raw), c.scheme != nil {
            guard c.scheme == "https", c.host?.lowercased() == "steamcommunity.com",
                  c.user == nil, c.password == nil, c.port == nil,
                  ["/sharedfiles/filedetails", "/workshop/filedetails"].contains(
                    c.path.hasSuffix("/") ? String(c.path.dropLast()) : c.path
                  ), let items = c.queryItems?.filter({ $0.name == "id" }),
                  items.count == 1, let id = items.first?.value else { return nil }
            value = id
        }
        guard let n = UInt64(value), n > 0, n < UInt64.max, String(n) == value else { return nil }
        return value
    }
}

enum WorkshopError: LocalizedError {
    case signIn, catalog, invalid, unsupported, conflict, missing, package, provider, denied, expired, timeout, incomplete
    var errorDescription: String? {
        switch self {
        case .signIn: return String(localized: "Sign-in failed. Check your Steam account or try the QR code.")
        case .catalog: return String(localized: "Steam Workshop is unavailable. Retry or paste a Workshop link.")
        case .invalid: return String(localized: "Not a valid Wallpaper Engine item.")
        case .unsupported: return String(localized: "Only scenes and videos can be applied automatically. Websites and apps will not run.")
        case .conflict: return String(localized: "This folder belongs to another item. Its contents were left intact.")
        case .missing: return String(localized: "The item is incomplete or Steam is still downloading it.")
        case .package: return String(localized: "The download tool failed verification and was not run.")
        case .provider: return String(localized: "Could not prepare the download tool. Check your connection to GitHub.")
        case .denied: return String(localized: "Steam could not download this item. Check that your account owns Wallpaper Engine and has access to the item.")
        case .expired: return String(localized: "Your Steam session has expired or the account does not match. Scan again.")
        case .timeout: return String(localized: "Steam timed out. Check your connection and retry.")
        case .incomplete: return String(localized: "Could not import this item. Your current wallpaper has not changed.")
        }
    }
}

/// Only the three Steam ratings are tags. The two browsing modes stay local.
enum WorkshopAgeRating: String, CaseIterable, Sendable {
    case standard = "Standard ratings"
    case all = "All ratings"
    case everyone = "Everyone"
    case questionable = "Questionable"
    case mature = "Mature"

    var tag: String? {
        switch self {
        case .standard, .all: return nil
        case .everyone, .questionable, .mature: return rawValue
        }
    }

    func matches(_ labels: [String]) -> Bool {
        let mature = labels.contains(Self.mature.rawValue)
        switch self {
        case .standard: return !mature
        case .all: return true
        case .mature: return mature
        case .everyone, .questionable: return !mature && labels.contains(rawValue)
        }
    }
}

/// Steam's published tags use English identifiers even when the UI is localized.
struct WorkshopFilters: Equatable, Sendable {
    var kind = "Scene"
    var category = "Wallpaper"
    var sort = "trend"
    var days = 7
    var resolution = ""
    var rating: WorkshopAgeRating = .standard
    var included = Set<String>()
    var excluded = Set<String>()
    var assetType = ""
    static let features = ["Approved", "Audio responsive", "Customizable", "3D", "HDR", "Media Integration", "Video Texture", "Puppet Warp", "User Shortcut", "Asset Pack"]
    static let genres = ["Anime", "Landscape", "Game", "Nature", "Music", "Relaxing", "Cyberpunk", "Sci-Fi", "Fantasy", "Abstract", "Animal", "Cartoon", "CGI", "Girls", "Guys", "Medieval", "Memes", "MMD", "Pixel art", "Retro", "Sports", "Technology", "Television", "Vehicle", "Unspecified"]
    static let resolutions = ["Standard Definition","1280 x 720","1366 x 768","1920 x 1080","2560 x 1440","3840 x 2160",
        "Ultrawide Standard Definition","Ultrawide 2560 x 1080","Ultrawide 3440 x 1440",
        "Dual Standard Definition","Dual 3840 x 1080","Dual 5120 x 1440","Dual 7680 x 2160",
        "Triple Standard Definition","Triple 4096 x 768","Triple 5760 x 1080","Triple 7680 x 1440","Triple 11520 x 2160",
        "Portrait Standard Definition","Portrait 720 x 1280","Portrait 1080 x 1920","Portrait 1440 x 2560","Portrait 2160 x 3840",
        "Dynamic resolution","Other resolution"]
    static let assetTypes = ["Particle","Image","Sound","Model","Text","Sprite","Fullscreen","Composite","Script","Effect","Scripted Layer"]
    static let assetGenres = ["Audio Visualizer","Background","Character","Clock","Fire","Interactive","Magic","Post Processing","Smoke","Space"]
    static let scriptTypes = ["Boolean","Number","Vec2","Vec3","Vec4","String","No Animation","Oversized"]
    static let periods = [1,7,30,90,180,365,-1]
    var tags: [String] {
        [kind,category,resolution,rating.tag ?? "",assetType].filter { !$0.isEmpty } + included.sorted()
    }
    var chips: [String] {
        let extra = rating == .all ? [rating.rawValue] : []
        return tags.filter { $0 != category } + extra + excluded.sorted()
    }
    mutating func toggle(_ tag: String, excluding: Bool) {
        if excluding {
            included.remove(tag)
            if !excluded.insert(tag).inserted { excluded.remove(tag) }
        } else {
            excluded.remove(tag)
            if !included.insert(tag).inserted { included.remove(tag) }
        }
    }
    mutating func remove(_ tag: String) {
        if tag == kind { kind = "" }
        if tag == resolution { resolution = "" }
        if tag == rating.rawValue { rating = .standard }
        if tag == assetType { assetType = "" }
        included.remove(tag)
        excluded.remove(tag)
    }
    mutating func selectCategory(_ next: String) {
        guard next != category else { return }
        category = next
        kind = next == "Wallpaper" ? "Scene" : ""
        assetType = ""; resolution = ""; included = []; excluded = []
    }
    func url(query: String, page: Int) -> URL {
        var c = URLComponents(string: "https://steamcommunity.com/workshop/browse/")!
        var fields: [URLQueryItem] = [
            .init(name: "appid", value: "431960"), .init(name: "section", value: "readytouseitems"),
            .init(name: "browsesort", value: sort), .init(name: "p", value: String(max(1,page))),
            .init(name: "searchtext", value: String(query.prefix(180))), .init(name: "l", value: "schinese")
        ]
        if sort == "trend" { fields.append(.init(name: "days", value: String(days))) }
        fields += tags.map { .init(name: "requiredtags[]", value: $0) }
        var omitted = excluded
        if rating == .standard { omitted.insert(WorkshopAgeRating.mature.rawValue) }
        fields += omitted.sorted().map { .init(name: "excludedtags[]", value: $0) }
        c.queryItems = fields
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }
}

struct WorkshopPage: Sendable {
    let items: [WorkshopItem]
    let pages: Int

    let total: Int
    static func url(query: String, kind: String, sort: String, page: Int) -> URL {
        var filters = WorkshopFilters()
        filters.kind = kind
        filters.sort = sort
        return filters.url(query: query, page: page)
    }

    static func decode(_ data: Data, kind: String, rating: WorkshopAgeRating = .standard) throws -> Self {
        typealias Object = [String: Any]
        guard data.count < 10_000_000, let html = String(data: data, encoding: .utf8),
              let marker = html.range(of: "id=\"valve-ssr-data\""),
              let from = html[marker.upperBound...].firstIndex(of: ">"),
              let to = html[from...].range(of: "</script>")?.lowerBound,
              let root = try? JSONSerialization.jsonObject(with: Data(html[html.index(after: from)..<to].utf8)) as? Object,
              let ctx = root["renderContext"] as? Object,
              let encoded = ctx["queryData"] as? String,
              let content = try? JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? Object,
              let queries = content["queries"] as? [Object],
              let query = queries.first(where: { row in
                  guard let key = row["queryKey"] as? [Any], key.count >= 2,
                        key[0] as? String == "workshop_browse", let params = key[1] as? Object else { return false }
                  return params["appid"] as? Int == 431960
              }),
              let state = query["state"] as? Object, let response = state["data"] as? Object,
              response["eresult"] as? Int == 1,
              let results = response["results"] as? [Object] else { throw WorkshopError.catalog }
        var ids = Set<String>()
        let items = results.compactMap { row -> WorkshopItem? in
            guard row["consumer_appid"] as? Int == 431960, row["file_type"] as? Int == 0,
                  row["banned"] as? Bool != true,
                  let raw = row["publishedfileid"] as? String, let id = WorkshopItem.parseID(raw),
                  let title = row["title"] as? String,
                  let tags = row["tags"] as? [Object] else { return nil }
            let labels = tags.compactMap { $0["tag"] as? String }
            guard (kind.isEmpty || labels.contains(kind)), rating.matches(labels), ids.insert(id).inserted else { return nil }
            let format = ["Asset","Preset","Scene","Video","Web","Application"].first(where: labels.contains) ?? "Other"
            var preview: URL?
            if let s = row["preview_url"] as? String, var parts = URLComponents(string: s),
               parts.scheme == "https", let host = parts.host,
               ["images.steamusercontent.com","steamuserimages-a.akamaihd.net","images.akamai.steamusercontent.com"].contains(host),
               parts.port == nil, parts.user == nil, parts.password == nil {
                parts.query = "imw=440&imh=248&ima=fit&impolicy=Letterbox"
                preview = parts.url
            }
            let size = Int64(row["file_size"] as? String ?? "") ?? 0
            return WorkshopItem(id: id, title: String(title.prefix(200)), preview: preview, bytes: max(0,size), kind: format)
        }
        return Self(items: items, pages: max(1, response["total_pages"] as? Int ?? 1), total: response["total_count"] as? Int ?? items.count)
    }
}

/// Only install a completed item. Hidden staging lives on the library's volume,
/// so the scanner sees either the original directory or the complete new one.
enum WorkshopLibrary {
    static func validate(_ dir: URL, id: String) throws -> Data {
        guard WorkshopItem.parseID(id) == id else { throw WorkshopError.invalid }
        let fm = FileManager.default
        guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw WorkshopError.invalid }
        var failed = false
        guard let files = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey],
                                        errorHandler: { _,_ in failed = true; return false }) else { throw WorkshopError.missing }
        for case let file as URL in files {
            try Task.checkCancellation()
            let v = try file.resourceValues(forKeys: [.isSymbolicLinkKey,.isRegularFileKey,.isDirectoryKey])
            guard v.isSymbolicLink == false, v.isRegularFile == true || v.isDirectory == true else { throw WorkshopError.invalid }
        }
        guard !failed else { throw WorkshopError.invalid }
        let descriptor = dir.appendingPathComponent("project.json")
        guard let n = try descriptor.resourceValues(forKeys: [.fileSizeKey]).fileSize, n > 0, n <= 16_777_216 else { throw WorkshopError.invalid }
        let bytes = try Data(contentsOf: descriptor)
        guard let json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let type = (json["type"] as? String)?.lowercased(), let file = json["file"] as? String else { throw WorkshopError.invalid }
        if let declared = json["workshopid"], String(describing: declared) != id { throw WorkshopError.conflict }
        func safe(_ s: String) -> Bool {
            !s.isEmpty && !s.hasPrefix("/") && !s.contains("\\") && !s.contains(":") && !s.contains("\0")
                && !s.split(separator: "/").contains("..")
        }
        let preview = json["preview"] as? String ?? ""
        guard safe(file), preview.isEmpty || safe(preview) else { throw WorkshopError.invalid }
        switch type {
        case "scene":
            let reader = try WEContentReaderFactory.makeReader(for: dir)
            guard reader.contains("scene.json"), try JSONSerialization.jsonObject(with: reader.read("scene.json")) is [String: Any]
            else { throw WorkshopError.missing }
        case "video":
            let path = dir.appendingPathComponent(file)
            let v = try path.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey])
            guard v.isRegularFile == true, (v.fileSize ?? 0) > 0,
                  ["mp4","webm","mov","m4v","mkv"].contains(path.pathExtension.lowercased()) else { throw WorkshopError.missing }
        default: throw WorkshopError.unsupported
        }
        return bytes
    }

    static func install<T>(from source: URL, id: String, library: URL, decode: (Data) throws -> T) throws -> (URL,T) {
        guard WorkshopItem.parseID(id) == id else { throw WorkshopError.invalid }
        let fm = FileManager.default
        let dest = library.appendingPathComponent(id, isDirectory: true)
        if fm.fileExists(atPath: dest.path) {
            let data = try validate(dest, id: id)
            return (dest, try decode(data))
        }
        _ = try validate(source, id: id)
        let stage = library.appendingPathComponent(".workshop-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        for file in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            try Task.checkCancellation()
            if [".DepotDownloader",".DS_Store"].contains(file.lastPathComponent) { continue }
            try fm.copyItem(at: file, to: stage.appendingPathComponent(file.lastPathComponent))
        }
        let project = try decode(validate(stage, id: id))
        try Task.checkCancellation()
        try fm.moveItem(at: stage, to: dest)
        return (dest,project)
    }
}

struct WorkshopLogin: Sendable {
    let account: String
    let useSaved: Bool
    var interactive = false
    var persist: Bool? = nil
    var remember: Bool { persist ?? !account.isEmpty }
    var usesQR: Bool { !interactive && !(useSaved && remember) }
    var valid: Bool {
        (!interactive || !account.isEmpty) && account.utf8.count <= 64 && account.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
        }
    }

    func arguments(id: String?, folder: URL) throws -> [String] {
        guard valid else { throw WorkshopError.invalid }
        if let id, WorkshopItem.parseID(id) != id { throw WorkshopError.invalid }
        let auth = usesQR ? ["-qr"] : ["-username", account]
        let target = id.map { ["-pubfile", $0] } ?? ["-manifest-only"]
        let common = ["-app","431960","-dir",folder.path,"-os","windows","-loginid","43196055","-max-downloads","4"]
        return common + target + auth + (remember ? ["-remember-password"] : [])
    }
}

/// Decode only the ASCII matrix emitted by DepotDownloader. Never persist a
/// login challenge, a console transcript, or any Steam session data here.
struct WorkshopConsole {
    enum Event: Sendable, Equatable {
        case qr([[Bool]]), authenticated, progress(Int), expired, denied, mobile, guardCode, account(String)
    }
    private var rows: [[Bool]] = []
    private var expecting = false
    private var lastProgress = -1
    private var awaitingQR: Bool
    private var authenticated = false

    init(requiresQR: Bool = false) {
        awaitingQR = requiresQR
    }

    // DepotDownloader 3.4.0 prints "Done!" for both transport connection
    // and logon. Only these complete lines are specific to a logged-in session.
    private static func confirmsLogon(_ line: String) -> Bool {
        let fields = line.split(separator: " ")
        guard fields.count == 5 else { return false }
        if fields.prefix(4).elementsEqual(["Using", "Steam3", "suggested", "CellID:"]) {
            return UInt32(fields[4]) != nil
        }
        return fields[0] == "Got" && UInt32(fields[1]) != nil &&
            fields.suffix(3).elementsEqual(["licenses", "for", "account!"])
    }

    // Console.Write prompts do not end in a newline. Never forward the raw text,
    // since even an error may contain a user's email address or account name.
    static func prompt(_ pending: String) -> Event? {
        if pending.contains("Enter account password for") && pending.hasSuffix(": ") { return .expired }
        if pending.hasSuffix(": ") && (pending.contains("Please enter your 2-factor auth code") ||
            pending.contains("Please enter your 2 factor auth code") || pending.contains("Please enter the auth code sent") ||
            pending.contains("Please enter the authentication code sent")) { return .guardCode }
        return nil
    }

    mutating func consume(_ line: String) -> Event? {
        if line.contains("Use the Steam Mobile App to confirm") { return .mobile }
        if line.contains("Failed to authenticate with Steam") { return .expired }
        if let start = line.range(of: "Next time you can login with -username ") {
            let name = String(line[start.upperBound...].prefix { !$0.isWhitespace })
            if !name.isEmpty && WorkshopLogin(account: name, useSaved: true).valid { return .account(name) }
        }
        if line.contains("Steam Mobile App to sign in with this QR code") {
            expecting = true
            rows.removeAll()
            return nil
        }
        if expecting && !line.isEmpty {
            let chars = Array(line)
            if (42...370).contains(chars.count), chars.count.isMultiple(of: 2),
               chars.allSatisfy({ $0 == " " || $0 == "█" }) {
                let row = stride(from: 0, to: chars.count, by: 2).map { chars[$0] == "█" }
                if let first = rows.first, first.count != row.count { rows.removeAll() }
                rows.append(row)
                guard rows.count == row.count else { return nil }
                expecting = false
                defer { rows.removeAll() }
                awaitingQR = false
                return .qr(rows)
            }
            expecting = false
            rows.removeAll()
        }
        if !awaitingQR && !authenticated && Self.confirmsLogon(line) {
            authenticated = true
            return .authenticated
        }
        if line.contains("Enter account password") || line.contains("Unable to login") ||
            line.contains("Expired") || line.contains("InvalidPassword") { return .expired }
        if line.contains("AccessDenied") || line.contains("does not have a license") ||
            line.contains("Unable to locate manifest") || line.contains("Failed to download") ||
            line.contains("Error:") { return .denied }
        if authenticated, let percent = line.firstIndex(of: "%"), line.distance(from: line.startIndex, to: percent)<12,
           let v = Double(line[..<percent].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",",with: ".")),
           (0...100).contains(v), Int(v) > lastProgress {
            lastProgress = Int(v)
            return .progress(Int(v))
        }
        return nil
    }
}

/// Information tied to one public Workshop item, independent of Steam sign-in.
struct WorkshopAttribution: Equatable, Sendable {
    let author: String?
    let avatar: URL?
    let stars: Int?
    let votes: Int?

    static func itemID(declared: String?, link: String?, folder: String) -> String? {
        if let declared, let id = WorkshopItem.parseID(declared) { return id }
        if let link, let id = WorkshopItem.parseID(link) { return id }
        return WorkshopItem.parseID(folder)
    }

    static func decode(_ data: Data, id: String) -> Self? {
        guard WorkshopItem.parseID(id) == id, data.count <= 4_000_000,
              let html = String(data: data, encoding: .utf8),
              !html.localizedCaseInsensitiveContains("<!ENTITY"),
              html.contains("var publishedfileid = '" + id + "';"),
              let doc = try? XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        else { return nil }
        func first(_ node: XMLNode, _ path: String) -> XMLNode? {
            try? node.nodes(forXPath: path).first
        }
        func text(_ node: XMLNode, _ path: String) -> String? {
            guard let value = first(node, path)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return value
        }
        guard first(doc, "//a[@href='https://steamcommunity.com/app/431960/workshop/']") != nil else { return nil }
        let creator = first(doc, "(//div[@class='creatorsBlock']//div[@data-miniprofile])[1]")
        let author = creator.flatMap { text($0, ".//div[@class='friendBlockContent']/text()[1]") }
        var avatar: URL?
        if let creator, author != nil,
           let src = text(creator, ".//div[contains(concat(' ',normalize-space(@class),' '),' playerAvatar ')]/img/@src"),
           let url = URL(string: src), url.scheme == "https",
           ["avatars.steamstatic.com","avatars.akamai.steamstatic.com","avatars.fastly.steamstatic.com",
            "avatars.cloudflare.steamstatic.com","avatars.steamusercontent.com"].contains(url.host),
           url.user == nil, url.password == nil, url.port == nil,
           url.path.range(of: #"^/[a-fA-F0-9]{40}(_medium|_full)?\.jpg$"#, options: .regularExpression) != nil {
            avatar = url
        }
        // Use Steam's displayed star asset, not the age tag or a guessed vote ratio.
        var stars: Int?
        var votes: Int?
        if let rating = first(doc, "//div[@class='ratingSection']"),
           let src = text(rating, ".//div[@class='fileRatingDetails']/img/@src"),
           let asset = URL(string: src)?.lastPathComponent,
           let value = (1...5).first(where: { asset == "\($0)-star_large.png" }) {
            stars = value
            if let label = text(rating, ".//div[@class='numRatings']"),
               let count = Int(label.prefix { $0.isNumber || $0 == "," }.filter(\.isNumber)), count > 0 {
                votes = count
            }
        }
        guard author != nil || stars != nil else { return nil }
        return Self(author: author.map { String($0.prefix(128)) }, avatar: avatar, stars: stars, votes: votes)
    }
}

/// Fetch only the visible selection. Keep the cache in memory, never in project.json.
actor WorkshopAttributionStore {
    static let shared = WorkshopAttributionStore()
    private var recent: [String: (until: Date, value: WorkshopAttribution?)] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config)
    }()

    func lookup(_ id: String) async -> WorkshopAttribution? {
        guard WorkshopItem.parseID(id) == id,
              let url = URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)&l=english")
        else { return nil }
        if let hit = recent[id], hit.until > Date() { return hit.value }
        do {
            let (data, response) = try await session.data(from: url)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let target = http.url, WorkshopItem.parseID(target.absoluteString) == id else { return nil }
            let value = WorkshopAttribution.decode(data, id: id)
            if recent.count >= 100, let oldest = recent.min(by: { $0.value.until < $1.value.until }) {
                recent.removeValue(forKey: oldest.key)
            }
            recent[id] = (Date().addingTimeInterval(value == nil ? 60 : 900), value)
            return value
        } catch {
            return nil
        }
    }
}

// MARK: - Workshop command grammar (shared by the client and the running app)

struct WorkshopCommand: Sendable {
    enum Action: String { case list, open, apply, status }
    enum Invalid: Error { case arguments }
    let action: Action
    private(set) var filters = WorkshopFilters()
    private(set) var query = ""
    private(set) var page = 1
    private(set) var id: String?

    static let help = """
    Wallpaper Engine workshop list|open [--query TEXT] [--page N] [--type scene|video|all]
      [--sort trend|recent|subscribed|updated|rated] [--days 1|7|30|90|180|365|all]
      [--rating standard|everyone|questionable|mature|all] [--resolution "3840 x 2160"]
      [--include TAG]... [--exclude TAG]...
    Wallpaper Engine workshop apply ID_OR_STEAM_URL [--type scene|video]
    Wallpaper Engine workshop status ID_OR_STEAM_URL
    Defaults: Scene, trend over 7 days. --days is only valid for trend.
    Sign in and remember your account in Workshop before downloading new items.
    """
    init(_ args: [String]) throws {
        guard args.count <= 80, args.allSatisfy({ $0.utf8.count <= 1024 }),
              let verb = args.first, let action = Action(rawValue: verb) else { throw Invalid.arguments }
        self.action = action
        var rest = args.dropFirst()
        if action == .apply || action == .status {
            guard let raw = rest.popFirst(), let id = WorkshopItem.parseID(raw) else { throw Invalid.arguments }
            self.id = id
        }
        var seen = Set<String>()
        func match(_ value: String, _ options: [String]) throws -> String {
            guard let tag = options.first(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
            else { throw Invalid.arguments }
            return tag
        }
        while let key = rest.popFirst() {
            guard action != .status, action != .apply || key == "--type",
                  let value = rest.popFirst(), !value.isEmpty,
                  seen.insert(key).inserted || key == "--include" || key == "--exclude"
            else { throw Invalid.arguments }
            switch key {
            case "--query":
                guard value.count <= 180, !value.contains("://") else { throw Invalid.arguments }
                query = value
            case "--page":
                guard let n = Int(value), (1...10000).contains(n) else { throw Invalid.arguments }
                page = n
            case "--days":
                guard let n = value == "all" ? -1 : Int(value), WorkshopFilters.periods.contains(n)
                else { throw Invalid.arguments }
                filters.days = n
            case "--sort":
                let sorts = ["trend":"trend", "recent":"mostrecent", "updated":"lastupdated",
                             "rated":"toprated", "subscribed":"totaluniquesubscribers"]
                guard let sort = sorts[value] else { throw Invalid.arguments }
                filters.sort = sort
            case "--rating":
                guard let rating = WorkshopAgeRating.allCases.first(where: {
                    $0.rawValue.lowercased().split(separator: " ").first.map(String.init) == value
                }) else { throw Invalid.arguments }
                filters.rating = rating
            case "--type":
                if value == "all", action != .apply { filters.kind = "" }
                else { filters.kind = try match(value, ["Scene","Video"]) }
            case "--resolution":
                filters.resolution = try match(value, WorkshopFilters.resolutions)
            case "--include", "--exclude":
                let tag = try match(value, WorkshopFilters.features + WorkshopFilters.genres)
                guard !filters.included.contains(tag), !filters.excluded.contains(tag) else { throw Invalid.arguments }
                filters.toggle(tag, excluding: key == "--exclude")
            default: throw Invalid.arguments
            }
        }
        guard filters.sort == "trend" || !seen.contains("--days") else { throw Invalid.arguments }
    }
}
