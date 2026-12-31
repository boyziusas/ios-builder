import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

actor Fixture {
  var count = 0
  var live = true
  let body: String
  init(_ body: String) { self.body = body }
  func offline() { live = false }
  func serve(_ address: URL) throws -> (String, URL) {
    count += 1
    if !live || address.host == CatalogRoute.origins.first?.host { throw URLError(.timedOut) }
    return (body, address)
  }
}

@main
struct Regression {
  private static func testNativeFiles() throws {
    let home = CatalogRoute.home
    let movie = Work(path:"/filmas/metropolis",title:"Metropolis",year:"1927")
    guard Filmux.compatible(movie,page:"<h1>Metropolis (1927)</h1><article>Related (2025)</article>"),
          !Filmux.compatible(movie,page:"<title>Metropolis (2001)</title>"),
          Filmux.movieYear(in:"<h1>Blade Runner 2049</h1><aside>(2022)</aside>") == nil,
          Filmux.match("<a href='/1-metropolis.html'>Metropolis</a><a href='/1-metropolis.html'>Metropolis (2001)</a>",work:movie,at:home) == nil
    else { throw Problem.missing }
    print("PASS title dates, duplicate links and remake conflicts")
    let markup = #"<video><source src='/first.mp4'><source src='/second.mp4'><track src='lt.vtt'></video><video src='/other.mp4'></video>"#
    let translated = Media.sources(#"<script>const item={"subtitles":{"lt":"lt/idx.m3u8","English":"English.vtt"}}</script><video data-hls='/main.m3u8'></video>"#,from:home)
    guard translated.streams.count == 1, translated.streams[0].hls,
          translated.captions.map(\.name) == ["lt","English"] else { throw Problem.captions }
    print("PASS language dictionaries retain file and WebVTT playlists")
    let media = Media.sources(markup,from:home)
    guard var example = media.streams.first,
          example.siblingFiles.map(\.lastPathComponent) == ["first.mp4","second.mp4"],
          media.streams.last?.siblingFiles.isEmpty == true else { throw Problem.page }
    let low = QualityVariant(height:360,url:example.siblingFiles[0])
    let high = QualityVariant(height:720,url:example.siblingFiles[1])
    example.fileVariants = [low,high]
    example.server = "FilmaiTO"
    let elevated = example.selectingFile(nil,preference:1080)
    guard elevated.url == high.url, elevated.captions == example.captions, elevated.serverLabel == example.serverLabel,
          example.selectingFile(low,preference:720).url == low.url,
          example.selectingFile(nil,preference:0).url == low.url,
          example.selectingFile(QualityVariant(height:1080,url:home),preference:720).url == low.url
    else { throw Problem.stream }
    print("PASS quality picker selects only measured copies of the same video")
    guard let id = ScreenIdentity("19",series:false), let link = id.link(.sevenMovies),
          let route = VidRiftRoute(id,season:1,episode:0),
          let tv = ScreenIdentity("123",series:true), let show = tv.link(.sevenMovies),
          let ep = VidRiftRoute(tv,season:2,episode:4) else { throw Problem.missing }
    let embed = #"<iframe src="https://embed.vidrift.net/embed/movie/19"></iframe>"#
    let available = #"<video><source src="/feature.m3u8"><track label="LT" src="sub.vtt"></video>"#
    let listing = #"<video data-season="2" data-episode="3" src="/e3.mp4"></video><video data-season="2" data-episode="4" src="/e4.mp4"></video>"#
    let series = Work(path:"/serialai/show-2-sezonas",title:"Show 2 Sezonas")
    guard SevenMovies.published(embed,listing:link,route:route,work:movie).isEmpty,
          SevenMovies.published(available,listing:link,route:route,work:movie).first?.captions.first?.name == "LT",
          SevenMovies.published(listing,listing:show,route:ep,work:series).map({$0.url.lastPathComponent}) == ["e4.mp4"],
          SevenMovies.published(available,listing:show,route:ep,work:series).isEmpty else { throw Problem.stream }
    print("PASS native-only movie, exact TV episode, caption and iframe rejection")
  }

  private static func sparseIndex(_ fixture:URL, expected:Data) throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mkv")
    let gap:UInt64 = 25_420_000_000
    var encoded = ((UInt64(1) << 56) | gap).bigEndian
    var header = Data([0xec])
    withUnsafeBytes(of:&encoded) { header.append(contentsOf:$0) }
    guard FileManager.default.createFile(atPath:path.path,contents:header) else { throw Problem.file }
    defer { try? FileManager.default.removeItem(at:path) }
    let file = try FileHandle(forWritingTo:path)
    try file.seek(toOffset:UInt64(header.count) + gap)
    try file.write(contentsOf:Data(contentsOf:fixture))
    try file.close()
    let folder = path.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:folder) }
    let movie = try MatroskaRemux.index(path,directory:folder)
    guard movie.count == expected.count, movie.read(offset:0,count:movie.count) == expected
    else { throw Problem.codec }
    print("PASS MKV packets and both audio tracks beyond a 25.42 GB sparse offset")
    let reopened = try MatroskaRemux.index(path,directory:folder) { _ in
      preconditionFailure("Reopening an unchanged video started the parser")
    }
    guard reopened.reusedIndex, reopened.read(offset:0,count:reopened.count) == expected else {
      throw Problem.file
    }
    print("PASS MKV persisted index has identical 64-bit ranges without a second scan")
  }

  private static func checkIndex(_ input:URL, expected:Data) throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:folder) }
    let file = folder.appendingPathComponent(input.lastPathComponent)
    try fm.copyItem(at:input,to:file)
    guard let entry = MovieIndex(file,directory:folder) else { throw Problem.file }
    func open(_ hit:Bool) throws {
      let result = try MatroskaRemux.index(file,directory:folder) { _ in
        precondition(!hit,"Unexpected progress on index hit")
      }
      guard result.reusedIndex == hit, result.read(offset:0,count:result.count) == expected
      else { throw Problem.file }
    }
    try open(false)
    try open(true)
    var damaged = try Data(contentsOf:entry.url)
    damaged[damaged.count - 10] ^= 0x7f
    try damaged.write(to:entry.url,options:.atomic)
    try open(false)
    try Data([1,2,3]).write(to:entry.url,options:.atomic)
    try open(false)
    try open(true)
    try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:1_683_000_123)],ofItemAtPath:file.path)
    // Content identity: metadata touch / reinstall must not re-index.
    try open(true)
    entry.remove()
    guard !fm.fileExists(atPath:entry.url.path) else { throw Problem.file }
    try open(false)
    let replaced = folder.appendingPathComponent("replacement")
    try fm.copyItem(at:input,to:replaced)
    try fm.removeItem(at:file)
    try fm.moveItem(at:replaced,to:file)
    // Same content at a new inode (copy/move/reinstall) reuses the index.
    try open(true)
    print("PASS MKV/AVI persisted index, corruption, replacement, cleanup: " + input.pathExtension)
  }

  private static func routing(_ check:(Bool,String)->Void) async throws {
    let openRoute = try await Deadline.firstValid([1,2]) { i -> Int in
      if i == 1 { throw Problem.verification }
      try await Task.sleep(for:.milliseconds(20))
      return i
    }
    check(openRoute == 2 && ProviderPage.challenge("<title>Verify you are a human</title>") &&
          !ProviderPage.challenge("<script src='recaptcha.js'></script>"),"skip verification gates without rejecting ordinary pages")
    let listingBase = URL(string:"https://catalog.example/")!
    let htmlTypes = #"<article data-type="series"><a href="/1201-banga.html">Banga</a></article><article><a href="/1202-lietus.html">Lietus</a><a href="/serialai/">Serialai</a></article><article data-type="movie"><a href="/1203-miskas.html">Miškas</a></article>"#
    let typed = IndependentCatalog.parse(htmlTypes,at:listingBase)
    check(typed.items.map(\.series) == [true,true,false],"series classification without season in title")
    let links = #"<a href="https://other.example/filmai/">Filmai</a><a href="/filmai/">Filmai</a>"#
    let section = IndependentCatalog.sectionPage(links,at:listingBase,kind:.films,index:2)
    check(section?.absoluteString == "https://catalog.example/filmai/page/2/" &&
          IndependentCatalog.sectionPage(links,at:listingBase,kind:.shows,index:1) == nil,"typed same-origin category and pagination")
    // CataloguePool aggregate: linked cards merge by id, posterless rows
    // are kept in the shelf but never shown as grey tiles in the grid.
    let poolLinks = "<a href=\"https://www.movy.sc/movie/1234567\"><img src=\"https://img.example/p.jpg\" alt=\"Banga\"></a>"
    let poolCards = CataloguePool.linked(poolLinks, at: URL(string:"https://www.movy.sc/")!, server:.movy)
    check(poolCards.count == 1 && poolCards.first?.poster != nil, "pool linked card keeps poster")
    let combined = CataloguePool.combined(
      [Shelf(items:[Work(path:"/filmas/a",title:"A",poster:URL(string:"https://img.example/a.jpg"))],genres:[],more:false),
       Shelf(items:[Work(path:"/filmas/a",title:"A",poster:URL(string:"https://img.example/a.jpg"))],genres:[],more:false)], kind:.all, genre:nil)
    check(combined.items.count == 1, "pool aggregate dedupes by id")
    // home36 fast-start cache round-trips through Catalog.
    let homeShelf = Shelf(items:[Work(path:"/filmas/a",title:"A",poster:URL(string:"https://img.example/a.jpg"))],genres:[],more:true)
    await Catalog.shared.persistHome36(homeShelf)
    check(await Catalog.shared.snapshotHome36()?.items.count == 1, "home36 cache persists first 36 cards")
    check(TitleSanitizer.clean("Watch Pokémon free") == "Pokémon", "watch-free titles cleaned")
    let oldTitle = Work(path:"/filmas/winter",title:"Žiema",year:"2022")
    let newTitle = Work(path:"/filmas/spring",title:"Pavasaris",year:"2026")
    let tvTitle = Work(path:"/serialai/autumn",title:"Ruduo",year:"2026")
    let recent = CatalogSelection.latest(Shelf(items:[oldTitle,newTitle],genres:[],more:true),movies:[newTitle],shows:[tvTitle],genre:nil)
    let recentIndex = await BrowseIndex.including(recent,prior:nil,genre:nil,home:false)
    check(recentIndex.cards.map(\.id) == [newTitle.id,tvTitle.id,oldTitle.id] &&
          recentIndex.items(.films).map(\.id) == [newTitle.id,oldTitle.id] &&
          recentIndex.items(.shows).map(\.id) == [tvTitle.id],"Latest mixes films and series, filtered tabs remain distinct")
    let tagged = Link(path:"/zanrai/dramos/",name:"Dramos")
    var marked = tvTitle
    marked.genres = [tagged]
    let restricted = CatalogSelection.latest(recent,movies:[oldTitle],shows:[marked],genre:tagged)
    check(restricted.items.map(\.id) == [tvTitle.id],"Latest supplements preserve the selected genre")

    let here = URL(string:"https://media.example/tv/7?s=2&e=4")!
    let nested = #"<div data-season=2><video data-episode='3' src='/wrong.mp4'></video><video data-episode = 4><source src='/native' type='application/mpegurl'></video><option data-serija='4' value='/extra.mp4'></option></div><div data-season='1'><video data-ep='4' src='/wrong.mp4'></video></div>"#
    let rows = PublishedRoutes.entries(nested)
    let selected = PublishedRoutes.sources(rows,at:here,season:2,episode:4)
    check(selected.streams.map(\.url.path) == ["/native","/extra.mp4"] && selected.streams.first?.hls == true,
          "nested seasons, typed extensionless HLS and MP4, wrong episodes excluded")
    check(LookMovie.episodeNumbers(nested,season:2) == [3,4],"season-scoped episode list")
    check(PublishedRoutes.sameTarget(here,URL(string:"https://www.media.example/tv/7/?e=4&s=2")!) &&
          !PublishedRoutes.sameTarget(here,URL(string:"https://media.example/tv/7?s=2&e=3")!),
          "same page normalisation and rejection of substituted episodes")
    let tags = #"<video src='/primary'></video><video data-hls='/primary'></video><video data-hls='/trailer/index'></video>"#
    let direct = Media.sources(tags,from:here).streams
    check(direct.count == 1 && direct[0].hls, "late MIME hint wins, trailer stays excluded")
    let title = Work(path:"/serialai/simpsonai-37-sezonas/",title:"Simpsonai 37 sezonas",year:"1989")
    let air = Work(path:"/serialai/simpsonai-37-sezonas/",title:"Simpsonai 37 sezonas",year:"2025",listingURL:here)
    var other = air
    other.title = "Simpsonai 36 sezonas"
    check(title.providerMatch([air,other]) == here && title.providerMatch([other]) == nil,
          "unique matching season can have its own air date")
    let spanish = Work(path:"/filmas/luz/",title:"Šviesa",year:"2026",originalName:"Luz",englishName:"Light")
    let foreign = Work(path:"/filmas/turned/",title:"Autre",year:"2026",originalName:"Luz",listingURL:here)
    let retry = try await spanish.findListing { title in
      if title == "Light" { throw Problem.missing }
      return title == "Luz" ? [foreign,foreign] : []
    }
    check(retry == here,"provider alternate spelling, translated listing and duplicate URL")
    do {
      _ = try await spanish.findListing { name -> [Work] in
        if name == "Light" { throw Problem.verification }
        return [foreign]
      }
      check(false,"no repeated searches after challenge")
    } catch Problem.verification { check(true,"provider stops at verification") }
    let table = #"<table><tr data-season-no="4" data-episode-num="7"><td><video><source data-lazy-src="/vod" data-type="application/vnd.apple.mpegurl"><track kind="subtitles" src="/lt.vtt"></video></td></tr><tr data-season-no="1" data-episode-num="7"><td><video src="/other.mp4"></video></td></tr></table>"#
    let row = PublishedRoutes.sources(PublishedRoutes.entries(table),at:here,season:4,episode:7)
    check(row.streams.map(\.url.path) == ["/vod"] && row.streams.first?.hls == true && row.captions.map(\.url.path) == ["/lt.vtt"],"provider nested selection keeps video and captions together")
    let object = #"<script type="application/ld+json">{"@type":"Movie","video":{"@type":"VideoObject","contentUrl":"/vod","encodingFormat":"video/mp4","embedUrl":"/frame"}}</script>"#
    check(Media.sources(object,from:here).streams.map(\.url.path) == ["/vod"],"provider typed video object, no embed as media")
    var stored = newTitle
    stored.country = "JAV"
    stored.genres = [tagged]
    var page = Shelf(items:[newTitle],genres:[],more:true)
    page.keepFacts(from:Shelf(items:[stored],genres:[],more:true))
    check(page.items.first?.country == "JAV" && page.items.first?.genres == [tagged],"preloaded tile data survives refresh")
    stored.genres.append(Link(path:"/dle/kinas",name:"Filmai"))
    page = Shelf(items:[newTitle],genres:[],more:false)
    page.keepFacts(from:Shelf(items:[stored],genres:[],more:false))
    check(page.items.first?.genres == stored.genres,"preloaded provider links stay intact")
    stored.year = "1999"
    page = Shelf(items:[newTitle],genres:[],more:false)
    page.keepFacts(from:Shelf(items:[stored],genres:[],more:false))
    check(page.items.first?.country == nil,"preloaded genre cannot cross remakes")
    check(ViewingServer.native.count == 9, "all nine native choices retained")
    for server in ViewingServer.native {
      let chosen = try await ServerChoice.resolve(server) { choice -> Stream in
        Stream(url:here.appendingPathComponent("feature.mp4"),server:choice.label)
      }
      check(chosen.serverLabel == server.label,"manual routing fixture " + server.label)
    }
  }

  #if os(Linux)
  // Live availability is diagnostic only. Fetch one published HTML listing
  // per service, never a stream, credentials, or data from a user's library.
  private static func checkCatalogs() async {
    guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true",
          let id = ScreenIdentity("653",series:false), let route = VidRiftRoute(id,season:0,episode:0)
    else { return }
    let title = "Nosferatu"
    await withTaskGroup(of:String.self) { group in
      for provider in ViewingServer.native {
        group.addTask {
          let page:URL?
          switch provider {
          case .auto: return ""
          case .lookMovie: page = LookMovie.searchURL(title)
          case .huraWatch: page = PushCatalog.searchURL(title)
          case .movy,.sevenMovies: page = id.link(provider)
          case .cineLite: page = route.address(for:provider)
          case .filmux: page = Filmux.searchURL(title)
          case .filmuxCC: page = Filmux.searchURL(title,at:Filmux.ccHosts[0])
          case .ziuri: page = Filmux.searchURL(title,at:Filmux.ziuri)
          case .filmaiTO: page = Filmux.searchURL(title,at:Filmux.filmaiTO)
          }
          guard let page else { return provider.label + " invalid metadata request" }
          do {
            let (html,final) = try await Net.text(page,seconds:6)
            let direct = [ViewingServer.movy,.sevenMovies,.cineLite].contains(provider)
            let same = direct ? PublishedRoutes.sameTarget(page,final) : final.host == page.host
            if !same { return provider.label + " redirected" }
            let named = html.localizedCaseInsensitiveContains(title)
            let count = direct ? Media.sources(html,from:final).streams.count : 0
            return provider.label + " page received, contains title=" + String(named) +
              (direct ? ", declared video count=" + String(count) : "")
          } catch { return provider.label + " " + Problem.classify(error).rawValue }
        }
      }
      for await line in group { print("CATALOG",line) }
    }
  }
  #endif

  @MainActor static func main() async throws {
    #if os(Linux)
    await checkCatalogs()
    #endif
    let home = CatalogRoute.home
    func check(_ condition: Bool, _ name: String) {
      if !condition { fatalError(name) }
      print("PASS", name)
    }
    ScreenTests.run(check)
    try await routing(check)
    let unknown = TransportTime(time: .nan, duration: .infinity)
    check(unknown.length == nil && unknown.elapsed == 0 && unknown.fraction == nil && unknown.target(x: 55, width: 110) == nil, "No phantom seek on indefinite playback")
    let handoff = TransportTime(time: 621, duration: .nan, remembered: 6845)
    check(handoff.length == 6845 && handoff.remaining == 6224 && TransportTime.label(handoff.remaining!) == "1:43:44", "AirPlay duration continuity")
    check(handoff.target(x: -1, width: 640) == 0 && handoff.target(x: 800, width: 640) == 6845 && handoff.target(x: 0.1, width: 0) == nil && handoff.target(x: .nan, width: 6) == nil, "Timeline bounds through rotation")
    check(TransportTime(time: 999, duration: 10).fraction == 1 && TransportTime(time: -1, duration: 10).fraction == 0 && TransportTime.label(60) == "1:00", "Transport clamping")
    check(TransportTime.savedTime(item: 132, last: 72, seeking: true) == 72 && TransportTime.savedTime(item: 0, last: 62, seeking: false) == 62 && TransportTime.savedTime(item: 2, last: 93, seeking: false) == 2, "Close during reverse seek or route reset")
    var virtual = VirtualMovie(header:Data([97,98]),data:Data([0,1,2,3,4,5]))
    try virtual.add(offset:3,size:3)
    try virtual.add(offset:8,size:2,payload:Data([7,6]))
    try virtual.add(offset:1,size:2)
    let truth = Data([97,98,3,4,5,7,6,1,2])
    for start in 0...truth.count {
      for length in 0...12 {
        do {
          let result = virtual.read(offset:start,count:length)
          if result != Data(truth.dropFirst(start).prefix(length)) { fatalError("Range \(start) \(length)") }
        }
      }
    }
    check(virtual.count == truth.count && virtual.read(offset:-1,count:1).isEmpty,"non-contiguous ranges, header, subtitle payload, EOF")
    let push = PushCatalog.parse(#"<a class="bf-card" title="Shrek 2 (2004)" href="/watch/movie-shrek-2-3f8xbzfx"></a><a href="/watch/tv-silo-8t4946iq" title="Silo - Season 3"></a>"#)
    check(push.count == 2 && push.first?.showName == "Shrek 2" && push.first?.displayYear == "2004" && push.last?.series == true,"Push2Play movie and series cards")
    let watch = push.last?.listingURL.flatMap { PushCatalog.watch($0,series:true,season:1,episode:2) }
    check(watch?.query == "s=1&e=2" && PushCatalog.searchURL("Shrek 2")?.absoluteString.hasSuffix("/search?keyword=Shrek%202") == true,"Push2Play keyword and selected episode")
    check(PushCatalog.options(#"<select class="wb-ep"><option value="1">One</option><option value="2">Two</option></select>"#,"wb-ep") == [1,2],"Push2Play episode options")
    check(!PushCatalog.valid(URL(string:"https://push2play.st.invalid/watch/movie-other-777")!) &&
          PushCatalog.watch(push[0].listingURL!,series:true,season:1,episode:1) == nil,"reject wrong host or type")
    let talent = FilmIndex.alias("Talentas žudyti",year:"2026")
    check(talent?.databaseID == "1084409" && talent?.artworkID == "tt14129116" && FilmIndex.alias("Talentas žudyti",year:"2001") == nil,"short Lithuanian title pinned only to matching release")
    let sampleCast = FilmIndex.people([["name":["id":"nm0000001","displayName":"Example Name","primaryImage":["url":"https://m.media-amazon.com/images/example.jpg"]]],["name":"Example Name"]])
    check(sampleCast.count == 1 && sampleCast.first?.photo != nil && sampleCast.first?.path == "person/nm0000001","IMDb cast photo, person link, duplicates")
    let feature = FilmIndex.work(["id":"tt0298148","type":"MOVIE","primaryTitle":"Shrek 2"])
    let tvTitle = FilmIndex.work(["id":"tt14688458","type":"TV_SERIES","primaryTitle":"Silo"])
    check(feature?.series == false && tvTitle?.series == true,"IMDb feature and TV case variants")
    let ld = #"<script type="application/ld+json">{"@type":"Movie","url":"https://www.imdb.com/title/tt0298148/","aggregateRating":{"ratingValue":7.5,"ratingCount":124},"actor":[{"name":"Sample Actor","url":"/name/nm0000001/"}]}</script>"#
    let metaTest = CastDirectory.structured(ld,id:"tt0298148",series:false)
    check(metaTest?.score == "7.5" && metaTest?.cast.first?.path == "person/nm0000001" &&
          CastDirectory.structured(ld,id:"tt0298149",series:false) == nil &&
          CastDirectory.structured(ld,id:"tt0298148",series:true) == nil,"structured rating and actor require exact ID and type")
    let lookRedirect = LookMovie.home.appendingPathComponent("movies/view/shrek-2-2004")
    check(LookMovie.directResult("Shrek 2",at:lookRedirect)?.year == "2004" &&
          LookMovie.directResult("Shrek",at:lookRedirect) == nil,"redirected exact result, reject unrelated films")
    check(ManualPage.url(.huraWatch,work:push[1],episode:2) == watch &&
          ManualPage.url(.auto,work:push[1],episode:2) == nil,"explicit provider page, preserve episode")
    var marked = push[0]
    marked.tmdbKey = "809"
    let markedMovy = ManualPage.url(.movy,work:marked,episode:0)
    check(markedMovy?.path == "/movie/809" && markedMovy?.query == "play=true","Movy movie route from verified TMDB ID")
    marked.listingURL = URL(string:"https://other.invalid/1-shrek.html")
    check(ManualPage.url(.filmux,work:marked,episode:0)?.host == Filmux.home.host &&
          ManualPage.url(.ziuri,work:marked,episode:0)?.host == Filmux.ziuri.host &&
          ManualPage.url(.filmaiTO,work:marked,episode:0)?.host == Filmux.filmaiTO.host,"keep each provider isolated")
    for ext in ["mkv","avi"] {
      let file = URL(fileURLWithPath:"Tests/Media/index."+ext)
      let movie = try MatroskaRemux.index(file)
      let bytes = movie.read(offset:0,count:movie.count)
      try checkIndex(file,expected:bytes)
      if ext == "mkv" {
        try sparseIndex(file,expected:bytes)
        if let location = ProcessInfo.processInfo.environment["RZ_TRACK_CHECK"] {
          try bytes.write(to:URL(fileURLWithPath:location))
        }
        var offset = 0
        var flags = [Int]()
        var groups = [Int]()
        while let marker = bytes.range(of:Data("tkhd".utf8),in:offset..<bytes.count) {
          let i = marker.upperBound
          flags.append(Int(bytes[i+3]))
          groups.append((Int(bytes[i+34]) << 8) | Int(bytes[i+35]))
          offset = i
        }
        check(flags == [3,2,3] && groups == [0,1,1],"MKV default English + Lithuanian alternate, exactly one enabled")
      }
      guard let mdat = bytes.range(of:Data("mdat".utf8)), let moov = bytes.range(of:Data("moov".utf8)) else { fatalError("container \(ext)") }
      let chunks = stride(from:0,to:movie.count,by:187).reduce(into:Data()) { $0.append(movie.read(offset:$1,count:187)) }
      check(chunks == bytes && moov.lowerBound < mdat.lowerBound && bytes.range(of:Data("avc1".utf8)) != nil && bytes.range(of:Data("mp4a".utf8)) != nil,"indexed \(ext) video, sound and random seeks")
    }
    let reference = Work(path:"/serialai/simpsonai",title:"Simpsonai",year:"1989",genres:[Link(path:"/animacija/",name:"Animacija")],country:"United States")
    let storyTitle = Work(path:"/serialai/narkotiku-vagis-1-sezonas/",title:"Narkotikų vagis 1 Sezonas",originalName:"Dope Thief",russianName:"Похититель наркотиков")
    check(storyTitle.primaryName(original:false) == "Narkotikų vagis" && storyTitle.primaryName(original:true) == "Dope Thief" && storyTitle.displayLines.count == 2, "one title on poster, all translations in details")
    var guide = ScreenMetadata(imdb:"tt0096697")
    guide.episodes = ScreenMetadata.numbers([["season":2,"episode":3],["season":1,"episode":"2"],["season":1,"episode":1],["season":1,"episode":1],["season":0,"episode":39],["number":345],["season":1,"id":"tt0096697:1:3","episode":516]])
    let cleaned = guide.apply(Record(work:reference,synopsis:"",cast:[],episodes:[Episode(number:345,pages:[]),Episode(number:516,pages:[])]),seed:reference)
    check(cleaned.episodes.map(\.number) == [1,2] && cleaned.seasons?.compactMap(\.seasonNumber) == [1,2] && cleaned.selection(requested:345,recent:nil) == 1,"seasons ignore unrelated IDs and stale history")
    if let nextSeason = cleaned.seasons?.last {
        check(guide.apply(cleaned,seed:nextSeason).episodes.map(\.number) == [3],"season navigation does not inherit previous episodes")
    }
    var rated = reference
    rated.score = "8.7"
    rated.age = "TV-PG"
    check(rated.subline.contains("IMDb 8.7") && rated.subline.contains("TV-PG")
      && rated.needsCardData == false, "tile IMDb and age in subline")
    let filmA = Work(path:"/filmas/a",title:"Banga",year:"2020",originalName:"Wave")
    var filmB = Work(path:"/filmas/b",title:"Wave",year:"2020",originalName:"Wave")
    filmB.listingURL = URL(string:"https://example.test/wave")
    let remake = Work(path:"/filmas/c",title:"Wave",year:"1999",originalName:"Wave")
    check(filmA.canMerge(with:filmB) && !filmA.canMerge(with:remake)
      && [filmA,filmB,remake].cards.count == 2, "semantic dedup without merging remakes")
    check(TitleSanitizer.clean("Banga (2020) 1080p WEB-DL online") == "Banga (2020)"
      && TitleSanitizer.plausible("Banga")
      && !TitleSanitizer.plausible("online")
      && TitleSanitizer.clean("Watch Pokémon free") == "Pokémon"
      && TitleSanitizer.clean("Watch The Amazing World of Gumball free") == "The Amazing World of Gumball", "polluted card titles cleaned")
    check(reference.subline == "JAV, 1989, Animacija" && Work(path:"/serialai/blade",title:"Blade Runner 2099",year:"2099").displayYear == nil,"country, premiere year and genre")
    check(Premiere.label("2024-07-03T00:00:00.000Z",year:nil,lt:true) == "2024 m. liepos 3 d." &&
          Premiere.label("2025-02-29",year:nil,lt:true) == "2025 m." &&
          Premiere.label(nil,year:"2026",lt:false) == "2026","premiere date uses calendar precision")
    check(StoryText.best(["Trumpas aprašymas…","Grįžęs namo herojus patenka į audrą."]) == "Grįžęs namo herojus patenka į audrą." &&
          StoryText.article("<div class='full-text'><p>Pirma dalis.</p><p>Antra dalis.</p></div>") == "Pirma dalis.\n\nAntra dalis.","full paragraphs instead of clipped previews")
    let creditFacts = Publication.extract([
      "P1981":[["mainsnak":["datavalue":["value":["id":"Q20644796"]]]]],
      "P2047":[["mainsnak":["datavalue":["value":["amount":"+6240","unit":"http://www.wikidata.org/entity/Q11574"]]]]]
    ])
    check(creditFacts.age == "DE · 12+" && creditFacts.minutes == 104, "regional classification and duration units")
    check(MediaName("Blade Runner 2049").title == "Blade Runner 2049","title with future number")
    var silo = Work(path:"/serialai/bunkeris",title:"Bunkeris",originalName:"Silo")
    silo.russianName = "Укрытие"
    check(silo.tileName(original:false) == "Bunkeris / Silo" &&
      silo.tileName(original:true) == "Bunkeris / Silo" &&
      silo.showName == "Bunkeris" &&
      Visi.titles(silo).contains("Silo") && Visi.titles(silo).contains("Укрытие"),
      "LT EN RU slash title, search variants Silo and Bunkeris same work")
    let siloHits = MatchList.combine([silo],
      titles:MovieNames(names:["Silo","Укрытие"],lt:nil,en:"Silo",ru:"Укрытие",series:true),year:nil)
    check(siloHits.items.first?.tileName(original:false) == "Bunkeris / Silo",
      "search by English Silo finds Bunkeris with slash title")
    check(LanguageLabel.code(name:"Lietuvių",tag:"en") == "lt" &&
      LanguageLabel.code(name:"English",tag:"lt") == "en" &&
      LanguageLabel.code(name:"Unknown",tag:"und") == nil &&
      LanguageLabel.label(name:nil,tag:"lit",lithuanian:true) == "Lietuvių",
      "dub name wins over tag, unknown language unlabelled")
    check(SliderSnap.index(current:0,offset:2.6,travel:2.6,predicted:3,count:4) == 3 &&
      SliderSnap.index(current:3,offset:0.2,travel:-2.8,predicted:-3,count:4) == 0,
      "four segment slider snaps to ends")
    check(Kind.popular.matches(Work(path:"/serialai/tt1",title:"Show"),genre:nil) &&
      CatalogRoute.catalogPath(kind:.popular,genre:nil) == "/popular/",
      "popular tab matches movies and series")
    var resumeData = CollectionData()
    let resumeKey = PlayKey(work:Work(path:"local/grinch.mp4",title:"Grinch"),episode:0)
    resumeData.update(resumeKey,time:1051,length:5160)
    resumeData.update(resumeKey,time:0,length:5160)
    check(resumeData.history.first?.time == 1051,"zero save keeps resume position")
    let subtitled = MediaName("Pirates of the Caribbean: Dead Men Tell No Tales (2017)-Morpheus")
    let piratePosters = Data(#"{"metas":[{"name":"Pirates of the Caribbean: Dead Men Tell No Tales","type":"movie","releaseInfo":"2017","poster":"https://images.metahub.space/poster/large/tt1790809/img"}]}"#.utf8)
    check(MediaName.usableTitle(subtitled.title) && MediaName.poster(piratePosters,name:subtitled.title,year:subtitled.year,series:false) != nil &&
          MediaName.poster(piratePosters,name:subtitled.title,year:"2003",series:false) == nil,"import title with colon and verified year selects the right poster")
    check(["IMG_0089","DCIM 0098","ScreenRecording 7","person@example.com","/tmp/private","https://sample.test","file:camera"].allSatisfy{ !MediaName.usableTitle($0) },"no paths, personal recordings or addresses in poster search")
    check(ScreenMetadata.numbers([["season":1,"episode":1,"released":"2099-01-03T00:00:00.000Z"],["season":1,"number":2,"airdate":"2099-04-04"]]).isEmpty,"unaired episodes with fractional timestamps")
    let pirates = MediaName("Pirates.of.the.Caribbean.Dead.Men.Tell.No.Tales.2017.BDRip.x264")
    check(pirates.title == "Pirates of the Caribbean Dead Men Tell No Tales" && pirates.year == "2017" &&
      MediaName("Pirates of the Caribbean: Dead Men Tell No Tales (2017)-Morpheus").year == "2017" &&
      MediaName("Lost.S02E03.1080p").episode == "S02E03", "import release name, metadata and episode handling")
    let covers = Data(#"{"metas":[{"name":"Wave","releaseInfo":"2019","type":"movie","poster":"https://images.metahub.space/poster/1"},{"name":"Wave","releaseInfo":"2024","type":"movie","poster":"https://images.metahub.space/poster/2"}]}"#.utf8)
    check(MediaName.poster(covers,name:"Wave",year:nil,series:false) == nil &&
      MediaName.poster(covers,name:"Wave",year:"2024",series:false)?.lastPathComponent == "2","cover requires one unambiguous title and year")
    check(SliderSnap.index(current:0,offset:0.21,travel:0.21,predicted:2.8) == 1 &&
      SliderSnap.index(current:2,offset:1.04,travel: -0.96,predicted: -2.7) == 1 &&
      SliderSnap.index(current:0,offset:1.82,travel:1.82,predicted:2.5) == 2,"slider short flick, fast swipes and deliberate two stops")
    let matches = MatchList.combine([
      Work(path:"/filmas/wind",title:"Šrekas 2",year:"2004"),
      Work(path:"/filmas/wind-en",title:"Shrek 2",year:"2004",listingURL:LookMovie.home),
      Work(path:"/filmas/wind-ru",title:"Шрек 2",year:"2004",listingURL:Filmux.home),
      Work(path:"/filmas/wind-ru-2",title:"Шрек 2",year:"2014"),
      Work(path:"/filmas/unrelated",title:"Other")],
      titles:MovieNames(names:["Шрек 2","Shrek 2","Šrekas 2"],year:"2004",series:false),year:"2004")
    check(matches.items.count == 1 && matches.items.first?.address(at:LookMovie.home) == LookMovie.home &&
       matches.items.first?.address(at:Filmux.home) == Filmux.home,"RU EN LT merged with both original provider URLs, wrong year excluded")
    check(ProviderPage.challenge("<title>Just a moment...</title>") && !ProviderPage.challenge("<script src='recaptcha.js'></script>"),"challenge gate vs ordinary page")
    let subs = try CaptionPlaylist.parts("#EXTM3U\n#EXTINF:9.5,\nlt/1.vtt\n#EXTINF:8,\nlt/2.vtt\n#EXT-X-ENDLIST",base:home)
    check(subs.count == 2 && subs.last?.offset == 9.5 && subs.first?.url.path == "/lt/1.vtt","relative caption URLs")
    check(CaptionPlaylist.timestamp("WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:01.000,MPEGTS:990000") == 10,"VTT time offset")
    check(DetailDirectory.kinoScore("KinoPoisk: 8.48") == "8.48" && DetailDirectory.kinoScore("IMDb: 8.7") == nil,"no fake KinoPoisk score")
    let calendarRows:[ScreenMetadata.Row] = [
      ["season":2,"episode":5,"title":"Title","released":"2025-12-01"],
      ["season":2,"episode":6,"released":"2098-12-06"],
      ["season":2,"episode":6,"released":"2098-12-06"],
      ["season":2,"episode":7,"released":"2021-02-29"]]
    check(AirDate.list(calendarRows,imdb:"tt0000001").map(\.episode) == [6,5] && ScreenMetadata.numbers(calendarRows)[2]?.contains(6) == false,"upcoming schedule distinct from playable episodes")
    check(HTML.upgraded(URL(string:"https://image.tmdb.org/t/p/w92/poster.jpg")!).path == "/t/p/original/poster.jpg" && HTML.upgraded(URL(string:"https://filmux.cc/uploads/posts/thumbs/p.jpg")!).path == "/uploads/posts/p.jpg","original poster paths")
    let external = Media.sources(#"<script>let p={"sources":[{"src":"feature","type":"application/vnd.apple.mpegurl"}]}</script><link rel="preload" as="video" href="/clip" type="video/mp4"><link rel="preload" as="image" href="thumbnail.mp4"><meta property="og:video:secure_url" content="feature.m3u8">"#,from:home)
    check(external.streams.count == 3 && external.streams.filter(\.hls).count == 2, "typed sources, video preload and Open Graph")
    try testNativeFiles()
    let playlistText = """
    #EXTM3U
    #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Lietuvių",LANGUAGE="lt",URI="lt/idx.m3u8"
    #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Duplicate",URI="lt/idx.m3u8"
    #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="unused",NAME="Other",URI="other.m3u8"
    #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",FORCED=YES,NAME="Forced",URI="forced.m3u8"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Lietuvių",URI="audio.m3u8"
    #EXT-X-STREAM-INF:BANDWIDTH=2000000,SUBTITLES="subs"
    v.m3u8
    """
    let listBase = home.appendingPathComponent("hls/m.m3u8")
    let side = CaptionPlaylist.renditions(playlistText,at:listBase,ref:home)
    check(side.count == 1 && side.first?.name == "Lietuvių" && side.first?.url.path == "/hls/lt/idx.m3u8" && side.first?.referer == home,"subtitle groups on the redirected master")
    let players = Filmux.players(#"<div><button data-embed="/nested">Žiūrėti</button><iframe class="promo" src="/wrong"></iframe></div>"#,at:home)
    check(players.map(\.path) == ["/nested"],"nested DLE video control without adverts")
    let labeled = PushCatalog.parse(#"<a href="/watch/movie-example"><span class="bf-title">Example</span><span class="bf-year">1927</span></a>"#)
    check(labeled.first?.title == "Example" && labeled.first?.displayYear == "1927","HuraWatch visible card labels")
    let declared = Media.sources(#"<video><source type="application/vnd.apple.mpegurl" src="/play/123"><track kind="subtitles" src="subtitles/en.vtt"></video>"#,from:home)
    check(declared.streams.first?.hls == true && declared.captions.first?.referer == home,"MIME-only HLS manifest and caption source")
    let double = "<a href='/123-night.html'>Night (1990)</a><a href='/133-night.html'>Night (2020)</a>"
    check(Filmux.match(double,work:Work(path:"/filmas/night",title:"Night")) == nil,"reject ambiguous remakes")
    let tracks = Media.sources(#"<script>var data={"tracks":[{"kind":"captions","label":"Lietuvių","file":"lt.vtt"},{"file":"storyboard.vtt","kind":"metadata"},{"file":"ru.m3u8","lang":"ru"}],"file":"master.m3u8"}</script><video><track kind="chapters" src="chapters.vtt"><track src="lt.vtt"></video>"#,from:home)
    check(tracks.captions.map(\.name) == ["Lietuvių","ru"] && tracks.streams.count == 1 && tracks.streams[0].url.lastPathComponent == "master.m3u8","CineLite track metadata excluded, names preserved")
    let ladder = QualityVariant.parse("""
    #EXTM3U
    #EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080
    a.m3u8
    #EXT-X-STREAM-INF:RESOLUTION=1920x1080,BANDWIDTH=9200000
    b.m3u8
    #EXT-X-STREAM-INF:RESOLUTION=640x360,BANDWIDTH=1110000
    c.m3u8
    """,at:home)
    check(ladder.map(\.label) == ["360p","1080p","1080p Ultra"] && QualityPolicy.pick(2160,in:ladder)?.ultra == true && QualityPolicy.pick(0,in:ladder) == nil && QualityPolicy.pick(360,in:ladder)?.height == 360,"quality preference and master playlist fallback")
    for target in ViewingServer.native {
      let ok = try await ServerChoice.resolve(target) { actual in
        guard actual == target else { throw Problem.unavailable }
        return Stream(url:home,server:actual.label)
      }
      let failed = try? await ServerChoice.resolve(target) { actual in
        if actual == target { throw Problem.missing }
        return Stream(url:home,server:actual.label)
      }
      let mislabelled = try? await ServerChoice.resolve(target) { _ in Stream(url:home,server:"Other") }
      check(ok.serverLabel == target.label && failed == nil && mislabelled == nil,"isolated selection " + target.label)
    }
    check(ViewingServer.native.count == 9 && Filmux.sameSite(Filmux.ccHosts[1],Filmux.ccHosts[0]) &&
          !Filmux.sameSite(Filmux.home,Filmux.ccHosts[0]),"distinct Filmux services")
    check(Link.distinctGenres([Link(path:"/dle/1/",name:"Dramos"),Link(path:"/zanrai/dramos",name:"Dramos"),
      Link(path:"/dle/2/",name:"Be Kategorijos")]).count == 1,"genre aliases and empty categories")
    let metaFilm = Work(path:"/filmas/wave",title:"Wave",year:"2024")
    let storeData = Data(#"{"results":[{"kind":"feature-movie","trackName":"Wave","releaseDate":"2024-01-19","contentAdvisoryRating":"PG","trackTimeMillis":6600000}]}"#.utf8)
    let filmDetails = Publication.match(storeData,work:metaFilm,market:"us")
    var otherYear = metaFilm
    otherYear.year = "2021"
    check(filmDetails?.age == "US · PG" && filmDetails?.minutes == 110 && Publication.match(storeData,work:otherYear,market:"us") == nil && Record.minutes(from:"1 val. 50 min.") == 110,"market, year and runtime verified")
    let wavePage = LookMovie.parse(#"<a href="https://www.lookmovie.bz/movies/view/wave-2024">Wave</a>"#,at:LookMovie.home)
    check(metaFilm.providerMatch(wavePage) != nil && otherYear.providerMatch(wavePage) == nil,"LookMovie exact title and year boundary")
    let independent = IndependentCatalog.parse("""
      <article><a href="/120-banga-2-sezonas.html"><img data-src="/poster.jpg" alt="Banga 2 Sezonas"></a>
      <a href="/120-banga-2-sezonas.html">Banga</a><a href="/dramos/">Dramos</a></article>
      <article><a href="https://ads.invalid/132-ad.html">Reklama</a></article>
      <article><a href="/121-tiltas.html">Tiltas (2024)</a></article>
      """,at: Filmux.ziuri)
    check(independent.items.count == 2 && independent.items.first?.series == true && independent.items.first?.genres.first?.name == "Dramos" && independent.items.last?.year == "2024" && independent.items.first?.listingURL?.host == Filmux.ziuri.host, "independent listings, titles, duplicates, season, genre, offsite rejection")
    let premium = HTML.poster("<img src=\"https://images.example/p-185x278.jpg\" srcset=\"https://images.example/p-185x278.jpg 185w, https://images.example/p-780x1170.jpg 780w\">")
    check(premium?.absoluteString == "https://images.example/p-780x1170.jpg" &&
      HTML.upgraded(URL(string:"https://images.example/q-300x450.png")!).absoluteString == "https://images.example/q.png",
      "premium poster srcset largest and original upgrade")
    check(DirectMedia.url("https://media.example/video.m3u8") != nil && DirectMedia.url("https://media.example/video.mp4?token=sample") != nil && DirectMedia.url("http://media.example/video.mp4") == nil && DirectMedia.url("https://user:pass@media.example/video.mp4") == nil && DirectMedia.url("https://media.example/watch") == nil,"direct authorised media URL validation")
    let western = Link(path:"/zanrai/vesternai",name:"Vesternai")
    check(CatalogRoute.catalogPath(kind:.all,genre:western) == "/zanrai/vesternai/" &&
      CatalogRoute.catalogPath(kind:.films,genre:western) == "/filmas/?_sft_genres=vesternai" &&
      CatalogRoute.catalogPath(kind:.shows,genre:western) == "/serialai/?_sft_genres=vesternai",
      "genre type distinct server queries")
    let card = """
      <article id="post-featured-7"><img data-src="https://images.example/p.jpg"><a href="/filmas/testas/"><div class="pname">A &amp; B</div></a></article>
      <article><a href="/filmas/testas/" class="ht5">A &amp; B</a><span>2025</span><span>IMDb: 8.3</span><a href="/zanrai/drama/">Drama</a></article>
      <article><a href="/serialai/testas/">Pirma</a><a href="/zanrai/drama/">Drama</a></article>
      <article><a href="https://unrelated.test/filmas/fake/">Fake</a></article>
      """
    let decorated = #"<div class="rating br2"><span class="icon-star2"></span> 7.4</div>"#
    let labelled = #"<div class="imdb-rating"><span class="icon-star2"></span> 7.4</div>"#
    check(HTML.rating(decorated) == nil && HTML.rating(labelled) == "7.4" && HTML.rating("IMDb: 12.4") == nil, "only named IMDb scores qualify")
    let members = (1...87).map { Link(path:"person/nm" + String(1000000+$0),name:"Test " + String($0)) }
    let namesake = Link(path:"person/nm2000001",name:"Test 1")
    let full = FilmIndex.merge(members, [members[1],namesake])
    check(full.count == 88 && full.last?.id == namesake.id,"full credits preserve distinct people with a shared name")
    let kpAddress = URL(string:"https://www.kinopoisk.ru/series/123/")!
    let kpData = #"<script type="application/ld+json">{"@type":"TVSeries","url":"/series/123/","aggregateRating":{"ratingValue":8.456,"bestRating":10},"contentRating":"16+"}</script>"#
    let verifiedKP = VerifiedCredits.kino(kpData,url:kpAddress,id:"123",series:true)
    check(verifiedKP?.age == "RU · 16+" && verifiedKP?.score == "8.456" &&
      VerifiedCredits.kino(kpData,url:kpAddress,id:"321",series:true) == nil &&
      VerifiedCredits.kino(kpData,url:kpAddress,id:"123",series:false) == nil,"KinoPoisk score exact identity, type and market")
    check(Publication.preferred(["TV-14","N-13"]) == "LT · N-13" &&
          Publication.preferred(["NR","TV-14"]) == "US · TV-14","use published certificate and its own market")
    let detail = """
      <h1>A</h1><div itemprop="description">ABC</div><div class="genres"><a href="/zanrai/testas/">Žanras</a></div>
      <a href="/actor/p/"><img src="https://images.example/m.jpg" alt="Mėta P." /></a>
      <script type="application/ld+json">{"@type":"Movie", "duration":"PT2H3M"}</script>
      """
    let data = HTML.detail(detail, work: Work(path: "/filmas/a", title: "A"), base: home)
    check(
      data?.cast.first?.photo?.lastPathComponent == "m.jpg" && data?.cast.first?.initials == "MP",
      "portrait and accessible actor link")
    check(data?.minutes == 123 && Record.minutes(from: "82 min.") == 82, "duration units")
    check(
      Record.minutes(from: "1200p") == nil && Record.minutes(from: "PT0M") == nil,
      "invalid duration hidden")
    check(data?.work.genreLine == "Žanras", "detail genres")
    let prior = try JSONDecoder().decode(
      Link.self, from: Data(#"{"path":"/actor/p/","name":"Živilė"}"#.utf8))
    check(prior.initials == "Ž" && prior.photo == nil, "cached actor compatibility")
    var page = HTML.list(card)
    check(
      page.items.count == 2 && page.items.first?.featured == true
        && page.items.first?.poster != nil,
      "featured merge")
    let work = page.items[0]
    check(work.year == "2025" && work.score == "8.3" && work.title == "A & B", "metadata")
    check(
      Kind.shows.matches(page.items[1], genre: page.genres.first)
        && !Kind.films.matches(page.items[1], genre: page.genres.first), "type and genre")
    check(
      !Kind.films.matches(work, genre: Link(path: "/zanrai/a", name: "A")), "genre intersection")
    var decimal = work
    decimal.score = "7,5"
    check(decimal.ratingFraction == 0.75, "localized fractional star score")
    decimal.score = "nan"
    check(decimal.ratingFraction == nil, "missing or corrupt rating hidden")
    let unrelated = Work(path: "/filmas/x/", title: "X")
    check(
      work.related(in: page.items + [page.items[1], unrelated]) == [page.items[1]],
      "related skips self and duplicates")
    check(unrelated.related(in: page.items).isEmpty, "no invented related titles")
    page.append(page)
    check(!page.more && page.items.count == 2, "pagination stops on duplicates")
    let search = CatalogRoute.page(origin: home, query: "Ą + &", index: 2)
    check(
      URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
        == "Ą + &"
        && search.path == "/"
        && URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems?.last
          == URLQueryItem(name: "paged", value: "2"),
      "encoded search")
    check(
      !CatalogRoute.allowed(URL(string: "https://two.invalid.example/")!)
        && !CatalogRoute.allowed(URL(string: "http://two.invalid")!), "origin boundary")
    let ted4 = Work(
      path: "/serialai/tedas-lasso-4-sezonas-online", title: "Tedas Lasso 4 Sezonas", year: "2020",
      originalName: "Ted Lasso Season 4")
    let ted1 = Work(path: "/serialai/tedas-lasso-1-sezonas-online", title: "Tedas Lasso 1 sezonas")
    let ted2 = Work(
      path: "/serialai/tedas-lasso-2-sezonas-online-2", title: "Tedas Lasso (2 Sezonas)")
    let ted3 = Work(path: "/serialai/tedas-lasso-3-sezonas-online", title: "Tedas Lasso Sezonas 3")
    let other = Work(
      path: "/serialai/tedas-lasso-kita-2-sezonas-online", title: "Tedas Lasso Kita 2 Sezonas")
    let film = Work(path: "/filmas/tedas-lasso", title: "Tedas Lasso")
    check(
      ted4.showName == "Tedas Lasso" &&
        ted4.tileName(original: true) == "Tedas Lasso / Ted Lasso" &&
        ted4.tileName(original: false) == "Tedas Lasso / Ted Lasso",
      "LT and EN tile names")
    check(
      [ted4, ted1, ted2, ted3, film, other].cards == [ted4, film, other],
      "group seasons without hiding movies or spin-offs")
    check(
      ted4.seasonOptions([ted2, ted2, ted1, other, ted3, film]) == [ted1, ted2, ted3, ted4],
      "sorted unique season choices")
    check(
      SeasonTitle.parse("Pagalbos centras 911 10 Sezonas").title == "Pagalbos centras 911"
        && SeasonTitle.parse("24 6-asis sezonas").title == "24", "keep numeric series titles")
    check(
      SeasonTitle.parse("Deksteris: prisikėlimas 2 Sezonas").title == "Deksteris: prisikėlimas",
      "keep subtitle")
    check(
      Work(path: "/filmas/x", title: "Sezonas 2").tileName(original: false) == "Sezonas 2",
      "film names untouched")
    let linked = HTML.seasonLinks(
      #"<a href="/serialai/tedas-lasso-1-sezonas-online/">1</a><a href="/serialai/tedas-lasso-kita-2-sezonas-online">Kita 2 sezonas</a><option value="/serialai/tedas-lasso-2-sezonas-online-2/">2</option>"#,
      for: ted4)
    check(linked.compactMap(\.seasonNumber) == [1, 2], "season links from same series only")
    var savedShows = CollectionData()
    let k1 = PlayKey(work: ted1, episode: 2)
    let k4 = PlayKey(work: ted4, episode: 2)
    savedShows.update(k1, time: 40, length: 1400)
    savedShows.update(k4, time: 85, length: 1500)
    check(
      k1.id != k4.id && savedShows.recentCards.count == 1
        && savedShows.recent(for: ted2)?.id == k4.id, "same episode number in distinct seasons")
    savedShows.removeCard(savedShows.recentCards[0])
    check(
      savedShows.recentCards.isEmpty && savedShows.history.first?.id == k1.id,
      "remove series tile without revealing stale episode")
    savedShows.update(k1, time: 70, length: 1400)
    check(savedShows.recentCards.first?.id == k1.id, "resume makes hidden series visible")
    savedShows.toggle(ted1)
    savedShows.toggle(ted2)
    check(savedShows.saved.isEmpty, "bookmark tracks one series")
    check(
      CatalogRoute.sameRecord("/filmas/a-online/", "/filmas/a-online-2")
        && !CatalogRoute.sameRecord(ted1.id, ted4.id) && !CatalogRoute.sameRecord("/filmas/a", "/"),
      "canonical redirects preserve identity")
    let rows = HTML.episodes(
      "const data = 'dfile|nfile|vfile|strfile|lt';", series: false, base: home)
    check(
      rows.first?.pages.compactMap(\.query) == ["n=nfile", "v=vfile", "str=strfile", "d=dfile"],
      "catalog field mapping for all four sources")
    let single = HTML.episodes("let data = '2=dir/2||key+two|alt|lt;';", series: true, base: home)
    check(
      single.first?.pages.compactMap(\.query) == ["v=key%2Btwo", "str=alt", "d=dir/2"],
      "sparse encoded series tokens keep positions")
    check(
      HTML.detail("let data = 'd|n|v|s';", work: film, base: home)?.episodes.first?.pages.count
        == 4, "playable page with no synopsis")
    let people = HTML.links(
      #"<a href="/actor/a/">Name Surname <span>isSelf</span></a>"#, prefixes: ["/actor/"])
    check(people.first?.name == "Name Surname", "clean actor credit")
    let searchBlock = HTML.list(
      #"<div class="result-item"><a href="/serialai/tedas-lasso-4-sezonas-online">Tedas Lasso 4 Sezonas</a></div>"#
    )
    check(searchBlock.items.first?.showName == ted4.showName, "result fallback")
    let movieHits = LookMovie.parse(
      "<a href='/movies/view/wind-2024'><img alt='Wind' src='/w.jpg'>Wind</a><a href='/shows/view/show-2023'>Show</a>",
      at: LookMovie.home)
    let filmuxHits = IndependentCatalog.parse(
      "<a href='/123-wind-2024.html'>Wind (2024)</a><a href='/124-other.html'>Other</a>",
      at: Filmux.home).items
    let mergedHits = Catalog.mergeSearch(
      Shelf(items: [Work(path: "/filmas/wind-online", title: "Wind", year: "2024")], genres: [], more: false),
      movieHits + filmuxHits)
    check(
      movieHits.count == 2 && filmuxHits.count == 2 && mergedHits.items.count == 3
        && mergedHits.items.map(\.showName) == ["Wind", "Show", "Other"],
      "search merged across servers deduped")
    let mergedVariants = Catalog.mergeSearch(
      Shelf(items: [Work(path: "/filmas/wind-online", title: "Wind", year: "2024")], genres: [], more: false),
      [
        Work(path: "/filmas/wind-other-online", title: "Wind"),
        Work(path: "/filmas/wind-1984-online", title: "Wind", year: "1984"),
        Work(path: "/serialai/wind-online", title: "Wind", year: "2024"),
      ])
    check(
      mergedVariants.items.count == 3,
      "search merge missing year deduped remake and series kept")
    let drama = Link(path: "/zanrai/dramos", name: "Dramos")
    let genrePage = HTML.list(
      #"<article><a href="/filmas/x">Title</a><div class="texto">Summary</div><span>105 min</span></article><article><a href="/serialai/z">Show 1 Sezonas</a></article>"#,
      genre: drama)
    check(
      genrePage.items.first?.runtime == 105 && genrePage.items.first?.summary == "Summary",
      "detail information seeded by card")
    check(
      genrePage.items.filter { Kind.films.matches($0, genre: drama) }.count == 1
        && genrePage.items.filter { Kind.shows.matches($0, genre: drama) }.count == 1,
      "genre page can switch between films and shows")
    let explicitGenre = HTML.list(
      #"<article><a href="/filmas/x">Title</a><a href="/zanrai/dramos/">Dramos</a><a href="/zanrai/komedijos/">Komedijos</a></article>"#,
      genre: drama)
    check(
      explicitGenre.items.first?.genres.filter { $0.genreKey == drama.genreKey }.count == 1
        && explicitGenre.items.first?.genres.first?.genreKey == drama.genreKey
        && Kind.films.matches(
          explicitGenre.items[0], genre: Link(path: "/zanrai/komedijos", name: "Komedijos"))
        && !Kind.all.matches(
          genrePage.items[0], genre: Link(path: "/zanrai/siaubo", name: "Siaubo")),
      "genre seeded once explicit genres kept other genre excluded")
    let cachedGenre = await BrowseIndex.including(
      Shelf(
        items: [
          Work(path: "/filmas/cached", title: "Cached Film"),
          Work(path: "/serialai/cached", title: "Cached Show 1 Sezonas"),
        ], genres: [], more: false),
      prior: nil, genre: drama, home: false)
    check(
      cachedGenre.items(.films).count == 1 && cachedGenre.items(.shows).count == 1
        && cachedGenre.cards.allSatisfy { Kind.all.matches($0, genre: drama) },
      "cached genre shelf switches between films and shows")
    let nested =
      #"<h1>Test</h1><div class="sgeneros"><a href="/genre/veiksmo/"><span>Veiksmo</span></a><a href="/zanrai/fantastiniai/">Fantastiniai</a></div><div class="wp-content"><p>Labas</p><p>Pasauli</p></div><script>var data='p|x|z|d|';</script>"#
    let nestedRecord = HTML.detail(nested, work: film, base: home)
    check(
      nestedRecord?.work.genres.map(\.name) == ["Veiksmo", "Fantastiniai"]
        && nestedRecord?.synopsis == "Labas\n\nPasauli", "nested genre anchors and full synopsis")
    let plainLinks =
      #"<h1>Test</h1><nav><a href="/zanrai/siaubo/">Siaubo</a></nav><a href="/zanrai/dramos/">Dramos</a><script>let data='file|x';</script>"#
    check(
      HTML.detail(plainLinks, work: film, base: home)?.work.genres.map(\.name) == ["Dramos"],
      "detail excludes navigation categories")
    let noMetadata =
      #"<script type="application/ld+json">{"@type":"Movie", "genre":"Komedijos, Random"}</script>"#
    check(
      HTML.detail(noMetadata, work: film, base: home)?.work.genres.first?.path
        == "/zanrai/komedijos", "known metadata category links")
    let genreSecond = CatalogRoute.page(origin: home, path: drama.path, index: 2)
    check(genreSecond.path.hasSuffix("/zanrai/dramos/page/2"), "category pagination")
    check(
      CatalogRoute.catalogPath(kind: .shows, genre: drama) == "/serialai/?_sft_genres=dramos"
        && CatalogRoute.catalogPath(kind: .films, genre: nil) == "/filmas/"
        && CatalogRoute.page(origin: home, path: "/serialai/?_sft_genres=dramos", index: 2).query
          == "_sft_genres=dramos&sf_paged=2",
      "kind and genre fetch intersected catalog")
    let sampleWork = Work(
      path: "/filmas/vienas-namuose", title: "Vienas namuose", year: "1990",
      originalName: "Home Alone")
    let lookRows = LookMovie.parse(
      "<a href='/movies/view/home-sweet-home-alone-2021'>Home Sweet Home Alone</a><a href='/movies/view/home-alone-1990'>Home Alone</a>",
      at:LookMovie.home)
    check(sampleWork.providerMatch(lookRows)?.path == "/movies/view/home-alone-1990","LookMovie translated lookup")
    check(LookMovie.episodeNumbers("<i data-season='3' data-episode='2'><i data-season='2' data-episode='3'>",season:2) == [3],
      "exact season and episode")
    check(LookMovie.searchURL("Home Alone")?.path == "/search/Home Alone" &&
      LookMovie.valid(URL(string:"https://lookmovie2.to/movies/view/wave-2024")!) &&
      !LookMovie.valid(URL(string:"https://lookmovie2.to.example/movies/view/wave-2024")!), "both LookMovie hosts, strict boundary")
    let huraRows = Hura.parse(#"<div class="autocomplete-item" onclick="goToDetails(809, 'movie')"><div class="autocomplete-title">Shrek 2</div><div class="autocomplete-meta">Movie • 2004</div></div>"#)
    let movyRows = Movy.parse(#"[{"href":"/movie/809","name":"Shrek 2","year":"2004","poster":"https://wsrv.nl/?url=https://image.tmdb.org/t/p/w342/demo.jpg&q=50"},{"href":"/tv/82596","name":"Emily in Paris","year":"2020"},{"href":"https://movy.sc.invalid/movie/809","name":"bad"}]"#)
    check(movyRows.count == 2 && movyRows.first?.poster?.path == "/t/p/w780/demo.jpg" && huraRows.first?.displayYear == "2004","Movy poster and Hura title year")
    let union = Catalog.mergeSearch(Shelf(items:movyRows,genres:[],more:false),huraRows)
    check(union.items.count == 2 && union.items.first?.address(at:Hura.home) != nil && union.items.first?.address(at:Movy.home) != nil,"one tile retains both listings")
    let movieID = ScreenIdentity(listing:movyRows[0].listingURL!,series:false)
    check(movieID?.link(.huraWatch) == huraRows[0].listingURL && movieID?.link(.movy) == movyRows[0].listingURL &&
      ScreenIdentity(listing:movyRows[1].listingURL!,series:false) == nil &&
      ScreenIdentity(listing:huraRows[0].listingURL!,series:true) == nil &&
      ScreenIdentity("45?url=other",series:false) == nil,"cross-source identity respects type and URL boundary")
    let freshID:[String:Any] = ["rank":"normal","mainsnak":["datavalue":["value":"809"]]]
    let retiredID:[String:Any] = ["rank":"deprecated","mainsnak":["datavalue":["value":"8"]]]
    let duplicateID:[String:Any] = ["rank":"normal","mainsnak":["datavalue":["value":"91"]]]
    check(TitleLookup.identifier(["P4947":[freshID,retiredID]],key:"P4947") == "809" &&
      TitleLookup.identifier(["P4947":[freshID,duplicateID]],key:"P4947") == nil &&
      TitleLookup.identifier(["P4947":[freshID]],key:"P4983") == nil,"ignore retired and ambiguous film identifiers")
    try testSeven()
    let showURL = URL(string:"https://www.movy.sc/tv/82596")!
    check(Movy.playURL(showURL,series:true,season:2,episode:3)?.absoluteString == "https://www.movy.sc/tv/82596/2/3?play=true" &&
      Movy.playURL(showURL,series:false,season:1,episode:0) == nil,"Movy selects the exact episode")
    let screen = ScreenInfo(title:"Shrek 2",summary:"Film",metadata:["7.3","2004","1h 32m","PG","4K"],
      cast:["Jane Smith","Jane Smith"],genres:["Animation"],seasons:[],episodes:[],poster:nil)
    let shown = try screen.record(movyRows[0],url:movyRows[0].listingURL!,on:.movy)
    var seed = union.items[0]
    seed.poster = URL(string:"https://image.tmdb.org/t/p/w780/chosen.jpg")
    let reloadedListing = shown.enriching(seed).work
    check(reloadedListing.poster == seed.poster && reloadedListing.address(at:Hura.home) != nil && reloadedListing.address(at:Movy.home) != nil,"preserve the chosen poster and late search results across detail cache hits")
    check(shown.minutes == 92 && shown.work.age == "US · PG" && shown.cast.count == 1 && shown.hasRoutes &&
          shown.work.genres.first?.name == "Animaciniai","runtime, classification and genre mapping")
    check(!Hura.valid(URL(string:"https://hurawatch.ws/details?id=809&type=movie&next=foo")!) &&
          !Movy.valid(URL(string:"https://movy.sc/movie/1?play=true")!), "strict listing pages")
    check(
      Filmux.match(
        "<a href='/37743-kitas.html'>Vienas namuose (2021)</a><a href='/37744-vienas-namuose.html'>Vienas namuose (1990)</a>",
        work: sampleWork)?.path.hasPrefix("/37744-vienas-namuose.html") == true
        && Filmux.players(
          "<button onclick=\"player('https://embed.test/one')\">1 Grotuvas</button><a href='https://embed.test/two'>2 Grotuvas</a><iframe src='https://embed.test/three'></iframe>",
          at: Filmux.home).map(\.host) == ["embed.test", "embed.test", "embed.test"],
      "filmux exact title year and internal players")
    check(
      Filmux.match(
        "<a href='https://45.12.2.7/3282-grincas-2000.html'><div class='th-title'>Grinčas</div><div data-text=\"2000\"></div></a><a href='https://45.12.2.7/3283-grincas-the-grinch-2018.html'><div class='th-title'>Grinčas</div><div data-text=\"2018\"></div></a>",
        work: Work(path: "/filmas/grincas", title: "Grinčas", year: "2018", originalName: "The Grinch"),
        at: Filmux.ziuri)?.path.hasPrefix("/3283-") == true,
      "ziuri exact title and year match")
    let cleanEpisode = HTML.episodes(
      "var data='analytics';let data='6=one|two|three|four';", series: true, base: home)
    check(
      cleanEpisode.first?.number == 6 && cleanEpisode.first?.pages.first?.query == "n=two",
      "pick episode data in a mixed page")
    let collection = [ted4, ted2, ted1]
    check(
      collection.cards.count == 1
        && ted4.seasonOptions(collection).map(\.path) == [ted1.path, ted2.path, ted4.path],
      "season routes survive card grouping")
    let series = "<script>var data='3=c/3||C|d|lt;1=a|b|||lt;';</script>"
    let eps = HTML.episodes(series, series: true, base: home)
    check(
      eps.map(\.number) == [1, 3] && eps[1].pages.map(\.query) == ["v=C", "str=d", "d=c/3"],
      "episode-specific wrappers")
    check(HTML.episodes("var data='z|w';", series: true, base: home).isEmpty, "no wrong episode")
    let record = HTML.detail(
      "<h1>A</h1><div itemprop='description'>ABC</div><a href='/aktoriai/name/'>Name</a><script>var data='p|x|z|d|';var trailer='https://cdn.example/preview.mp4';</script>",
      work: work, base: home)
    check(
      record?.cast.first?.name == "Name" && record?.synopsis == "ABC" && record?.trailer != nil
        && record?.episodes[0].pages.count == 4, "detail and trailer")
    check(
      !Media.accepts(URL(string: "https://youtube.com/watch?v=x")!)
        && !Media.accepts(URL(string: "https://youtu.be/a.mp4")!), "no embeds")
    let media = Media.sources(
      #"<script>document.write('<iframe src="https://player.test/a"></iframe>');var config={file:"https:\/\/static.example\/movie.m3u8?x=3"}</script><track label="LT" src="/sub.vtt">"#,
      from: home)
    check(
      media.frames.count == 1 && media.streams.first?.captions.first?.name == "LT"
        && media.streams.first?.hls == true, "player and tracks")
    let text = Data(
      "\u{feff}1\r\n00:00:01,001 --> 00:00:03,000\r\n<i>Labas!</i>\r\n\r\n2\r\n00:00:06,000 --> 00:00:07,100\r\nA & B"
        .utf8)
    let cues = try TimedText.decode(text)
    check(
      TimedText.showing(cues, at: 1.5) == "Labas!" && TimedText.showing(cues, at: 3) == ""
        && TimedText.showing(cues, at: 6) == "A & B", "SRT seek timing")
    let vtt = try TimedText.decode(Data(TimedText.webVTT(cues).utf8))
    check(
      vtt == cues && TimedText.webVTT(cues).contains("X-TIMESTAMP-MAP=MPEGTS:0") && (try? TimedText.decode(Data("html".utf8))) == nil, "VTT and invalid subtitles")
    check(
      SubtitleMode.off.select(["LT"]) == nil
        && SubtitleMode.lt.select(["English", "Lietuvių"]) == 1,
      "off and language")
    let manifest =
      "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=22000000,RESOLUTION=3840x2160,SUBTITLES=\"old\"\nversions/full.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=700000\nsd/index.m3u8"
    let vttFiles = try VTTPlaylist.build(
      source: URL(string: "https://cdn.example/v/master.m3u8")!, master: manifest, cues: cues,
      duration: 25)
    let master = vttFiles["main.m3u8"] ?? ""
    check(
      master.contains("3840x2160") && master.contains("https://cdn.example/v/versions/full.m3u8")
        && master.contains("/sd/index.m3u8") && !master.contains("old"),
      "AirPlay keeps adaptive variants")
    check(
      vttFiles["part0.vtt"]?.contains("Labas!") == true
        && vttFiles["captions.m3u8"]?.contains("#EXTINF:5.0") == true, "subtitle rendition")
    let overlap = [Cue(start: 9, end: 11, text: "Both")]
    let cross = try VTTPlaylist.build(source: home, master: "#EXTM3U", cues: overlap, duration: 20)
    check(
      cross["part0.vtt"]?.contains("Both") == true && cross["part1.vtt"]?.contains("Both") == true,
      "cue crossing segments")
    let relayMaster = RelayPlaylist.rewrite(
      manifest, base: URL(string: "https://cdn.example/v/master.m3u8")!, prefix: "r/",
      captions: true)
    check(
      relayMaster.contains("captions.m3u8") && relayMaster.contains("r/")
        && !relayMaster.contains("cdn.example") && !relayMaster.contains("old"),
      "relay rewrites variants and captions")
    let inputCC = "#EXTM3U\n#EXT-X-MEDIA:TYPE=CLOSED-CAPTIONS,GROUP-ID=\"cc\",NAME=\"CC1\",INSTREAM-ID=\"CC1\"\n#EXT-X-STREAM-INF:BANDWIDTH=2200000,CLOSED-CAPTIONS=\"cc\"\nfilm.m3u8"
    let rewriteCC = RelayPlaylist.rewrite(inputCC, base: home, prefix: "r/", captions: true)
    let nativeCC = RelayPlaylist.rewrite(inputCC, base: home, prefix: "r/", captions: false)
    check(!rewriteCC.contains("TYPE=CLOSED-CAPTIONS") && rewriteCC.contains("CLOSED-CAPTIONS=NONE")
      && nativeCC.contains("TYPE=CLOSED-CAPTIONS"), "external captions replace only conflicting groups")
    let relayMedia = RelayPlaylist.media(
      "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\"\nseg1.ts\nhttps://cdn.example/seg2.ts",
      base: URL(string: "https://cdn.example/v/index.m3u8")!, prefix: "")
    check(
      !relayMedia.contains("cdn.example") && !relayMedia.contains("seg1.ts")
        && RelayPlaylist.untoken(RelayPlaylist.token(home)) == home,
      "relay rewrites segments and keys")
    check(
      Fidelity.audioScore([0x616c_6163]) > Fidelity.audioScore([0x6161_6320])
        && Fidelity.audioScore([]) == 0,
      "lossless audio preference")
    check(
      Fidelity.airPlayAudioScore([0x6161_6320]) > Fidelity.airPlayAudioScore([0x6563_2d33])
        && Fidelity.airPlayAudioScore([0x6563_2d33]) > Fidelity.airPlayAudioScore([0x616c_6163])
        && Fidelity.airPlayAudioScore([0x6163_2d33]) >= 4,
      "airplay audio codec preference")
    check(
      Fidelity.pixels(width: 3840, height: 2160) == "3840 × 2160"
        && Fidelity.pixels(width: 0, height: 0) == nil,
      "actual resolution")
    var state = CollectionData()
    let key = PlayKey(work: work, episode: 0)
    state.toggle(work)
    state.update(key, time: 23, length: 60)
    let restored = try JSONDecoder().decode(CollectionData.self, from: JSONEncoder().encode(state))
    check(
      restored.history.first?.time == 23 && restored.saved.first == work,
      "reopen bookmarks and progress")
    state.forget(key.id)
    check(state.history.isEmpty, "remove from continue")
    state.update(key, time: 59, length: 60)
    check(state.history.isEmpty, "finished playback")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let mock = Fixture(card)
    let catalog = Catalog(folder: folder, fetch: { try await mock.serve($0) })
    let first = try await catalog.page()
    _ = try await catalog.page()
    let count = await mock.count
    check(count == 2 && first.items.count == 2, "mirror retry then cached")
    await mock.offline()
    let disk = Catalog(folder: folder, fetch: { try await mock.serve($0) })
    let copy = try await disk.page()
    check(copy.items == first.items, "offline reopen")
    do {
      _ = try await disk.page(force: true)
      fatalError("forced retry")
    } catch { check(Problem.classify(error) == .timeout, "network reason") }
    let server = Fixture("<h1>A</h1><script>var data='1=d|n|v|s|lt;4=dir4||vv|ss|lt;';</script>")
    let client = Catalog(folder: folder, fetch: { try await server.serve($0) })
    async let left = client.details(ted4)
    async let right = client.details(ted4)
    let pair = try await (left, right)
    let served = await server.count
    check(
      served == 2 && pair.0.episodes == pair.1.episodes && client.peek(ted4) != nil,
      "one request for simultaneous detail opens")
    check(
      pair.0.selection(requested: 0, recent: 4) == 4
        && pair.0.selection(requested: 3, recent: nil) == 1,
      "season-specific episode restore and reset")
    await server.offline()
    let cold = Catalog(folder: folder, fetch: { try await server.serve($0) })
    let savedCopy = await cold.stored(ted4)
    check(
      savedCopy?.episodes.last?.pages.last?.query == "d=dir4" && cold.peek(ted1) == nil,
      "instant disk cache with season credentials isolated")
    let searchCatalog = Catalog(folder: folder) { address in
      if address.query != nil {
        let one = "<article><a href='\(ted1.id)'>\(ted1.title)</a></article>"
        let two = "<article><a href='\(ted2.id)'>\(ted2.title)</a></article>"
        return (
          address.query?.hasSuffix("paged=1") == true ? one + "<a rel='next'>next</a>" : two,
          address
        )
      }
      return ("<h1>Unrelated</h1>", address)
    }
    let visibleSeasons = await searchCatalog.seasons(ted4)
    check(
      ted4.seasonOptions(visibleSeasons).compactMap(\.seasonNumber) == [1, 2, 4],
      "find older seasons across search pages")
    let badPrimary = Catalog(folder: folder) { address in
      if address.host == CatalogRoute.origins.first?.host { return ("<h1>Not a film</h1>", address) }
      return ("<script>var data='3=dir|good|token|st|lt;';</script>", address)
    }
    let mirror = try await badPrimary.details(ted3)
    check(
      mirror.episodes.first?.pages.first?.query == "n=good"
        && mirror.episodes.first?.pages.first?.host != CatalogRoute.origins[0].host,
      "incomplete page tries another catalog address")
    let partial = "<h1>Title</h1><div itemprop='description'>Only the plot</div>"
    let safeFolder = folder.appendingPathComponent("partial")
    let mirrorCatalog = Catalog(folder: safeFolder) { page in
      if page.host == CatalogRoute.origins.first?.host { return (partial, page) }
      return ("<button data-episode='6' data-src='https://media.example/six.mp4'></button>", page)
    }
    let recovered = try await mirrorCatalog.details(ted1)
    check(recovered.episodes.first?.number == 6, "incomplete serial synopsis continues to mirror")
    check(
      recovered.episodes.first?.origin?.host == CatalogRoute.origins[1].host,
      "preserve real episode page as media referrer")
    let limited = Catalog(folder: safeFolder) { (partial, $0) }
    let preserved = try await limited.details(ted1, force: true)
    check(preserved.episodes.first?.number == 6, "partial refresh keeps cached episodes")
    let plotOnly = try await limited.details(ted2)
    check(
      !plotOnly.hasRoutes && limited.peek(ted2) == nil && !plotOnly.synopsis.isEmpty,
      "partial response shows metadata without poisoning playback cache")
    let direct = HTML.detail(
      "<script>setup({file:'https://media.example/reel.m3u8'});</script>", work: film, base: home)
    check(direct?.hasRoutes == true, "movie with only inline media script")
    let movieCatalog = Catalog(folder: safeFolder) { page in
      if page.host == CatalogRoute.origins.first?.host { return (partial, page) }
      return ("<script>var data='a|ok|v|s';</script>", page)
    }
    let movieRoute = try await movieCatalog.details(film)
    check(
      movieRoute.episodes.first?.pages.first?.query == "n=ok",
      "movie text alone cannot win over stream")
    let stale = Catalog(folder: folder.appendingPathComponent("stale")) { address in
      let code: String
      if address.host == CatalogRoute.origins.first?.host {
        code = "6=d|expired"
      } else if address.host == CatalogRoute.origins[1].host {
        code = "7=d|unrelated"
      } else {
        code = "6=d|updated"
      }
      return ("<script>var data='\(code);';</script>", address)
    }
    let oldPage = try await stale.details(ted1)
    let replaced = try await stale.retryEpisode(ted1, number: 6, replacing: oldPage.episodes.first)
    check(
      oldPage.episodes.first?.pages.first?.query == "n=expired"
        && replaced.pages.first?.query == "n=updated" && replaced.number == 6,
      "skip expired route and mirror with another episode")
    check(stale.peek(ted1)?.episodes.first == replaced, "successful recovery updates cached route")
    do {
      _ = try await stale.retryEpisode(ted1, number: 1, replacing: nil)
      fatalError("must not replace a missing episode with the first episode")
    } catch {
      check(
        stale.peek(ted1)?.episodes.first == replaced, "failed replacement preserves existing routes"
      )
    }
    let wrongTitle = Catalog(folder: folder) { _ in
      ("<script>var data='2=wrong|wrong';</script>", CatalogRoute.page(origin: home, path: ted4.path))
    }
    do {
      _ = try await wrongTitle.details(ted1, force: true)
      fatalError("accepted wrong season")
    } catch { check(Problem.classify(error) == .page, "reject cross-season redirects") }
    let redirected = Catalog(folder: folder) { _ in
      ("<script>var data='2=a|b';</script>", CatalogRoute.page(origin: home, path: ted1.path + "-5"))
    }
    let redirectedPage = try await redirected.details(ted1)
    check(redirectedPage.episodes.first?.number == 2, "allow moved canonical slug in same season")
    let sample = Work(path: "/serialai/title-2-sezonas/", title: "Example")
    let episodes = Record(
      work: sample, synopsis: "", cast: [],
      episodes: [Episode(number: 2, pages: []), Episode(number: 4, pages: [])])
    check(
      episodes.next(after: 1)?.number == 2 && episodes.next(after: 2) == nil
        && episodes.next(after: Int.max) == nil, "only consecutive episodes")
    check(sample.seasonNumber == 2 && work.seasonNumber == nil, "season evidence")
    check(
      QualityPolicy.valid(2160) == 2160 && QualityPolicy.valid(-1) == 0,
      "resolution cap defaults to unlimited")
    let suite = UUID().uuidString
    let store = UserDefaults(suiteName: suite)!
    defer { store.removePersistentDomain(forName: suite) }
    let prefs = Preferences(store: store)
    check(
      prefs.mode == "dark" && prefs.showVotes && prefs.quality == QualityPolicy.ask, "dark theme and ask on first watch")
    for mode in ["light", "dark", "system"] {
      prefs.mode = mode
      check(Preferences(store: store).mode == mode, "theme reopen " + mode)
    }
    prefs.safeZone = true
    prefs.landscape = true
    prefs.nextEpisode = false
    prefs.history = false
    prefs.background = false
    prefs.documents = true
    prefs.quality = 1080
    let behavior = Preferences(store: store)
    check(
      behavior.safeZone && behavior.landscape && !behavior.nextEpisode && behavior.quality == 1080,
      "video preferences persist")
    check(
      !behavior.history && !behavior.background && behavior.documents,
      "behavior preferences persist")
    prefs.language = "en"
    prefs.mode = "dark"
    prefs.subtitles = .lt
    prefs.subtitles = .off
    prefs.volume = 0.6
    let again = Preferences(store: store)
    check(
      again.language == "en" && again.mode == "dark" && again.subtitles == .off
        && again.volume == 0.6,
      "settings survive reopening")
    let user = Library(store: store)
    user.data.toggle(work)
    user.data.update(key, time: 14, length: 105)
    check(
      Library(store: store).position(key) == 14 && Library(store: store).data.saved == [work],
      "on-disk profile")
    user.data.forget(key.id)
    check(Library(store: store).position(key) == 0, "persistent X removal")
    user.data.update(k1,time:31,length:1660)
    check(user.position(k1) == 31 && user.position(k4) == 0 &&
          user.position(PlayKey(work:k1.work,episode:k1.episode+1)) == 0, "new episode always starts at zero")
    user.data.forget(k1.id)
    let stage = Theater()
    let webTicket = Ticket(key:k1,episode:nil,source:nil,server:.sevenMovies)
    stage.open(webTicket,library:user)
    check(stage.preparing(k1) && stage.active == nil, "7Movies title uses same native playback job")
    stage.cancel(k1)
    check(!stage.preparing(k1),"cancel native discovery")
    let importedTicket = Ticket(key:k1,episode:nil,source:Stream(url:URL(fileURLWithPath:"/tmp/user.mp4")),server:.sevenMovies)
    stage.open(importedTicket,library:user)
    check(stage.preparing(k1),"local source wins over the server preference")
    stage.cancel(k1)
    let job1 = Ticket(key: k1, episode: nil, source: nil)
    let job4 = Ticket(key: k4, episode: nil, source: nil)
    stage.open(job1, library: user)
    let original = Playback.last!
    check(stage.active == nil && stage.preparing(k1), "no player window or spinner during preparation")
    stage.open(job4, library: user)
    let switching = Playback.last!
    stage.show(original)
    check(
      original.stopped && stage.active == nil && stage.preparing(k4),
      "ignore late stream after season switch")
    stage.cancel(k4)
    stage.show(switching)
    check(switching.stopped && stage.active == nil && !stage.preparing(k4), "cancel early watch")
    stage.open(job4, library: user)
    stage.reject(Playback.last!, reason: .timeout)
    check(
      stage.failure?.reason == .timeout && stage.active == nil && Playback.last?.stopped == true,
      "failed preparation never presented player")
    stage.open(job4, library: user)
    let ready = Playback.last!
    stage.show(ready)
    stage.open(job1, library: user)
    check(
      stage.active === ready && stage.failure == nil && !stage.preparing(k1),
      "one ready player and no second presentation")
    stage.reject(ready, reason: .stream)
    check(
      stage.active == nil && stage.failure?.ticket.key.id == k4.id,
      "terminal failure returns to correct item")
    stage.open(job1, library: user)
    stage.open(job1, library: user)
    check(
      stage.active == nil && !stage.preparing(k1) && Playback.last?.stopped == true,
      "second tap cancels preparation")
    Playback.last = nil
    let route = Link(path: "/zanrai/dramos", name: "Dramos")
    let unique = folder.appendingPathComponent("feed")
    let fixtureFeed = Fixture(
      """
      <article><a href="/serialai/k-2-sezonas-online">K 2 Sezonas</a></article>
      <article><a href="/serialai/k-1-sezonas-online">K 1 Sezonas</a></article>
      <article><a href="/filmas/k-online">K</a></article>
      <a rel="next">Next</a>
      """)
    let api = Catalog(folder: unique, fetch: { try await fixtureFeed.serve($0) })
    let feed = Feed(catalog: api)
    await feed.open(path: route.id, genre: route)
    check(
      feed.cards.count == 2 && feed.shelf.items.count == 3 && feed.issue == nil,
      "catalogue keeps season options behind one card")
    let indexed = await api.knownSeasons(feed.cards[0])
    check(
      indexed.count == 2 && feed.cards.filter { Kind.shows.matches($0, genre: route) }.count == 1
        && feed.cards.filter { Kind.films.matches($0, genre: route) }.count == 1,
      "genre plus type without losing seasons")
    await feed.next()
    check(
      feed.page >= 2 && !feed.shelf.more && feed.cards.count == 2,
      "repeated page stops automatically")
    await fixtureFeed.offline()
    let offlineFeed = Feed(catalog: api)
    await offlineFeed.open(path: route.id, genre: route)
    check(
      offlineFeed.cards.count == 2 && !offlineFeed.loading && offlineFeed.issue == .timeout,
      "cached genre stays visible when offline")
    let filterAPI = Catalog(folder: folder.appendingPathComponent("filters")) { url in
      let slow = url.path.contains("dramos")
      if slow { try await Task.sleep(for: .milliseconds(120)) }
      return ("<article><a href='/filmas/test'>\(slow ? "Old" : "New")</a></article>", url)
    }
    let filters = Feed(catalog: filterAPI)
    let newer = Link(path: "/zanrai/komedijos", name: "Komedijos")
    let slow = Task { await filters.open(path: route.id, genre: route) }
    try await Task.sleep(for: .milliseconds(20))
    await filters.open(path: newer.id, genre: newer)
    await slow.value
    check(
      filters.cards.first?.title == "New" && !filters.loading && filters.issue == nil,
      "late category response cannot replace newer selection")
    let masterStream = Stream(url: URL(string: "https://cdn.example/master.m3u8")!)
    let uhd = Stream(url: URL(string: "https://cdn.example/2160p.mp4")!)
    let sd = Stream(url: URL(string: "https://cdn.example/480p.mp4")!)
    check(masterStream.rank > uhd.rank && uhd.rank > sd.rank, "adaptive and fixed quality order")
    check(SeasonTitle.parse("Vienas S03E07").title == "Vienas", "compact episode hidden on cards")
    check(SeasonTitle.parse("Vienas 2 Sezonas – 4 Serija").title == "Vienas", "hide broadcast suffix")
    check(SeasonTitle.parse("Vienas Season 2 Episode 7").number == 2, "season and episode markers")
    let seasonAlias = HTML.list("<article><a href='/serialai/k-2-sezonas-online'>K 2 Sezonas</a><a href='/genre/dramos/'>Dramos</a></article>")
    check(Kind.shows.matches(seasonAlias.items[0],genre: route), "same genre with a different path prefix")
    let directSeries = HTML.episodes("window.data = '5=https://example.test/clip.m3u8?item=5;';", series: true, base: home)
    check(directSeries.first?.number == 5 && directSeries.first?.pages.first?.query == "item=5", "series URL preserves requested episode")
    let firstGroup = Shelf(items: [ted1, film, ted4], genres: [], more: true)
    let index = await BrowseIndex.including(firstGroup, prior: nil, genre: nil, home: true)
    check(index.items(.all) == [ted1,film] && index.items(.shows) == [ted1] && index.items(.films) == [film], "precomputed film and show lists")
    let group = await BrowseIndex.including(Shelf(items: [ted2, ted3, other], genres: [], more: true), prior: index, genre: nil, home: false)
    check(group.shelf.items.count == 6 && group.items(.shows) == [ted1, other] && group.cards.count == 3, "new page adds no duplicate season tiles")
    let displayed = (group.hero + group.homeGrid).map(\.cardID)
    check(Set(displayed).count == displayed.count
          && Set(displayed).isSubset(of: Set(group.cards.map(\.cardID)))
          && group.homeGrid.allSatisfy { $0.poster != nil },
          "home rows show each title exactly once and keep new pages")
    let localResult = await api.localMatches(route)
    check(localResult.count == 3 && localResult.cards.count == 2, "genre results before network response")
    check(feed.visible(.shows, genre: route).count == 1 && feed.visible(.films, genre: route).count == 1, "type switch uses existing page")
    let changed = HTML.list("<div class='item movies'><a href='/filmas/banga/'><img alt='Banga' src='/poster.jpg'></a></div>")
    check(changed.items.first?.title == "Banga", "alternative poster layout")
    let visibleTag = HTML.list("<article><a href='/filmas/test/' title='Kinas'><i></i></a></article>")
    check(visibleTag.items.first?.title == "Kinas", "anchor title fallback")
    try await ProgrammeTests.run()
    try await ExtraTests.run()
    let firstMatch: Int = try await Deadline.run(1) {
      try await Deadline.firstValid([0,1,2]) { i -> Int in
        if i == 0 { throw Problem.stream }
        if i == 1 { try await Task.sleep(for: .milliseconds(12)); return 1 }
        let slow = Task { try? await Task.sleep(for: .seconds(2)) }
        await slow.value
        return 2
      }
    }
    check(firstMatch == 1, "first valid stream does not wait for blocked providers")
    do {
      let _: Int = try await Deadline.firstValid([0,1]) { _ -> Int in throw Problem.blocked }
      fatalError("invalid fallback")
    } catch { check(Problem.classify(error) == .blocked, "all providers failed without stalling") }
    let cache = TrailerCache()
    let trailerWork = Work(path: "/filmas/marina/", title: "Marina", year: "2026")
    let updates = await cache.updates(trailerWork)
    await cache.prefetch(trailerWork, known: ["bad", "ab_cd-12345", "ab_cd-12345"], imdb: nil)
    let fresh = try await Deadline.run(1) {
      for await batch in updates { return batch }
      return [String]()
    }
    check(fresh == ["ab_cd-12345"], "immediate trailer updates drop malformed and duplicate IDs")
    let fast: Int = try await Deadline.run(1) { 97 }
    check(fast == 97, "fast result skips timer")
    do {
      _ = try await Deadline.run(0.02) {
        try await Task.sleep(for: .seconds(1))
        return 1
      }
      fatalError("unbounded wait")
    } catch { check(Problem.classify(error) == .timeout, "hard stream timeout") }
    for arg in CommandLine.arguments.dropFirst() {
      let html = try String(contentsOfFile: arg, encoding: .utf8)
      if arg.contains("series-data") {
        let real = HTML.episodes(html, series: true, base: home)
        check(
          real.map(\.number) == [1, 2, 3]
            && real[1].pages.compactMap(\.query).map { String($0.prefix(2)) } == [
              "v=", "st", "d=",
            ], "saved episodes")
      } else {
        let shelf = HTML.list(html)
        if arg.hasSuffix("/page2.html") {
          check(
            Set(Link.catalogGenres.map(\.id)).isSubset(of: Set(shelf.genres.map(\.id))),
            "all fallback routes present in archived catalog")
        }
        if arg.hasSuffix("/home.html") {
          let titles = shelf.items.filter(\.series)
          check(
            !titles.isEmpty
              && titles.allSatisfy {
                $0.seasonNumber != nil && !$0.showName.lowercased().contains("sezonas")
              }, "hide all numbered season labels on archived home")
        }
        check(
          !shelf.items.isEmpty && shelf.items.allSatisfy { !$0.title.isEmpty },
          "\(arg) · \(shelf.items.count)")
      }
    }
  }
}


enum ExtraTests {
  static func run() async throws {
    func check(_ ok: Bool, _ why: String) {
      if !ok { fatalError(why) }
      print("PASS", why)
    }
    check(CatalogRoute.home.host == "one.invalid" && CatalogRoute.origins[1].host == "two.invalid", "primary host and fallback order")
    let mirror = HTML.list(#"<article><a href="/filmas/x">Vėjas</a><img src="/p.jpeg"></article>"#,base:CatalogRoute.publicSite)
    check(mirror.items.first?.poster?.host == CatalogRoute.publicSite.host, "images follow successful origin")
    let links = """
    <a href="/cast/a">Mėta Pavyzdė isUgnė Jonaitė</a>
    <a href="/cast/b">Jonas Naujokas <span>is</span><strong>Rokas</strong></a>
    <a href="/cast/a/"><img src="/m.jpg">Mėta Pavyzdė isSelf</a>
    <a href="/cast/c">Austė Iskander</a><a href="/cast/d">Milda Saulė Milda Saulė</a>
    <a href="/cast/e">Linus Isaksson</a><a href="/cast/f">Tim Parks is self</a>
    """
    let people = HTML.links(links, prefixes: ["/cast/"])
    check(people.map(\.name) == ["Mėta Pavyzdė","Jonas Naujokas","Austė Iskander","Milda Saulė","Linus Isaksson","Tim Parks"] && people.first?.photo != nil, "cast names exclude roles and duplicates, retain portraits")
    let movie = Work(path: "/filmas/vejas",title:"Vėjas",year:"2024")
    let show = Work(path: "/serialai/vejas",title:"Vėjas 2 Sezonas",year:"2024")
    let url = URL(string: "https://www.visifilmai.lt/filmas/vejas-2024/")!
    let body = """
      <h1>Vėjas (2024)</h1><p>Wind • Vėjas</p>
      <h2>Apie filmą</h2><p>Vakarų vėjas pasuko į pietus.</p><p>Saulė.</p>
      <h2>Vaidina</h2><p>Vardas</p><h2>Susiję video</h2>
      <a href="/video/vejas-2024-oficialus-anonsas/">Video</a>
      <a href="/video/vejas-2001-anonsas/">Kitas</a>
      <a href="https://other.invalid/video/vejas-2024-anonsas/">Ne</a>
      """
    let service = MovieExtras(fetch: { page in
      if page.path.hasPrefix("/video/") {
        return (#"<h1>Vėjas</h1><iframe src="https://youtube-nocookie.com/embed/0123456789A"></iframe><h2>Kiti</h2><a href="https://youtu.be/other_12345"></a>"#,page)
      }
      return (body,page)
    })
    let film = await service.lookup(movie)
    check(film?.summary == "Vakarų vėjas pasuko į pietus.\n\nSaulė." && film?.pages.count == 1, "Lithuanian synopsis and title-specific video link")
    guard let film else { throw Problem.page }
    let ids = await service.videos(film)
    check(ids == ["0123456789A"], "embedded video excludes unrelated recommendations")
    check(Visi.parse(body, at: url, work: show) == nil && Visi.parse(body.replacingOccurrences(of:"2024",with:"2023"),at:url,work:movie) == nil,"reject wrong type or year")
    check(Visi.parse(body,at:URL(string:"https://www.visifilmai.lt/serialas/vejas-2024/")!,work:show) != nil,"series lookup strips season number")
    let multiple = #"<a href="/filmas/vejas-2024/">A</a><a href="/filmas/vejas-2010/">B</a>"#
    check(Visi.candidates(multiple,work:Work(path:movie.path,title:movie.title)).isEmpty,"ambiguous remake skipped")
    check(HTML.personName("Jessica Chastain isUrsula Martin") == "Jessica Chastain"
      && HTML.personName("Jay Duplass is Russell Martin") == "Jay Duplass"
      && HTML.personName("Arian Moayed isFrank") == "Arian Moayed", "actor character suffix removed")
    let search = #"{\"videoId\":\"0123456789A\",\"title\":{\"runs\":[{\"text\":\"Wind (2024) Official Trailer\"}]}},{\"videoId\":\"abc_def-123\",\"title\":{\"runs\":[{\"text\":\"Other Official Trailer\"}]}}"#
    check(TrailerSearch.ids(search, work: movie, original: "Wind") == ["0123456789A"], "youtube search trailer fallback")
    let raw = #"https://www.youtube.com/watch?x=3&amp;v=abc_def-123&feature=y https:\/\/youtu.be\/abc_def-123 https://youtu.be/012345678912"#
    check(TrailerIDs.extract(raw) == ["abc_def-123"] && !TrailerIDs.valid("1234567890'"),"YouTube URL formats and strict ID validation")
    let trailerPage = HTML.detail(#"<h1>Demo</h1><iframe src="https://www.youtube.com/embed/0123456789A"></iframe>"#,work:movie,base:CatalogRoute.home)
    check(trailerPage?.youtubeIDs == ids, "primary detail embeds")
    let finder = MovieExtras(fetch: { page in
      if page.path.hasPrefix("/catalog/") {
        return (#"{"metas":[{"id":"tt0000001","name":"Wind","releaseInfo":"2024","type":"movie"},{"id":"tt0000002","name":"Wind","releaseInfo":"2009","type":"movie"}]}"#,page)
      }
      return (#"{"meta":{"id":"tt0000001","type":"movie","trailerStreams":[{"ytId":"0123456789A"}]}}"#,page)
    })
    let alternate = await finder.indexed(movie, imdb:nil, original:"Wind")
    check(alternate == ids,"trailer fallback matches original title, type and year")
  }
}

enum ProgrammeTests {
  static func run() async throws {
    func check(_ ok: Bool, _ label: String) {
      if !ok { fatalError(label) }
      print("PASS", label)
    }
    let movie = Work(path: "/filmas/banga/", title: "Banga", runtime: 105)
    let show = Work(path: "/serialai/banga/", title: "Banga", runtime: 42)
    let short = Work(path: "/filmas/banga/", title: "Banga", runtime: 3)
    let unknown = Work(path: movie.path, title: movie.title)
    let page = CatalogRoute.page(origin: CatalogRoute.home, path: movie.path)
    let markup = """
      <div class="ad-slot"><video><source src="https://cdn.test/anonymous.mp4"></video></div>
      <iframe src="https://adserver.test/embed"></iframe>
      <iframe name="ad" src="https://other.test/embed"></iframe>
      <iframe width="1" height="1" src="https://tracker.test/pixel"></iframe>
      <iframe src="https://www.youtube.com/embed/0123456789A"></iframe>
      <iframe src="https://frame.test/content"></iframe>
      <iframe data-src="https://player.test/embed"></iframe>
      <script>setup({advertising:{file:"https://cdn.test/one.mp4"},file:"https://cdn.test/master.m3u8?auth=Ad123&amp;expires=9",ads:[{src:"https://cdn.test/two.mp4"}]});</script>
      <video src="https://cdn.test/t.mp4?type=preroll"></video>
      <video src="https://cdn.test/video-preview.mp4"></video>
      <source data-src="https://cdn.test/main-1080.mp4" />
      <track src="/lt.vtt" label="LT">
      """
    let selected = Media.sources(markup, from: page)
    check(selected.streams.map(\.url.lastPathComponent).sorted() == ["main-1080.mp4", "master.m3u8"],
          "media parser rejects adverts even in nested players and inline script objects")
    check(selected.frames.compactMap(\.host) == ["player.test", "frame.test"],
          "player frames take priority, reject tracking and promotional frames")
    check(selected.streams.last?.url.query == "auth=Ad123&expires=9" &&
          selected.streams.first?.captions.first?.name == "LT", "preserve stream query and caption labels")
    let shortShow = Work(path: "/serialai/banga/", title: "Banga", runtime: 3)
    let fiveMinute = Work(path: "/filmas/banga/", title: "Banga", runtime: 5)
    check(Programme.duration(6200, for: movie) && !Programme.duration(180, for: movie)
          && !Programme.duration(.nan, for: movie) && !Programme.duration(.infinity, for: show)
          && !Programme.duration(12, for: unknown) && !Programme.duration(30, for: show)
          && Programme.duration(2380, for: show) && Programme.duration(171, for: short)
          && !Programme.duration(90, for: short) && !Programme.duration(30, for: shortShow)
          && Programme.duration(171, for: shortShow)
          && !Programme.duration(200, for: fiveMinute) && Programme.duration(250, for: fiveMinute)
          && !Programme.duration(239, for: unknown) && Programme.duration(240, for: unknown),
          "runtime checks distinguish short films, regular episodes, and ambiguous clips")
    let cases = ["https://adservice.example/main.mp4","https://cdn.test/ads/spot.mp4",
                 "https://cdn.test/track.mp4?placement=midroll","https://x.doubleclick.net/main.mp4",
                 "https://cdn.test/%70reroll/main.mp4","https://cdn.test/teaser.mp4",
                 "https://cdn.test/watch?type=vast","https://cdn.test/post-roll.mp4"]
    check(cases.compactMap { URL(string: $0) }.allSatisfy { !Programme.allowed($0) },
          "reject ad frames and URL indicators without trusting playback format")
    let valid = ["https://cdn.test/shadow/road.mp4?signature=ad&expires=8",
                 "https://media.test/academy.m3u8", "https://cdn.test/broadcast/playlist.m3u8?ads=0"]
    check(valid.compactMap { URL(string: $0) }.allSatisfy { Programme.allowed($0) },
          "legitimate partial words and unrelated query signatures are accepted")
    let mixed = #"<button data-ep="8" data-src="https://cdn.test/ads/ad.mp4"></button><button data-ep="8" data-src="https://cdn.test/content.mp4"></button>"#
    let episode = HTML.episodes(mixed, series: true, base: page)
    check(episode.count == 1 && episode.first?.number == 8 && episode.first?.pages.map(\.lastPathComponent) == ["content.mp4"], "exclude ad-only episode buttons")
    let bad = #"<h1>Title</h1><div itemprop="description">Plot</div><iframe src="https://ads.example/embed"></iframe><video src="https://cdn.test/reklama.mp4"></video>"#
    check(HTML.detail(bad, work: movie, base: page)?.hasRoutes == false, "advertising only is not a valid catalog route")
    let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: cache) }
    let mirror = Catalog(folder: cache) { url in
      if url.host == CatalogRoute.home.host { return (bad, url) }
      return ("<video src='https://cdn.test/real.mp4'></video>", url)
    }
    let record = try await mirror.details(movie)
    check(record.hasRoutes && record.episodes.first?.origin?.host != CatalogRoute.home.host,
          "another catalog route replaces an advertising-only page")
  }
}

extension Regression {
  static func testSeven() throws {
    func expect(_ ok:Bool,_ what:String) throws {
      if !ok { print("FAIL 7Movies " + what); throw Problem.missing }
    }
    let names = MovieNames(names:["Shrek 2","Šrekas 2"],en:"Shrek 2",year:"2004",
                           series:false,databaseID:"809",artworkID:"tt0298148")
    guard let seed = SevenMovies.seed(names), let listing = seed.listingURL,
          let id = SevenMovies.linkedID(seed),
          let movie = VidRiftRoute(id,season:1,episode:0),
          let show = ScreenIdentity("82596",series:true),
          let tv = VidRiftRoute(show,season:2,episode:3)
    else { throw Problem.missing }
    let html = #"<title>Shrek 2 (2004) — Watch on 7Movies</title><meta property="og:image" content="https://image.tmdb.org/t/p/w500/demo.jpg">"#
    try expect(listing.absoluteString == "https://7movies.la/movie/809" && CatalogRoute.live(listing) &&
      SevenMovies.parse(html,listing:listing,seed:seed)?.poster?.path == "/t/p/w780/demo.jpg","lookup")
    try expect(SevenMovies.parse(html.replacingOccurrences(of:"2004",with:"2024"),listing:listing,seed:seed) == nil &&
      !SevenMovies.valid(URL(string:"https://7movies.la.invalid/movie/809")!) &&
      !SevenMovies.valid(URL(string:"https://7movies.la/movie/809?dest=other")!) &&
      !SevenMovies.valid(URL(string:"https://7movies.la/tv/0")!),"reject redirects, mismatches and invalid IDs")
    try expect(movie.url.absoluteString.hasPrefix("https://embed.vidrift.net/embed/movie/809?") &&
      tv.url.path == "/embed/tv/82596/2/3" && show.link(.sevenMovies)?.path == "/tv/82596" &&
      VidRiftRoute(show,season:0,episode:3) == nil &&
      VidRiftRoute(show,season:2,episode:0) == nil && VidRiftRoute(id,season:1,episode:1) == nil,
      "strict movie and episode routing")
    var event:[String:Any] = ["type":"vidrift:progress","tmdbId":"82596","mediaType":"tv",
                              "season":2,"episode":3,"currentTime":52.5,"duration":2112.0]
    try expect(tv.event(event) == .time(52.5,2112) && movie.event(event) == nil,"clock")
    event["episode"] = 4
    try expect(tv.event(event) == nil,"wrong episode")
    event["episode"] = 3
    event["currentTime"] = Double.nan
    try expect(tv.event(event) == nil,"invalid clock")
    event["type"] = "vidrift:ended"
    try expect(tv.event(event) == .ended,"end")
    try expect(tv.address(for:.cineLite)?.absoluteString == "https://embed.cinelite.st/82596/2/3" &&
               tv.address(for:.sevenMovies) == tv.url && tv.address(for:.auto) == nil,"episode hosts")
    let season = Work(path:"/serialai/seven-82596-2-sezonas",title:"Emily in Paris 2 Sezonas",listingURL:show.link(.sevenMovies))
    let three = PlayKey(work:season,episode:3)
    let four = PlayKey(work:season,episode:4)
    var data = CollectionData()
    data.update(three,time:54,length:2112)
    try expect(data.exactResume(three) == 54 && data.exactResume(four) == 0,"scoped history")
    data.update(three,time:0,length:0,ended:true)
    try expect(data.exactResume(three) == 0 && ViewingServer.native.contains(.sevenMovies),"finish")
    print("PASS 7Movies listings, movie & episode URLs, progress, history, completion and native isolation")
  }
}

private enum ScreenTests {
  static func run(_ check:(Bool,String) -> Void) {
    var state = PiPHandoff()
    let now = Date()
    func close(_ elapsed:Double, detached:Bool = true, foreground:Bool = true, moving:Bool = false) -> Bool {
      state.shouldClose(detached:detached,foreground:foreground,transitioning:moving,now:now.addingTimeInterval(elapsed))
    }
    state.start()
    check(!close(0,foreground:false) && !close(5) && !close(8), "Never close a detached PiP session")
    state.beginRestore()
    state.stop()
    check(!close(9) && !close(12), "AVKit can stop PiP before completing restoration")
    state.finishRestore()
    check(!close(13) && !close(13.3) && !close(14,detached:false), "Fullscreen reattachment cancels close")
    check(!close(16,moving:true) && !close(18,foreground:false) && !close(20) && close(21), "Explicit foreground dismissal")
    check(PosterPolicy.accepts(width:640,height:360,local:true) &&
          PosterPolicy.accepts(width:155,height:220,local:false) &&
          !PosterPolicy.accepts(width:1,height:1,local:false) &&
          !PosterPolicy.accepts(width:Int.max,height:2,local:true),"Imports and thumbnail dimensions")
    let poster = URL(string:"https://image.tmdb.org/t/p/original/test.jpg")!
    check(PosterPolicy.variants(poster,hero:false,person:false).first?.path == "/t/p/w500/test.jpg","Grid-sized source before original")
    let base = CatalogRoute.home
    let markup = "<article><picture><img src='/placeholder.png' data-original-src='/real.jpg'></picture><a href='/238-abc.html'>Pavyzdys</a></article>"
    let items = IndependentCatalog.parse(markup,at:base).items
    check(items.count == 1 && items.first?.poster?.path == "/real.jpg","Lazy poster outside article anchor")
    check(HTML.poster("<img src='/blank.jpg' data-lazy='http://one.invalid/r.jpg'>",base:base)?.absoluteString == "https://one.invalid/r.jpg", "Use secure image requests")
    check(HTML.poster("<div style='background-image:url(/bg.jpg)'></div>",base:base)?.path == "/bg.jpg","Cover background")
    var entry = Work(path:"/filmas/test",title:"Pavyzdys",poster:poster)
    let route = TitleRoute(work:entry)
    entry.year = "2024"
    entry.poster = nil
    check(route == TitleRoute(work:entry) && Set([route,TitleRoute(work:entry)]).count == 1,"One stable title destination after metadata updates")
    let media = URL(string:"https://media.invalid/feature.m3u8")!
    let ad = URL(string:"https://media.invalid/trailer.mp4")!
    let ep = Episode(number:0,pages:[ad,media,media,base])
    check(PlaybackPolicy.published(ep,work:entry,server:.auto,excluding:[]).map(\.url) == [media],
          "Select only the direct programme URL once")
    check(PlaybackPolicy.published(ep,work:entry,server:.filmux,excluding:[]).isEmpty &&
      PlaybackPolicy.published(ep,work:entry,server:.auto,excluding:[media]).isEmpty,"Keep manual choice and avoid failed URLs")
    check(PlaybackPolicy.resume(720,length:720) == 0 && PlaybackPolicy.resume(108,length:.nan) == 108 &&
          PlaybackPolicy.resume(50,length:720) == 50, "Resume inside actual video bounds")
  }
}
