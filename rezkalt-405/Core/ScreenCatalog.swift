import Foundation

// Movy and Hura use different public routes. Keep the provider on each
// listing and never treat a movie id as a series id (or vice versa).
struct ScreenIdentity: Sendable {
  let number:String
  let series:Bool
  init?(_ number:String?,series:Bool) {
    guard let number, number.take(#"^([1-9][0-9]{0,11})$"#) == number else { return nil }
    self.number = number
    self.series = series
  }
  init?(listing:URL,series:Bool) {
    if Movy.valid(listing) || SevenMovies.valid(listing), series == listing.path.hasPrefix("/tv/") {
      self.init(listing.lastPathComponent,series:series)
    } else if Hura.valid(listing), series == (listing.query?.contains("type=tv") == true) {
      let items = URLComponents(url:listing,resolvingAgainstBaseURL:false)?.queryItems
      self.init(items?.first(where:{$0.name == "id"})?.value,series:series)
    } else { return nil }
  }
  func link(_ server:ViewingServer) -> URL? {
    let type = series ? "tv" : "movie"
    switch server {
    case .sevenMovies: return SevenMovies.home.appendingPathComponent(type).appendingPathComponent(number)
    case .movy: return Movy.home.appendingPathComponent(type).appendingPathComponent(number)
    case .huraWatch: return URL(string:"https://hurawatch.ws/details?id=" + number + "&type=" + type)
    default: return nil
    }
  }
  func listing(_ names:MovieNames,on server:ViewingServer) -> Work? {
    guard let url = link(server), names.series == series,
          let title = names.en ?? names.names.first, !title.isEmpty else { return nil }
    let base = server == .sevenMovies ? "seven-" : (server == .movy ? "movy-" : "hura-")
    let path = (series ? "/serialai/" : "/filmas/") + base + number + (series ? "-1-sezonas" : "")
    let art = names.artworkID.flatMap { URL(string:"https://images.metahub.space/poster/large/"+$0+"/img") }
    return Work(path:path,title:series ? title+" 1 Sezonas" : title,poster:art,year:names.year,
                originalName:title,englishName:names.en,russianName:names.ru,age:names.facts?.age,
                runtime:series ? nil : names.facts?.minutes,source:server.label,listingURL:url,
                imdbKey:names.artworkID,tmdbKey:number,lithuanianName:names.lt,searchAliases:names.names)
  }
}

enum Movy {
  static let home = URL(string:"https://www.movy.sc/")!
  static func origin(_ url: URL?) -> Bool {
    guard let url, let host = url.host?.lowercased(), url.scheme == "https",
          url.user == nil, url.password == nil, url.port == nil else { return false }
    return ["www.movy.sc","movy.sc"].contains(host)
  }
  static func valid(_ url:URL) -> Bool {
    origin(url) && url.query == nil && url.fragment == nil &&
      url.path.take(#"^/(?:movie|tv)/([1-9]\d{0,11})/?$"#) != nil
  }
  static func playURL(_ url:URL, series:Bool, season:Int, episode:Int) -> URL? {
    guard valid(url), series == url.path.hasPrefix("/tv/"),
          series ? ((1...999).contains(season) && (1...9999).contains(episode)) : episode == 0 else { return nil }
    var route = "/"+(series ? "tv" : "movie")+"/"+url.lastPathComponent
    // The series landing page is the provider first episode player.
    if series && (season != 1 || episode != 1) { route += "/\(season)/\(episode)" }
    return URL(string:route + "?play=true",relativeTo:home)?.absoluteURL
  }
  struct Row: Codable, Sendable {
    let href:String
    let name:String
    let year:String?
    let poster:String?
  }
  static func parse(_ raw:String) -> [Work] {
    guard let rows = try? JSONDecoder().decode([Row].self,from:Data(raw.utf8)) else { return [] }
    var seen = Set<String>()
    return rows.prefix(20).compactMap { row -> Work? in
      let title = row.name.plain
      guard !title.isEmpty, title.count <= 200,
            let url = HTML.link(row.href,at:home), valid(url), seen.insert(url.path).inserted else { return nil }
      let series = url.path.hasPrefix("/tv/")
      let path = (series ? "/serialai/" : "/filmas/") + "movy-" + url.lastPathComponent + (series ? "-1-sezonas" : "")
      let year = row.year?.take(#"^((?:19|20)\d{2})$"#)
      let art = ScreenInfo.cover(row.poster,base:home)
      return Work(path:path,title:series ? title+" 1 Sezonas" : title,poster:art,year:year,
                  originalName:title,source:ViewingServer.movy.label,listingURL:url)
    }
  }
  static func search(_ name:String) async throws -> [Work] {
    #if canImport(WebKit)
    return try await ScreenPage.search(name,on:.movy)
    #else
    throw Problem.unavailable
    #endif
  }
  static func details(_ work:Work,_ url:URL) async throws -> Record {
    #if canImport(WebKit)
    return try await ScreenPage.details(work,url,on:.movy)
    #else
    throw Problem.unavailable
    #endif
  }
}

struct ScreenInfo: Decodable, Sendable {
  let title:String
  let summary:String
  let metadata:[String]
  let cast:[String]
  let genres:[String]
  let seasons:[Int]
  let episodes:[Int]
  let poster:String?

  static func cover(_ source:String?,base:URL) -> URL? {
    guard let url = HTML.link(source,at:base) else { return nil }
    var image = url
    if url.host == "wsrv.nl", let raw = URLComponents(url:url,resolvingAgainstBaseURL:false)?
      .queryItems?.first(where:{$0.name == "url"})?.value,
      let original = HTML.link(raw,at:base), original.host == "image.tmdb.org" { image = original }
    if image.host == "image.tmdb.org",
        let file = image.path.take(#"^/t/p/(?:w\d+|original)/([A-Za-z0-9._-]+\.(?:jpg|jpeg|webp|png))$"#) {
      return URL(string:"https://image.tmdb.org/t/p/w780/"+file)
    }
    return HTML.upgraded(image)
  }
  static func runtime(_ value:String) -> Int? {
    let words = value.trimmingCharacters(in:.whitespacesAndNewlines)
    guard let hit = words.rows(#"^(?:(\d{1,2})\s*(?:h|hr|val\.?)\s*)?(?:(\d{1,3})\s*(?:m|min\.?))?$"#).first else { return nil }
    let minutes = (Int(hit[1]) ?? 0)*60 + (Int(hit[2]) ?? 0)
    return (1...1440).contains(minutes) ? minutes : nil
  }

  func record(_ seed:Work,url:URL,on server:ViewingServer) throws -> Record {
    let movie = server == .movy
    guard !title.isEmpty, movie ? Movy.valid(url) : (server == .huraWatch && Hura.valid(url)),
          seed.series == (movie ? url.path.hasPrefix("/tv/") : url.query?.contains("type=tv") == true)
      else { throw Problem.page }
    var item = seed
    item.listingURL = url
    item.poster = item.poster ?? Self.cover(poster,base:url)
    item.originalName = item.originalName ?? title.plain
    item.source = server.label
    let year = metadata.compactMap { $0.take(#"^((?:19|20)\d{2})\b"#) }.first
    if !item.series, let year, let expected = item.displayYear, year != expected { throw Problem.missing }
    item.year = item.year ?? year
    if !item.series { item.runtime = metadata.compactMap(Self.runtime).first ?? item.runtime }
    if let age = metadata.compactMap({$0.take(#"^(PG-13|PG|G|R|NC-17|TV-(?:Y7|Y|G|PG|14|MA))$"#)}).first {
      item.age = item.age ?? ("US · " + age)
    }
    if item.genres.isEmpty {
      item.genres = Link.distinctGenres(genres.compactMap { Cinemeta.category($0) })
    }
    var seen = Set<String>()
    let actors = cast.compactMap { value -> Link? in
      let name = HTML.personName(value)
      guard !name.isEmpty, name.count <= 90, seen.insert(SeasonTitle.key(name)).inserted else { return nil }
      return Link(path:"person-name/"+name,name:name)
    }
    let current = item.seasonNumber ?? 1
    let numbers = item.series ? Set(episodes.filter { (1...9999).contains($0) }).sorted() : [0]
    let links = numbers.map { number -> Episode in
      let play = movie ? Movy.playURL(url,series:item.series,season:current,episode:number) : url
      return Episode(number:number,pages:play.map { [$0] } ?? [],origin:url)
    }
    var record = Record(work:item,background:nil,synopsis:summary.plain,cast:actors,episodes:links,
                        trailer:nil,original:item.originalName,minutes:item.runtime)
    if item.series {
      let key = movie ? url.lastPathComponent : (url.query?.take(#"\bid=(\d+)"#) ?? "")
      let prefix = "/serialai/" + (movie ? "movy-" : "hura-") + key
      record.seasons = Set(seasons.filter { (1...999).contains($0) } + [current]).sorted().map { n in
        Work(path:"\(prefix)-\(n)-sezonas",title:item.showName + " \(n) Sezonas",poster:item.poster,
             year:item.year,genres:item.genres,originalName:item.originalName,englishName:item.englishName,
             russianName:item.russianName,source:server.label,listingURL:url)
      }
    }
    return record
  }
}
