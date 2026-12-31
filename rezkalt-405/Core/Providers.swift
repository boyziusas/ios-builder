import Foundation

enum LookMovie {
  static let home = URL(string:"https://www.lookmovie.bz")!
  static let mirror = URL(string:"https://lookmovie2.to")!
  static let hosts = [home,mirror]
  static func origin(_ url:URL) -> URL? {
    guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
          let host = url.host?.lowercased() else { return nil }
    if ["lookmovie.bz","www.lookmovie.bz"].contains(host) { return home }
    if ["lookmovie2.to","www.lookmovie2.to"].contains(host) { return mirror }
    return nil
  }
  static func valid(_ url:URL) -> Bool {
    origin(url) != nil && url.path.take(#"^/(?:movies|shows)/view/([a-z0-9_-]+)/?$"#) != nil
  }
  static func searchURL(_ name:String, at base:URL = home) -> URL? {
    let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !title.isEmpty, title.count <= 160, hosts.contains(base) else { return nil }
    var url = URLComponents(url:base,resolvingAgainstBaseURL:false)!
    if base == mirror {
      url.path = "/movies/search"
      url.queryItems = [URLQueryItem(name:"q",value:title)]
    } else {
      url.path = "/search/" + title.replacingOccurrences(of:"/",with:" ")
    }
    return url.url
  }

  static func parse(_ html:String,at base:URL) -> [Work] {
    var output = [Work]()
    var positions = [String:Int]()
    for row in html.rows(#"<a\b([^>]*)>(.*?)</a>"#) {
      guard let url = HTML.link(row[1].attr("href"),at:base), valid(url) else { continue }
      let path = url.path
      let image = HTML.poster(row[2],base:base)
      let alt = row[2].take(#"<img\b[^>]*\balt=['"]([^'"]+)"#)
      let label = alt ?? row[1].attr("title") ?? row[2].plain
      let name = label.plain.replacingOccurrences(of:#"\s*\((?:19|20)\d{2}\)\s*$"#,with:"",options:.regularExpression)
      let year = row[2].inside("year")?.plain.take(#"^((?:19|20)\d{2})$"#)
        ?? label.take(#"\(((?:19|20)\d{2})\)$"#) ?? path.take(#"-((?:19|20)\d{2})/?$"#)
      if let i = positions[path] {
        output[i].poster = output[i].poster ?? image
        output[i].year = output[i].year ?? year
        continue
      }
      guard !name.isEmpty, name.count <= 175, name.uppercased() != "WATCH NOW",
            !name.contains("/10"), name.uppercased() != "HD" else { continue }
      let series = path.hasPrefix("/shows/")
      let key = MediaName.key(name)
      guard !key.isEmpty else { continue }
      let id = (series ? "/serialai/" : "/filmas/") + "look-" + url.lastPathComponent + (series ? "-1-sezonas" : "")
      var item = Work(path:id,title:name,poster:image,year:year)
      item.source = ViewingServer.lookMovie.label
      item.originalName = name
      item.listingURL = url
      positions[path] = output.count
      output.append(item)
      if output.count >= 72 { break }
    }
    return Catalog.mergeSearch(Shelf(items:[],genres:[],more:false),output).items
  }

  // The provider can return an exact result directly instead of a list.
  // Never pick a recommendation from that page as the search result.
  static func directResult(_ title:String,at url:URL) -> Work? {
    guard valid(url),url.query == nil,url.fragment == nil,
          let year = url.path.take(#"-((?:19|20)\d{2})/?$"#) else { return nil }
    let slug = String(url.lastPathComponent.dropLast(5)).replacingOccurrences(of:"-",with:" ")
    guard !MediaName.key(title).isEmpty, MediaName.key(slug) == MediaName.key(title) else { return nil }
    let series = url.path.hasPrefix("/shows/")
    let id = (series ? "/serialai/" : "/filmas/") + "look-" + url.lastPathComponent + (series ? "-1-sezonas" : "")
    return Work(path:id,title:title,year:year,originalName:title,source:ViewingServer.lookMovie.label,listingURL:url)
  }
  static func search(_ name:String, at base:URL) async throws -> [Work] {
    guard let url = searchURL(name,at:base) else { throw Problem.missing }
    let (body,final) = try await Net.text(url,seconds:8)
    guard origin(final) == base else { throw Problem.page }
    if let item = directResult(name,at:final) { return [item] }
    guard final.path.hasPrefix("/search/") || final.path.contains("/search") else { throw Problem.page }
    let rows = parse(body,at:final)
    guard !rows.isEmpty else { throw Problem.missing }
    return rows
  }
  static func search(_ name:String) async throws -> [Work] {
    try await Deadline.firstValid(hosts) { try await search(name,at:$0) }
  }
  static func page(term:String,index:Int) async throws -> Shelf {
    if !term.isEmpty {
      guard index == 1 else { throw Problem.missing }
      return Shelf(items:try await search(term),genres:[],more:false)
    }
    let url = index == 1 ? home : home.appendingPathComponent("movies/page/" + String(index))
    let (html,final) = try await Net.text(url)
    guard origin(final) == home else { throw Problem.page }
    let items = parse(html,at:final)
    guard !items.isEmpty else { throw Problem.missing }
    return Shelf(items:items,genres:[],more:html.contains("/movies/page/" + String(index+1)))
  }
  static func person(_ path:String) async throws -> Shelf {
    guard let url = HTML.link(path,at:home), origin(url) == home else { throw Problem.page }
    let (html,final) = try await Net.text(url)
    guard origin(final) == home, final.path == url.path else { throw Problem.missing }
    let items = parse(html,at:final)
    guard !items.isEmpty else { throw Problem.missing }
    return Shelf(items:items,genres:[],more:false)
  }

  static func episodeNumbers(_ html:String,season:Int) -> Set<Int> {
    Set(PublishedRoutes.entries(html).filter { $0.season == season }.map(\.number))
  }
  static func details(_ work:Work,_ url:URL) async throws -> Record {
    guard valid(url) else { throw Problem.page }
    let (html,final) = try await Net.text(url)
    guard valid(final), url.path == final.path else { throw Problem.missing }
    var item = work
    let body = html.components(separatedBy:"</h1>").last ?? html
    let metadata = body.components(separatedBy:"Release:").first ?? ""
    let summary = metadata.replacingOccurrences(of:#"<(script|style|iframe)\b[^>]*>.*?</\1>"#,with:"",options:[.regularExpression,.caseInsensitive])
    let clean = summary.plain
    item.score = HTML.rating(body) ?? item.score
    item.runtime = item.runtime ?? body.take(#"(?i)duration:\s*(?:<[^>]*>\s*)*(\d{1,3}\s*min)"#).flatMap(ScreenInfo.runtime)
    item.year = body.take(#"/movies/year/((?:19|20)\d{2})"#) ?? item.year
    let cast = body.rows(#"<a\b[^>]*href=['"](/actors/[^'"]+)['"][^>]*>(.*?)</a>"#).compactMap { row -> Link? in
      let name = HTML.personName(row[2].plain)
      return name.isEmpty ? nil : Link(path:"person-name/"+name,name:name)
    }
    let numbers = episodeNumbers(body,season:work.seasonNumber ?? 1)
    let eps = work.series ? numbers.sorted() : [0]
    var record = Record(work:item,background:nil,synopsis:clean.count < 2400 ? clean : "",cast:cast,
      episodes:eps.map { Episode(number:$0,pages:[final],origin:final) },trailer:nil,original:item.originalName,minutes:item.runtime)
    record.imdbID = body.take(#"/movie/(tt\d{7,10})"#)
    return record
  }
}

enum Hura {
  static let home = URL(string:"https://hurawatch.ws/home")!
  static func valid(_ url:URL) -> Bool {
    if PushCatalog.valid(url) { return true }
    guard url.scheme == "https", url.host == home.host, url.user == nil, url.password == nil,
          url.port == nil, url.fragment == nil, url.path == "/details",
          let items = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems,
          items.count == 2, let id = items.first(where:{$0.name == "id"})?.value,
          id.take(#"^([0-9]{1,12})$"#) != nil,
          let kind = items.first(where:{$0.name == "type"})?.value else { return false }
    return kind == "movie" || kind == "tv"
  }
  static func parse(_ html:String) -> [Work] {
    var seen = Set<String>()
    var rows = [Work]()
    for block in html.components(separatedBy:"autocomplete-item").dropFirst() {
      guard let info = block.rows(#"goToDetails\(\s*(\d{1,12})\s*,\s*['"](movie|tv)['"]\s*\)"#).first,
        let title = block.inside("autocomplete-title")?.plain, !title.isEmpty,
        let url = URL(string:"https://hurawatch.ws/details?id=" + info[1] + "&type=" + info[2]),
        valid(url), seen.insert(url.absoluteString).inserted else { continue }
      let series = info[2] == "tv"
      let year = block.inside("autocomplete-meta")?.plain.take(#"\b((?:19|20)\d{2})\b"#)
      let art = ScreenInfo.cover(HTML.poster(block,base:home)?.absoluteString,base:home)
      let path = (series ? "/serialai/" : "/filmas/") + "hura-" + info[1] + (series ? "-1-sezonas" : "")
      var row = Work(path:path,title:series ? title+" 1 Sezonas" : title,poster:art,year:year)
      row.source = ViewingServer.huraWatch.label
      row.originalName = title
      row.listingURL = url
      rows.append(row)
    }
    return rows
  }
  static func search(_ name:String) async throws -> [Work] {
    return try await PushCatalog.search(name)
  }
  static func details(_ work:Work,_ url:URL) async throws -> Record {
    if PushCatalog.valid(url) { return try await PushCatalog.record(work,at:url) }
    let hit = try await work.findListing { try await search($0) }
    var seed = work
    seed.listingURL = hit
    return try await PushCatalog.record(seed,at:hit)
  }
}

extension Work {
  var providerTitles:[String] {
    var seen = Set<String>()
    let first = [englishName, originalName, showName, lithuanianName, russianName, title].compactMap { $0 }
    let names = (first + (searchAliases ?? []) + Visi.titles(self)).flatMap { $0.components(separatedBy:"/") }
    return names.compactMap { input -> String? in
      let clean = input.trimmingCharacters(in:.whitespacesAndNewlines)
        .replacingOccurrences(of:#"\s*[\[(](?:19|20)\d{2}[\])]\s*$"#,with:"",options:.regularExpression)
      let title = SeasonTitle.parse(clean).title
      let key = MediaName.key(title)
      guard !key.isEmpty, title.count <= 160, seen.insert(key).inserted else { return nil }
      return title
    }
  }

  func findListing(_ search:@Sendable (String) async throws -> [Work]) async throws -> URL {
    // Retry an alternate spelling only for a genuine miss. A challenge is not a miss.
    for title in providerTitles.prefix(6) {
      try Task.checkCancellation()
      do {
        let rows = try await search(title)
        if let page = providerMatch(rows) { return page }
      } catch let issue as Problem {
        // A challenge/block/offline is not a miss; anything else may be
        // spelling-specific, so try the next language title.
        if [.verification,.blocked,.offline].contains(issue) { throw issue }
        continue
      }
    }
    throw Problem.missing
  }

  func providerMatch(_ rows:[Work]) -> URL? {
    let keys = Set(providerTitles.map(MediaName.key))
    let hits = rows.filter { item in
      if let mine = imdbKey, let theirs = item.imdbKey, mine != theirs { return false }
      if let mine = tmdbKey, let theirs = item.tmdbKey, mine != theirs { return false }
      // Show-wide links use a synthetic first-season route. Only a
      // season-specific result imposes a season before the episode lookup.
      let showPage = item.listingURL.map { LookMovie.valid($0) || PushCatalog.valid($0) || Movy.valid($0) || SevenMovies.valid($0) } ?? false
      if series, !showPage, let season = item.seasonNumber, season != (seasonNumber ?? 1) { return false }
      guard item.series == series, item.listingURL != nil,
            series || displayYear == nil || item.displayYear == nil || displayYear == item.displayYear else { return false }
      if let mine = imdbKey, !mine.isEmpty, mine == item.imdbKey { return true }
      if let mine = tmdbKey, !mine.isEmpty, mine == item.tmdbKey { return true }
      return item.providerTitles.contains { keys.contains(MediaName.key($0)) }
    }
    let linked = Set(hits.filter { row in
      (imdbKey?.isEmpty == false && imdbKey == row.imdbKey) ||
      (tmdbKey?.isEmpty == false && tmdbKey == row.tmdbKey)
    }.compactMap { $0.listingURL })
    if !linked.isEmpty { return linked.count == 1 ? linked.first : nil }
    if series {
      // Provider rows often carry the latest season's year, not the
      // premiere year; title+season+ID already guard identity, and the
      // resolver verifies the episode on the page before playing.
      return hits.compactMap { $0.listingURL }.sorted { $0.absoluteString < $1.absoluteString }.first
    }
    if let year = displayYear {
      let exact = hits.filter { $0.displayYear == year }
      // Duplicate uploads of the same title+year are not a wrong-movie
      // risk; page verification still gates playback.
      if let first = exact.compactMap({ $0.listingURL }).sorted(by: { $0.absoluteString < $1.absoluteString }).first {
        return first
      }
      if hits.contains(where: { $0.displayYear != nil }) { return nil }
    }
    return hits.compactMap { $0.listingURL }.sorted { $0.absoluteString < $1.absoluteString }.first
  }
}
