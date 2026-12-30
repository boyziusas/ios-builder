import Foundation

// A catalogue link identifies a title. Only verified media URLs enter AVPlayer.
enum SevenMovies {
  static let home = URL(string:"https://7movies.la")!
  static func valid(_ url:URL) -> Bool {
    guard url.scheme == "https", url.host == home.host, url.port == nil,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
      let part = url.path.take(#"^/(?:movie|tv)/([1-9][0-9]{0,11})$"#)
    else { return false }
    let base = home.absoluteString
    return url.absoluteString == base+"/movie/"+part || url.absoluteString == base+"/tv/"+part
  }

  static func seed(_ names:MovieNames) -> Work? {
    guard let series = names.series, let id = ScreenIdentity(names.databaseID,series:series)
    else { return nil }
    return id.listing(names,on:.sevenMovies)
  }

  static func parse(_ html:String, listing:URL, seed:Work) -> Work? {
    guard valid(listing), listing == seed.listingURL,
          listing.path.hasPrefix("/tv/") == seed.series,
          let title = html.take(#"<title[^>]*>(.*?)</title>"#)?.plain,
          let parts = title.rows(#"^(.+?)\s*\(((?:19|20)[0-9]{2})\)\s*(?:[-–—|]|&mdash;).*7Movies"#).first,
          Visi.titles(seed).map(MediaName.key).contains(MediaName.key(parts[1])),
          seed.displayYear == nil || seed.displayYear == parts[2] else { return nil }
    var item = seed
    item.year = parts[2]
    for row in html.rows(#"(<meta\b[^>]+>)"#) {
      let tag = row[1]
      guard let text = tag.attr("content") else { continue }
      switch tag.attr("property") ?? tag.attr("name") {
      case "og:image":
        if let poster = URL(string:text), poster.scheme == "https", poster.host == "image.tmdb.org",
           poster.user == nil, poster.password == nil, poster.port == nil {
          item.poster = ScreenInfo.cover(text,base:listing) ?? poster
        }
      case "og:description","description":
        if item.summary == nil { item.summary = String(text.plain.prefix(1800)) }
      default: break
      }
    }
    return item
  }

  static func listed(_ seed:Work) async -> [Work] {
    guard let url = seed.listingURL, valid(url),
          let (html,final) = try? await Net.text(url,seconds:5),
          let item = parse(html,listing:final,seed:seed) else { return [] }
    return [item]
  }

  static func linkedID(_ work:Work) -> ScreenIdentity? {
    let links = [work.listingURL].compactMap { $0 } + (work.otherListings ?? [])
    var ids = links.compactMap { ScreenIdentity(listing:$0,series:work.series) }
    if let id = ScreenIdentity(work.tmdbKey,series:work.series) { ids.append(id) }
    guard let first = ids.first, ids.allSatisfy({ $0.number == first.number }) else { return nil }
    return first
  }

  static func match(_ work:Work) async -> MovieNames? {
    var seen = Set<String>()
    let linked = linkedID(work)
    for value in [work.englishName,work.originalName,work.showName].compactMap({$0}) {
      let title = work.series ? SeasonTitle.parse(value).title : value
      guard seen.insert(MediaName.key(title)).inserted, !Task.isCancelled else { continue }
      let names = await TitleLookup.shared.names(title,year:work.displayYear)
      guard names.series == work.series, names.matches(work), let id = names.databaseID,
            linked == nil || linked?.number == id else { continue }
      return names
    }
    return nil
  }

  static func details(_ work:Work,_ url:URL) async throws -> Record {
    guard valid(url), work.listingURL == url, let id = ScreenIdentity(listing:url,series:work.series)
    else { throw Problem.missing }
    if let names = await match(work), names.databaseID == id.number, let imdb = names.artworkID,
       let data = await Cinemeta.record(work,linkedIMDb:imdb) {
      return data.enriching(work)
    }
    try Task.checkCancellation()
    return Record(work:work,synopsis:work.summary ?? "",cast:[],
                  episodes:[Episode(number:work.series ? 1 : 0,pages:[url],origin:url)],
                  original:work.originalName,minutes:work.runtime)
  }

  static func destination(_ key:PlayKey) async throws -> VidRiftRoute {
    let item = key.work
    var identity = linkedID(item)
    if identity == nil, let names = await match(item) {
      identity = ScreenIdentity(names.databaseID,series:item.series)
    }
    if identity == nil, let info = await FilmIndex.resolve(item,known:item.imdbKey) {
      identity = ScreenIdentity(info.number,series:item.series)
    }
    try Task.checkCancellation()
    guard let id = identity, let route = VidRiftRoute(id,season:item.seasonNumber ?? 1,episode:key.episode)
    else { throw Problem.missing }
    return route
  }
}

struct VidRiftRoute: Sendable {
  static let origin = "https://embed.vidrift.net"
  let number:String
  let season:Int
  let episode:Int
  let url:URL
  init?(_ id:ScreenIdentity,season:Int,episode:Int) {
    guard id.series ? ((1...999).contains(season) && (1...9999).contains(episode)) : episode == 0
    else { return nil }
    let kind = id.series ? "tv/\(id.number)/\(season)/\(episode)" : "movie/"+id.number
    let options = "?autonext=0&hide=next,episodes,pausecard"
    guard let target = URL(string:Self.origin+"/embed/"+kind+options) else { return nil }
    self.url = target
    self.number = id.number
    self.season = id.series ? season : 0
    self.episode = episode
  }

  enum Event:Equatable {
    case ready, visible, hidden, ended, failure, unreleased, exit
    case time(Double,Double)
  }
  func event(_ message:[String:Any]) -> Event? {
    guard let type = message["type"] as? String,
      message["tmdbId"] as? String == number,
      message["mediaType"] as? String == (episode == 0 ? "movie" : "tv")
    else { return nil }
    if episode > 0 {
      guard message["season"] as? Int == season, message["episode"] as? Int == episode else { return nil }
    }
    switch type {
    case "vidrift:progress", "vidrift:paused":
      guard let position = message["currentTime"] as? Double, position.isFinite, position >= 0 else { return nil }
      if type == "vidrift:paused" { return .time(position,0) }
      guard let length = message["duration"] as? Double, length.isFinite, length > 0, position <= length else { return nil }
      return .time(position,length)
    case "vidrift:ui-visible": return .visible
    case "vidrift:ui-hidden": return .hidden
    case "vidrift:unpaused", "vidrift:state": return .ready
    case "vidrift:ended": return .ended
    case "vidrift:exit": return .exit
    case "vidrift:wont-play": return .failure
    case "vidrift:unreleased": return .unreleased
    default: return nil
    }
  }
}

extension VidRiftRoute {
  func address(for server: ViewingServer) -> URL? {
    switch server {
    case .sevenMovies: return url
    case .cineLite:
      let suffix = episode == 0 ? "" : "/\(season)/\(episode)"
      return URL(string:"https://embed.cinelite.st/" + number + suffix)
    default: return nil
    }
  }
}
