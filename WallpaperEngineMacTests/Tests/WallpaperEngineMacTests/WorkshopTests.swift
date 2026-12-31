import XCTest
@testable import WallpaperEngineMacSourcesUnderTest

final class WorkshopTests: XCTestCase {
    let fm = FileManager.default
    private var root: URL!
    private var library: URL!
    private var source: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        source = root.appendingPathComponent("source", isDirectory: true)
        library = root.appendingPathComponent("library", isDirectory: true)
        for dir in try [XCTUnwrap(source),XCTUnwrap(library)] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func fixture(type: String = "scene", file: String = "scene.json", id: String = "42") throws {
        let json = ["workshopid":id,"type":type,"file":file,"title":"Sky","preview":"cover.jpg"]
        try JSONSerialization.data(withJSONObject: json).write(to: source.appendingPathComponent("project.json"))
        try Data("{}".utf8).write(to: source.appendingPathComponent("scene.json"))
    }
    private func install() throws -> URL {
        try WorkshopLibrary.install(from: source, id: "42", library: library) { $0 }.0
    }

    func testIDOrOfficialLinkOnly() {
        XCTAssertEqual(WorkshopItem.parseID(" 42\n"), "42")
        XCTAssertEqual(WorkshopItem.parseID("https://steamcommunity.com/sharedfiles/filedetails/?id=42&l=english"), "42")
        XCTAssertEqual(WorkshopItem.parseID("https://steamcommunity.com/workshop/filedetails?id=42"), "42")
        for invalid in ["0","00","-1","4 2","../2","1;echo","18446744073709551616",
                        "https://steamcommunity.com.evil.example/sharedfiles/filedetails/?id=42",
                        "https://steamcommunity.com/sharedfiles/filedetails/?id=42&id=7"] {
            XCTAssertNil(WorkshopItem.parseID(invalid))
        }
    }

    func testSearchKeepsTagsAndEncodesQuery() throws {
        let u = WorkshopPage.url(query: "A+B & 海", kind: "Scene", sort: "trend", page: 2)
        let q = try XCTUnwrap(URLComponents(url:u,resolvingAgainstBaseURL:false)?.queryItems)
        XCTAssertEqual(u.host,"steamcommunity.com")
        XCTAssertEqual(q.first{$0.name=="appid"}?.value,"431960")
        XCTAssertEqual(q.first{$0.name=="p"}?.value,"2")
        XCTAssertEqual(q.first{$0.name=="requiredtags[]"}?.value,"Scene")
        XCTAssertEqual(q.first{$0.name=="searchtext"}?.value,"A+B & 海")
        XCTAssertTrue(u.absoluteString.contains("%2B"))
    }

    func testAgeRatingQueryAndReset() throws {
        var f = WorkshopFilters()
        f.toggle("HDR", excluding: true)
        func values(_ name: String) throws -> [String] {
            let url = f.url(query: "Sky", page: 2)
            let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return fields.filter { $0.name == name }.compactMap(\.value)
        }
        XCTAssertEqual(try values("excludedtags[]"), ["HDR", "Mature"])
        XCTAssertEqual(f.chips, ["Scene", "HDR"])
        for rating in [WorkshopAgeRating.everyone, .questionable, .mature] {
            f.rating = rating
            XCTAssertEqual(try values("requiredtags[]"), ["Scene", "Wallpaper", rating.rawValue])
            XCTAssertEqual(try values("excludedtags[]"), ["HDR"])
            XCTAssertTrue(f.chips.contains(rating.rawValue))
            f.remove(rating.rawValue)
            XCTAssertEqual(f.rating, .standard)
        }
        f.rating = .all
        XCTAssertEqual(try values("requiredtags[]"), ["Scene", "Wallpaper"])
        XCTAssertEqual(try values("excludedtags[]"), ["HDR"])
        XCTAssertTrue(f.chips.contains(f.rating.rawValue))
        f.remove(f.rating.rawValue)
        XCTAssertEqual(try values("excludedtags[]"), ["HDR", "Mature"])
    }

    func testAgeRatingOnMixedSteamResponse() throws {
        func row(_ id: String, _ tags: [String], banned: Bool = false) -> [String: Any] {
            ["publishedfileid": id, "consumer_appid": 431960, "file_type": 0, "banned": banned,
             "title": "Fixture", "tags": tags.map { ["tag": $0] }]
        }
        let rows = [row("1", ["Scene", "Everyone"]), row("2", ["Scene", "Questionable"]),
                    row("3", ["Scene", "Mature"]), row("3", ["Scene", "Mature"]),
                    row("4", ["Scene"]), row("5", ["Video", "Mature"]),
                    row("6", ["Scene", "Mature"], banned: true), row("7", ["Scene", "Everyone", "Mature"])]
        let key: [Any] = ["workshop_browse", ["appid":431960], 1]
        let query: [String: Any] = ["queryKey": key, "state": ["data": ["eresult": 1, "results": rows]]]
        let data = try JSONSerialization.data(withJSONObject: ["queries": [query]])
        let root = ["renderContext": ["queryData": String(decoding: data, as: UTF8.self)]]
        let json = try JSONSerialization.data(withJSONObject: root)
        let html = Data("<script id=\"valve-ssr-data\">".utf8) + json + Data("</script>".utf8)
        func ids(_ rating: WorkshopAgeRating) throws -> [String] {
            try WorkshopPage.decode(html, kind: "Scene", rating: rating).items.map(\.id)
        }
        XCTAssertEqual(try ids(.standard), ["1", "2", "4"])
        XCTAssertEqual(try ids(.all), ["1", "2", "3", "4", "7"])
        XCTAssertEqual(try ids(.everyone), ["1"])
        XCTAssertEqual(try ids(.questionable), ["2"])
        XCTAssertEqual(try ids(.mature), ["3", "7"])
    }

    func testSteamPageFilteringAndDeduplication() throws {
        func encode(_ obj: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject:obj),as:UTF8.self) }
        let row: [String:Any] = ["publishedfileid":"49","consumer_appid":431960,"title":"Rain",
            "banned":false,"file_type":0,"tags":[["tag":"Scene"]],"file_size":"120","preview_url":"https://example.org/p.png"]
        var bad = row;bad["publishedfileid"]="50";bad["consumer_appid"]=123
        var banned = row;banned["publishedfileid"]="51";banned["banned"]=true
        let results: [String:Any] = ["results":[row,bad,row,banned],"total_pages":3,"eresult":1]
        let key: [Any] = ["workshop_browse",["appid":431960],1]
        let query: [String:Any] = ["queryKey":key,"state":["data":results]]
        let envelope = try encode(["renderContext":["queryData":try encode(["queries":[query]])]])
        let html = Data(("<script id=\"valve-ssr-data\">"+envelope+"</script>").utf8)
        let page = try WorkshopPage.decode(html, kind:"Scene")
        XCTAssertEqual(page.pages,3)
        XCTAssertEqual(page.items.map(\.id),["49"])
        XCTAssertEqual(page.items.first?.bytes,120)
        XCTAssertNil(page.items.first?.preview)
        XCTAssertTrue(try WorkshopPage.decode(html,kind:"Video").items.isEmpty)
        XCTAssertThrowsError(try WorkshopPage.decode(Data("blocked".utf8),kind:"Scene"))
    }

    func testInstallSceneAndSkipDownloaderMetadata() throws {
        try fixture()
        try Data([1]).write(to:source.appendingPathComponent(".DepotDownloader"))
        let dir = try install()
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("scene.json").path))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent(".DepotDownloader").path))
        XCTAssertTrue(fm.fileExists(atPath:source.appendingPathComponent("scene.json").path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath:library.path),["42"])
    }
    func testExistingItemNotOverwritten() throws {
        try fixture()
        let dir = try install()
        try Data("preserved".utf8).write(to:dir.appendingPathComponent("local"))
        try fixture(type:"application")
        XCTAssertEqual(try install(), dir)
        XCTAssertEqual(try String(contentsOf:dir.appendingPathComponent("local"),encoding:.utf8),"preserved")
    }
    func testPartialVideoNotPublished() throws {
        try fixture(type:"video",file:"preview.mp4")
        XCTAssertThrowsError(try install())
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:library.path).isEmpty)
        try Data([1,2]).write(to:source.appendingPathComponent("preview.mp4"))
        XCTAssertEqual(try install().lastPathComponent,"42")
    }
    func testRejectWebAndAppRegardlessOfCase() throws {
        for t in ["WEB","Application","script"] {
            try fixture(type:t)
            XCTAssertThrowsError(try install())
        }
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:library.path).isEmpty)
    }
    func testRejectTraversalMismatchedItemAndSymlink() throws {
        try fixture(file:"../x")
        XCTAssertThrowsError(try install())
        try fixture(id:"43")
        XCTAssertThrowsError(try install())
        try fixture()
        try fm.createSymbolicLink(at:source.appendingPathComponent("elsewhere"),withDestinationURL:root)
        XCTAssertThrowsError(try install())
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:library.path).isEmpty)
    }
    func testDecoderFailureLeavesNoPartialFolder() throws {
        try fixture()
        XCTAssertThrowsError(try WorkshopLibrary.install(from:source,id:"42",library:library) { _ -> Data in
            throw WorkshopError.invalid
        })
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:library.path).isEmpty)
    }
    func testLoginAndCancellationInputs() throws {
        let oneTime = WorkshopLogin(account:"", useSaved:false)
        let args = try oneTime.arguments(id:"42",folder:source)
        XCTAssertTrue(args.contains("-qr"))
        XCTAssertFalse(args.contains("-password"))
        XCTAssertFalse(args.contains("-remember-password"))
        let saved = try WorkshopLogin(account:"tester_123",useSaved:true).arguments(id:"42",folder:source)
        XCTAssertTrue(saved.contains("-username"))
        XCTAssertFalse(saved.contains("-qr"))
        XCTAssertTrue(saved.contains("-remember-password"))
        XCTAssertThrowsError(try oneTime.arguments(id:"-username",folder:source))
        XCTAssertThrowsError(try WorkshopLogin(account:"-password",useSaved:true).arguments(id:"42",folder:source))
    }
    func testTransportIsNotSteamSignIn() {
        var stream = WorkshopConsole(requiresQR: true)
        for line in ["Connecting to Steam3... Done!", "Retrying Steam3 connection... Done!",
                     " Done!", "Logging in with QR code...", " 10.2% file", "Got license list",
                     "Using Steam3 suggested CellID: 1", "Got 17 licenses for account!"] {
            XCTAssertNil(stream.consume(line), line)
        }
        XCTAssertNil(stream.consume("Use the Steam Mobile App to sign in with this QR code:"))
        XCTAssertNil(stream.consume(String(repeating: "██", count: 25)))
        XCTAssertNil(stream.consume(" Done!"))
        XCTAssertNil(stream.consume("Using Steam3 suggested CellID: 9"))
        XCTAssertEqual(stream.consume("Failed to authenticate with Steam: expired"), .expired)
    }

    func testAccountLogonRequiresSpecificConfirmation() {
        var stream = WorkshopConsole(requiresQR: false)
        XCTAssertNil(stream.consume("Connecting to Steam3... Done!"))
        XCTAssertNil(stream.consume(" Done!"))
        XCTAssertNil(stream.consume("Using Steam3 suggested CellID: unknown"))
        XCTAssertNil(stream.consume("Got zero licenses for account!"))
        XCTAssertNil(stream.consume("Error-free: Using Steam3 suggested CellID: 1"))
        XCTAssertEqual(stream.consume("Got 12 licenses for account!"), .authenticated)
        XCTAssertNil(stream.consume("Using Steam3 suggested CellID: 24"))
    }

    func testQRProgressAndErrors() {
        var stream = WorkshopConsole(requiresQR: true)
        XCTAssertNil(stream.consume("Connecting to Steam3... Done!"))
        XCTAssertNil(stream.consume("Use the Steam Mobile App to sign in with this QR code:"))
        let line=String(repeating:"██",count:25)
        for _ in 0..<24 { XCTAssertNil(stream.consume(line)) }
        guard case .qr(let matrix) = stream.consume(line) else { return XCTFail("no code") }
        XCTAssertEqual(matrix.count,25)
        XCTAssertEqual(matrix.first?.count,25)
        XCTAssertNil(stream.consume(" Done!"))
        XCTAssertNil(stream.consume(" 41.05% scene.pkg"))
        XCTAssertNil(stream.consume("The QR code has changed:"))
        XCTAssertNil(stream.consume("Use the Steam Mobile App to sign in with this QR code:"))
        let blank = String(repeating: "  ", count: 25)
        for _ in 0..<24 { XCTAssertNil(stream.consume(blank)) }
        guard case .qr(let replacement) = stream.consume(line) else { return XCTFail("no replacement") }
        XCTAssertNotEqual(matrix, replacement)
        XCTAssertNil(stream.consume(" Done!"))
        XCTAssertEqual(stream.consume("Using Steam3 suggested CellID: 1"), .authenticated)
        XCTAssertNil(stream.consume("Got 12 licenses for account!"))
        XCTAssertEqual(stream.consume(" 41.05% scene.pkg"),.progress(41))
        XCTAssertNil(stream.consume(" 41.25% meta"))
        XCTAssertEqual(stream.consume("Enter account password for"),.expired)
        XCTAssertEqual(stream.consume("Error: AccessDenied"),.denied)
    }

    func testWorkshopFilterCombination() throws {
        var f = WorkshopFilters()
        f.days = 30
        f.resolution = "3840 x 2160"
        f.rating = .everyone
        for t in ["Anime","Audio responsive","HDR"] { f.toggle(t, excluding: false) }
        f.toggle("HDR", excluding: true)
        let q = try XCTUnwrap(URLComponents(url:f.url(query:"夏 + A&B",page:4),resolvingAgainstBaseURL:false)?.queryItems)
        func values(_ key: String) -> [String] { q.filter { $0.name == key }.compactMap { $0.value } }
        XCTAssertEqual(values("requiredtags[]"),["Scene","Wallpaper","3840 x 2160","Everyone","Anime","Audio responsive"])
        XCTAssertEqual(values("excludedtags[]"),["HDR"])
        XCTAssertEqual(values("days"),["30"])
        XCTAssertEqual(values("p"),["4"])
        XCTAssertEqual(values("searchtext"),["夏 + A&B"])
        f.remove("3840 x 2160"); f.remove("HDR")
        XCTAssertTrue(f.resolution.isEmpty && f.excluded.isEmpty)
        f.selectCategory("Asset")
        XCTAssertTrue(f.included.isEmpty && f.kind.isEmpty)
        f.assetType = "Particle"
        XCTAssertEqual(f.tags,["Asset","Everyone","Particle"])
        f.selectCategory("Wallpaper")
        XCTAssertEqual(f.kind,"Scene")
        XCTAssertEqual(f.assetType,"")
    }
    func testSortWithoutPeriodAndSupportedTypes() {
        var f=WorkshopFilters()
        f.sort="lastupdated"
        XCTAssertFalse(f.url(query:"",page:1).absoluteString.contains("days="))
        for kind in ["Web","Application","Asset","Preset","Other"] {
            XCTAssertFalse(WorkshopItem(id:"42",title:"",preview:nil,bytes:0,kind:kind).canApply)
        }
        XCTAssertEqual(Set(WorkshopFilters.resolutions).count,25)
        XCTAssertEqual(Set(WorkshopFilters.genres).count,25)
    }
    func testInteractiveSessionUsesOnlyProviderPrompts() throws {
        let login=WorkshopLogin(account:"test_fixture",useSaved:false,interactive:true,persist:false)
        let args=try login.arguments(id:"42",folder:source)
        XCTAssertTrue(args.contains("-username"))
        for x in ["-password","-remember-password","-qr"] { XCTAssertFalse(args.contains(x)) }
        let session=try login.arguments(id:nil, folder:source)
        XCTAssertTrue(session.contains("-manifest-only"))
        XCTAssertFalse(session.contains("-pubfile"))
        XCTAssertFalse(WorkshopLogin(account:"",useSaved:false,interactive:true).valid)
        XCTAssertFalse(WorkshopLogin(account:"a\nb",useSaved:false,interactive:true).valid)
        XCTAssertTrue(try WorkshopLogin(account:"",useSaved:false,persist:true).arguments(id:"42",folder:source).contains("-remember-password"))
    }
    func testProviderPromptFraming() {
        var stream=WorkshopConsole()
        XCTAssertEqual(WorkshopConsole.prompt("STEAM GUARD! Please enter your 2-factor auth code from your authenticator app: "),.guardCode)
        XCTAssertEqual(WorkshopConsole.prompt("STEAM GUARD! Please enter the auth code sent to the email at test: "),.guardCode)
        XCTAssertNil(WorkshopConsole.prompt("STEAM GUARD! Please enter"))
        XCTAssertEqual(stream.consume("STEAM GUARD! Use the Steam Mobile App to confirm your sign in..."),.mobile)
        XCTAssertEqual(stream.consume("Success! Next time you can login with -username test_fixture -remember-password instead of -qr."),.account("test_fixture"))
        XCTAssertEqual(stream.consume("Failed to authenticate with Steam: unexpected"),.expired)
    }
}

extension WorkshopTests {
    private func creditPage(author: String = "Ada &amp; Co", avatar: String? = nil,
                            stars: String = "4-star_large.png", votes: String = "12,345 ratings") -> Data {
        let image = avatar ?? ("https://avatars.akamai.steamstatic.com/" + String(repeating: "a", count: 40) + "_medium.jpg")
        return Data("""
        <html><head><script>var publishedfileid = '42';</script></head><body>
        <a href="https://steamcommunity.com/app/431960/workshop/">Workshop</a>
        <div class="friendBlockContent">Commenter</div>
        <div class="creatorsBlock">
          <div data-miniprofile="100">
            <div class="playerAvatar online"><img src="\(image)"></div>
            <div class="friendBlockContent">\(author)<br><span>Offline</span></div>
          </div>
          <div data-miniprofile="101"><div class="friendBlockContent">Another creator</div></div>
        </div>
        <div class="ratingSection">
          <div class="fileRatingDetails"><img src="https://community.akamai.steamstatic.com/public/images/sharedfiles/\(stars)?v=2"></div>
          <div class="numRatings">\(votes)</div>
        </div></body></html>
        """.utf8)
    }

    func testWorkshopCreditReadsCreatorAndDisplayedRating() throws {
        let value = try XCTUnwrap(WorkshopAttribution.decode(creditPage(), id: "42"))
        XCTAssertEqual(value.author, "Ada & Co")
        XCTAssertEqual(value.avatar?.host, "avatars.akamai.steamstatic.com")
        XCTAssertEqual(value.stars, 4)
        XCTAssertEqual(value.votes, 12_345)
    }
    func testWorkshopCreditFailsClosedAndOmitsMissingFields() throws {
        XCTAssertNil(WorkshopAttribution.decode(creditPage(), id: "43"))
        XCTAssertNil(WorkshopAttribution.decode(Data("<html>Sign in</html>".utf8), id: "42"))
        let page = creditPage(avatar:"https://avatars.akamai.steamstatic.com.evil.test/avatar.jpg",
                              stars:"not-yet-rated.png", votes:"Not enough ratings")
        let value = try XCTUnwrap(WorkshopAttribution.decode(page, id:"42"))
        XCTAssertNil(value.avatar)
        XCTAssertNil(value.stars)
        XCTAssertNil(value.votes)
        XCTAssertNotNil(value.author)
        let anonymous = try XCTUnwrap(WorkshopAttribution.decode(creditPage(author:"", votes:""),id:"42"))
        XCTAssertNil(anonymous.author)
        XCTAssertNil(anonymous.avatar)
        XCTAssertEqual(anonymous.stars,4)
        XCTAssertNil(anonymous.votes)
    }
    func testWorkshopCreditIDPriorityAndLocalImports() {
        let link = "https://steamcommunity.com/sharedfiles/filedetails/?id=55"
        XCTAssertEqual(WorkshopAttribution.itemID(declared:"44",link:link,folder:"66"),"44")
        XCTAssertEqual(WorkshopAttribution.itemID(declared:nil,link:link,folder:"66"),"55")
        XCTAssertEqual(WorkshopAttribution.itemID(declared:nil,link:nil,folder:"66"),"66")
        XCTAssertNil(WorkshopAttribution.itemID(declared:nil,link:"https://example.org/42",folder:"My Photos"))
    }

    func testWorkshopCommandDefaultsAndFilterTranslation() throws {
        let base = try WorkshopCommand(["list"])
        XCTAssertEqual(base.filters, WorkshopFilters())
        XCTAssertEqual(base.filters.kind, "Scene")
        XCTAssertEqual(base.filters.days, 7)
        let c = try WorkshopCommand(["open","--days","1","--page","2","--query","树 + 海",
            "--rating","everyone","--include","audio responsive","--exclude","Anime",
            "--resolution","3840 x 2160"])
        let parts = try XCTUnwrap(URLComponents(url: c.filters.url(query: c.query, page: c.page),
                                                resolvingAgainstBaseURL: false))
        let fields = try XCTUnwrap(parts.queryItems)
        XCTAssertEqual(fields.filter { $0.name == "requiredtags[]" }.compactMap(\.value),
                       ["Scene","Wallpaper","3840 x 2160","Everyone","Audio responsive"])
        for (key, value) in ["days":"1","p":"2","searchtext":"树 + 海","excludedtags[]":"Anime"] {
            XCTAssertTrue(fields.contains(URLQueryItem(name: key, value: value)))
        }
        for (option, sort) in ["recent":"mostrecent","subscribed":"totaluniquesubscribers",
                               "updated":"lastupdated","rated":"toprated"] {
            let filters = try WorkshopCommand(["list","--sort",option]).filters
            XCTAssertEqual(filters.sort, sort)
            XCTAssertFalse(filters.url(query:"",page:1).absoluteString.contains("days="))
        }
    }

    func testWorkshopCommandsRejectExtraAuthorityAndMalformedInputs() throws {
        XCTAssertEqual(try WorkshopCommand(["apply","https://steamcommunity.com/sharedfiles/filedetails/?id=123"]).id, "123")
        XCTAssertEqual(try WorkshopCommand(["apply","123","--type","video"]).filters.kind, "Video")
        XCTAssertEqual(try WorkshopCommand(["status","123"]).id, "123")
        for args in [[], ["set"], ["apply","../foo"], ["apply","12","--type","all"], ["apply","12","--password","bad"],
                     ["status","12","--page","1"], ["list","--days","8"], ["list","--sort","recent","--days","7"],
                     ["open","--query"], ["open","--page","0"], ["list","--include","Anime","--exclude","anime"],
                     ["list","--page","1","--page","2"], ["list","--type","web"], ["open","--include","not-a-tag"]] {
            XCTAssertThrowsError(try WorkshopCommand(args), "\(args)")
        }
    }
}
