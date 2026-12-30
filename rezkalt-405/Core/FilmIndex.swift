import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Only apply published identifiers when the title, release and media type agree.
enum FilmIndex {
  typealias Row = [String:Any]
  static let api = "https://api.imdbapi.dev/"
  static func alias(_ term:String, year:String?) -> MovieNames? {
    // Lithuanian theatrical title vs. shortened listing. See kcromuva.lt/filmai/riplis-talentas-zudyti/
    let variants = ["Talentas žudyti","Riplis. Talentas žudyti","A Talent for Murder","Талант к убийству"]
    guard year == nil || year == "2026", variants.map(MediaName.key).contains(MediaName.key(term)),
          year != nil || MediaName.key(term).contains("zudyti") else { return nil }
    return MovieNames(names:[term]+variants.filter { $0 != term },lt:variants[1],en:variants[2],ru:variants[3],
      year:"2026",series:false,databaseID:"1084409",facts:Publication(age:"N-16",minutes:106),artworkID:"tt14129116")
  }

  static func string(_ value:Any?) -> String? {
    if let number = value as? NSNumber { return number.stringValue }
    guard let s = value as? String, !s.isEmpty else { return nil }
    return s
  }
  static func photo(_ row:Row) -> URL? {
    let image = (row["primaryImage"] as? Row)?["url"] ?? (row["i"] as? Row)?["imageUrl"]
    if let raw = image as? String, let url = URL(string:raw), url.scheme == "https",
       url.host == "m.media-amazon.com" || url.host == "ia.media-imdb.com" { return url }
    if let p = row["profile_path"] as? String, p.take(#"^(/[\w-]+\.(?:jpg|png))$"#) != nil {
      return URL(string:"https://image.tmdb.org/t/p/w342"+p)
    }
    return nil
  }
  static func people(_ rows:[Row]) -> [Link] {
    var seen = Set<String>()
    let people = rows.compactMap { row -> Link? in
      let entry = row["name"] as? Row ?? row
      guard let name = (entry["displayName"] ?? entry["primaryName"] ?? entry["l"] ?? entry["name"]) as? String,
            !name.isEmpty else { return nil }
      let id = (entry["id"] as? String)?.take(#"^(nm\d{7,10})$"#)
      if entry["l"] != nil && id == nil { return nil }
      guard seen.insert(id ?? MediaName.key(name)).inserted else { return nil }
      return Link(path:id.map { "person/"+$0 } ?? "person-name/"+name,name:name,photo:photo(entry))
    }
    return merge(people,[])
  }
  static func suggestions(_ query:String) async -> [Link] {
    guard query.count >= 3, query.count <= 80,
          let key = query.lowercased().addingPercentEncoding(withAllowedCharacters:.alphanumerics),
          let initial = key.first, initial.isLetter else { return [] }
    let url = "https://v3.sg.media-imdb.com/suggestion/"+String(initial)+"/"+key+".json"
    let rows = await People.request(url,[:],timeout:2.7)?["d"] as? [Row] ?? []
    return people(rows)
  }

  static func work(_ row:Row) -> Work? {
    guard let id = (row["id"] as? String)?.take(#"^(tt\d{7,10})$"#),
      let title = row["primaryTitle"] as? String, !title.isEmpty,
      let raw = row["type"] as? String else { return nil }
    let kind = raw.replacingOccurrences(of:"_",with:"").lowercased()
    guard ["movie","tvmovie","tvseries","tvminiseries","short","tvspecial"].contains(kind) else { return nil }
    let series = kind.hasSuffix("series")
    var result = Work(path:(series ? "/serialai/":"/filmas/")+id,title:title,
      poster:photo(row) ?? URL(string:"https://images.metahub.space/poster/large/"+id+"/img"),year:string(row["startYear"]))
    result.source = "IMDb"
    result.originalName = row["originalTitle"] as? String
    result.imdbKey = id
    result.score = rating((row["rating"] as? Row)?["aggregateRating"])
    result.runtime = (row["runtimeSeconds"] as? Int).map { $0/60 }
    return result
  }
  static func rating(_ raw:Any?) -> String? {
    guard let clean = string(raw)?.replacingOccurrences(of:",",with:"."),
          let value = Double(clean), value.isFinite, value > 0, value <= 10 else { return nil }
    return String(format:"%.1f",value)
  }
  static func search(_ query:String) async -> [Work] {
    guard query.count >= 2 else { return [] }
    let data = await People.request(api+"search/titles",["query":query,"limit":"20"],timeout:3)
    return (data?["titles"] as? [Row] ?? []).compactMap(work)
  }
  static func filmography(_ id:String) async -> [Work] {
    guard id.take(#"^(nm\d{7,10})$"#) != nil else { return [] }
    var list = [Work](), others = [Work](), seen = Set<String>()
    var params = ["pageSize":"50"]
    for _ in 0..<5 {
      guard !Task.isCancelled, let data = await People.request(api+"names/"+id+"/filmography",params,timeout:4)
      else { break }
      let rows = (data["credits"] ?? data["filmography"] ?? data["titles"]) as? [Row] ?? []
      for row in rows {
        guard let item = work(row["title"] as? Row ?? row), seen.insert(item.id).inserted else { continue }
        let role = (row["category"] as? String ?? "").lowercased()
        if ["actor","actress",""].contains(role) { list.append(item) }
        else if ["director","writer","creator"].contains(role) { others.append(item) }
      }
      guard let next = data["nextPageToken"] as? String, !next.isEmpty, params["pageToken"] != next else { break }
      params["pageToken"] = next
    }
    return (list.isEmpty ? others : list).sorted { ($0.year ?? "") > ($1.year ?? "") }
  }

  struct Detail:Sendable {
    var imdb:String
    var number:String?
    var score:String?
    var votes:Int?
    var minutes:Int?
    var cast = [Link]()
    var directors = [Link]()
    var genres = [Link]()
    var country: String?
    var en:String?
    var lt:String?
    var ru:String?
    var synopsis:String?
    var poster:URL?
    var age:String?
  }
  static func resolve(_ seed:Work, known:String?) async -> Detail? {
    let keys = Set(Visi.titles(seed).map(MediaName.key))
    let existing = (known ?? seed.imdbKey ?? String(seed.path.split(separator:"/").last ?? "")).take(#"^(tt\d{7,10})$"#)
    if let existing { return await FilmCache.shared.load(existing,series:seed.series) }
    guard let year = seed.displayYear else { return nil }
    let title = seed.englishName ?? seed.originalName ?? seed.showName
    let matches = await search(title).filter { row in
      row.series == seed.series && row.displayYear == year && !keys.isDisjoint(with:Visi.titles(row).map(MediaName.key))
    }
    guard matches.count == 1, let imdb = matches.first?.imdbKey else { return nil }
    return await FilmCache.shared.load(imdb,series:seed.series)
  }

  static func fetch(_ id:String,series:Bool) async -> Detail? {
    guard id.take(#"^(tt\d{7,10})$"#) != nil else { return nil }
    let path = api+"titles/"+id
    let type = series ? "series":"movie"
    async let main = People.request(path,[:],timeout:4)
    async let extra = People.request(path+"/akas",[:],timeout:3)
    async let meta = People.request("https://v3-cinemeta.strem.io/meta/"+type+"/"+id+".json",[:],timeout:4)
    let original = await main ?? [:]
    let row:Row = original["id"] as? String == id ? original : [:]
    let aux = await meta?["meta"] as? Row ?? [:]
    let copy:Row = aux["id"] as? String == id && (aux["type"] as? String ?? type) == type ? aux : [:]
    let aliases = await extra?["akas"] as? [Row] ?? []
    if let item = work(row), item.series != series { return nil }
    if row["id"] as? String != id && copy["id"] as? String != id {
      return await CastDirectory.title(id,series:series)
    }
    var result = Detail(imdb:id)
    let stats = row["rating"] as? Row
    result.poster = photo(row) ?? ScreenMetadata.safePoster(copy["poster"] as? String)
    result.age = Publication.rating(string(copy["certification"] ?? copy["contentRating"]))
    result.score = rating(stats?["aggregateRating"]) ?? rating(copy["imdbRating"])
    result.votes = stats?["voteCount"] as? Int
    result.minutes = (row["runtimeSeconds"] as? Int).map { $0 / 60 } ?? Record.minutes(from:copy["runtime"] as? String)
    result.number = ScreenIdentity(string(copy["moviedb_id"] ?? copy["tmdb_id"]),series:series)?.number
    result.genres = ((copy["genres"] ?? row["genres"]) as? [String] ?? []).compactMap(Cinemeta.category)
    result.country = TileFacts.countryName(in:copy).map(TileFacts.short) ?? TileFacts.countryName(in:row).map(TileFacts.short)
    let directors = (copy["director"] as? [String] ?? []).map { Link(path:"person-name/"+$0,name:$0) }
    result.directors = merge(people(row["directors"] as? [Row] ?? []),directors)
    result.synopsis = row["plot"] as? String ?? copy["description"] as? String
    result.en = row["primaryTitle"] as? String ?? copy["name"] as? String
    for alias in aliases {
      guard let title = alias["text"] as? String ?? alias["title"] as? String else { continue }
      let country = alias["country"] as? Row
      switch country?["code"] as? String ?? alias["region"] as? String {
      case "RU": result.ru = result.ru ?? title
      case "LT": result.lt = result.lt ?? title
      case "US": result.en = title
      default: break
      }
    }
    let stars = people(row["stars"] as? [Row] ?? [])
    let backup = people(copy["credits_cast"] as? [Row] ?? [])
    let names = (copy["cast"] as? [String] ?? []).map { Link(path:"person-name/"+$0,name:$0) }
    result.cast = merge(stars,backup+names)
    if result.score == nil || result.cast.isEmpty,
       let page = await CastDirectory.title(id,series:series) {
      result.score = result.score ?? page.score
      result.votes = result.votes ?? page.votes
      result.cast = merge(result.cast,page.cast)
      result.directors = merge(result.directors,page.directors)
    }
    return result
  }
  static func merge(_ first:[Link],_ second:[Link]) -> [Link] {
    var result = [Link]()
    var byID = [String:Int]()
    var byName = [String:Int]()
    for var actor in first + second {
      let key = MediaName.key(actor.name)
      guard !key.isEmpty else { continue }
      let identified = actor.path.hasPrefix("person/nm")
      let existing = byID[actor.path] ?? byName[key].flatMap { index -> Int? in
        let other = result[index].path
        if identified && other.hasPrefix("person/nm") && other != actor.path { return nil }
        return index
      }
      if let i = existing {
        if result[i].photo == nil { result[i].photo = actor.photo }
        if identified && !result[i].path.hasPrefix("person/nm") {
          actor.photo = actor.photo ?? result[i].photo
          result[i] = actor
        }
        byID[actor.path] = i
        byName[key] = i
      } else {
        byID[actor.path] = result.count
        byName[key] = result.count
        result.append(actor)
      }
    }
    return result
  }
}

private actor FilmCache {
  static let shared = FilmCache()
  var rows = [String:FilmIndex.Detail]()
  var tasks = [String:Task<FilmIndex.Detail?,Never>]()
  func load(_ id:String,series:Bool) async -> FilmIndex.Detail? {
    let key = (series ? "s":"m")+id
    if let hit = rows[key] { return hit }
    if let task = tasks[key] { return await task.value }
    let task = Task { await FilmIndex.fetch(id,series:series) }
    tasks[key] = task
    defer { tasks[key] = nil }
    let row = await task.value
    if let row, row.score != nil || !row.cast.isEmpty {
      if rows.count >= 100 { rows.removeAll() }
      rows[key] = row
    }
    return row
  }
}
