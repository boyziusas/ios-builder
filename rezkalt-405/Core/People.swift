import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum People {
  static func request(_ base:String,_ fields:[String:String],timeout:Double = 2.5) async -> [String:Any]? {
    guard !Task.isCancelled, var parts = URLComponents(string:base) else { return nil }
    if !fields.isEmpty { parts.queryItems = fields.map { URLQueryItem(name:$0.key,value:$0.value) } }
    guard let url = parts.url else { return nil }
    var request = URLRequest(url:url,timeoutInterval:timeout)
    request.setValue("RezkaLT/4.0.0 (iOS filmography search)",forHTTPHeaderField:"User-Agent")
    guard let (data,response) = try? await URLSession.shared.data(for:request),
      (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return try? JSONSerialization.jsonObject(with:data) as? [String:Any]
  }

  static func portrait(_ name:String) async -> URL? {
    guard !Task.isCancelled, (3...100).contains(name.count), !name.contains("|") else { return nil }
    let params = ["action":"query","titles":name,"format":"json","formatversion":"2",
                  "prop":"pageimages|extracts","exintro":"1","explaintext":"1","exsentences":"2",
                  "redirects":"1","piprop":"thumbnail","pithumbsize":"360"]
    guard let data = await request("https://en.wikipedia.org/w/api.php",params,timeout:3),
          let result = data["query"] as? FilmIndex.Row,
          let page = (result["pages"] as? [FilmIndex.Row])?.first,
          let title = page["title"] as? String,
          MediaName.key(String(title.split(separator:"(").first ?? "")) == MediaName.key(name),
          let about = page["extract"] as? String,
          about.take(#"(?i)\b(actor|actress|performer|director|filmmaker|screenwriter|comedian)\b"#) != nil,
          let value = (page["thumbnail"] as? FilmIndex.Row)?["source"] as? String,
          let url = URL(string:value), url.scheme == "https",url.host == "upload.wikimedia.org" else { return nil }
    return url
  }

  static func suggest(_ query:String) async -> [Link] {
    guard (3...80).contains(query.count) else { return [] }
    let ru = query.range(of:#"[А-Яа-яЁё]"#,options:.regularExpression) != nil
    let params = ["action":"wbsearchentities","language":ru ? "ru":"en","uselang":"en","search":query,"limit":"30","format":"json"]
    async let wiki = request("https://www.wikidata.org/w/api.php",params)
    async let store = request("https://itunes.apple.com/search",["term":query,"entity":"movie","country":"us","attribute":"directorTerm","limit":"24"])
    async let portraits = PeopleCache.shared.list(query)
    async let surname = Deadline.value(2.2) { await surnamePeople(query) }
    var people = [Link]()
    if let rows = await wiki?["search"] as? [[String:Any]] {
      for row in rows {
        guard let id = row["id"] as? String, id.take(#"^(Q\d+)$"#) != nil,
          let detail = row["description"] as? String,
          detail.take(#"\b(director|filmmaker|actor|actress|screenwriter|writer|producer|author)\b"#) != nil,
          let name = row["label"] as? String else { continue }
        let label = (row["match"] as? [String:Any])?["text"] as? String ?? name
        people.append(Link(path:"person/" + id,name:ru ? label : name))
      }
    }
    if let rows = await store?["results"] as? [[String:Any]] {
      for row in rows {
        guard let name = row["artistName"] as? String else { continue }
        people.append(Link(path:"director/" + name,name:name))
      }
    }
    var seen = Set<String>()
    let parts = MediaName.key(query).split(separator:"-")
    let named = await portraits
    // Surname results keep their rank when they arrive in time, but a slow
    // SPARQL query must not delay fast IMDb/Wikidata/iTunes suggestions.
    let surnameFirst = (await surname) ?? []
    let matches = (surnameFirst + named + people).filter { person in
      let key = MediaName.key(person.name)
      return parts.allSatisfy { key.contains($0) } && seen.insert(key).inserted
    }
    // Preserve source rank: surnamePeople is sitelink-ordered (Jenna Ortega
    // first for "Ortega"); alphabetical re-sort destroyed that.
    return Array(matches.prefix(12))
  }

  // Surname-only search ("Ortega") via family name (P734), most-linked first.
  static func surnamePeople(_ query:String) async -> [Link] {
    let token = query.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !token.contains(" "), token.count >= 3,
      token.range(of:#"^[\p{L}'-]+$"#,options:.regularExpression) != nil else { return [] }
    let label = token.prefix(1).uppercased() + token.dropFirst()
    let sparql = """
    SELECT DISTINCT ?person ?personLabel ?desc ?links WHERE {
      ?family rdfs:label "\(label)"@en .
      ?person wdt:P734 ?family ; wdt:P106 ?occ ; wikibase:sitelinks ?links .
      VALUES ?occ { wd:Q33999 wd:Q10800557 wd:Q2526255 wd:Q28389 wd:Q3455803 wd:Q3282637 }
      OPTIONAL { ?person schema:description ?desc FILTER(LANG(?desc) = "en") }
      SERVICE wikibase:label { bd:serviceParam wikibase:language "en,lt,ru". }
    } ORDER BY DESC(?links) LIMIT 12
    """
    let data = await request("https://query.wikidata.org/sparql",
      ["format":"json","query":sparql],timeout:6)
    guard let rows = (data?["results"] as? [String:Any])?["bindings"] as? [[String:[String:String]]]
    else { return [] }
    return rows.compactMap { row in
      guard let uri = row["person"]?["value"], let id = uri.take(#"(Q\d+)$"#),
        let name = row["personLabel"]?["value"],
        let desc = row["desc"]?["value"],
        desc.take(#"\b(actor|actress|director|filmmaker|screenwriter|producer)\b"#) != nil
      else { return nil }
      return Link(path:"person/" + id,name:name)
    }
  }

  static func credits(_ path:String) async throws -> Shelf {
    if let cached = await PeopleCache.shared.credits(path) { return cached }
    let name = await PeopleCache.shared.name(for:path)
    async let primary = try? await primaryCredits(path)
    async let store: Shelf? = {
      guard let name, !path.hasPrefix("director/") else { return nil }
      return await CastDirectory.movieCredits(name)
    }()
    if let shelf = await primary, !shelf.items.isEmpty {
      await PeopleCache.shared.store(shelf, for: path)
      return shelf
    }
    try Task.checkCancellation()
    if let shelf = await store, !shelf.items.isEmpty {
      await PeopleCache.shared.store(shelf, for: path)
      return shelf
    }
    throw Problem.unavailable
  }

  /// Warm the filmography cache for visible cast so tapping an actor is
  /// instant instead of starting network work after navigation.
  static func prefetch(_ people: [Link]) {
    for person in people.prefix(8) {
      Task(priority: .utility) { _ = try? await credits(person.path) }
    }
  }

  private static func primaryCredits(_ path:String) async throws -> Shelf {
    var items = [Work]()
    if let id = path.take(#"^person/(nm\d{7,10})$"#) {
      let works = await FilmIndex.filmography(id)
      if !works.isEmpty { return Shelf(items:works,genres:[],more:false) }
      let lookup = "SELECT DISTINCT ?person WHERE { ?person wdt:P345 \"" + id + "\" } LIMIT 2"
      let data = await request("https://query.wikidata.org/sparql",["format":"json","query":lookup],timeout:4)
      guard let result = data?["results"] as? [String:Any],
            let rows = result["bindings"] as? [[String:[String:String]]], rows.count == 1,
            let entity = rows[0]["person"]?["value"]?.take(#"/(Q\d+)$"#) else { throw Problem.unavailable }
      return try await primaryCredits("person/"+entity)
    }
    if let id = path.take(#"^person/(Q\d+)$"#) {
      let sparql = """
      SELECT DISTINCT ?item ?itemLabel ?date ?imdb ?kind WHERE {
        VALUES ?role { wdt:P57 wdt:P161 wdt:P58 wdt:P170 wdt:P162 }
        ?item ?role wd:\(id) ; wdt:P31 ?kind ; wdt:P345 ?imdb .
        VALUES ?kind { wd:Q11424 wd:Q5398426 wd:Q506240 wd:Q24869 wd:Q29168811 }
        OPTIONAL { ?item wdt:P577 ?date }
        SERVICE wikibase:label { bd:serviceParam wikibase:language "en,lt,ru". }
      } ORDER BY DESC(?date) LIMIT 350
      """
      let data = await request("https://query.wikidata.org/sparql",["format":"json","query":sparql],timeout:7)
      guard let result = data?["results"] as? [String:Any],
        let rows = result["bindings"] as? [[String:[String:String]]] else { throw Problem.unavailable }
      var seen = Set<String>()
      for row in rows {
        guard let title = row["itemLabel"]?["value"], let imdb = row["imdb"]?["value"],
          imdb.take(#"^(tt\d{7,10})$"#) != nil, seen.insert(imdb).inserted else { continue }
        let series = row["kind"]?["value"]?.hasSuffix("Q5398426") == true || row["kind"]?["value"]?.hasSuffix("Q506240") == true
        var item = Work(path:(series ? "/serialai/" : "/filmas/") + imdb,title:title,
          poster:URL(string:"https://images.metahub.space/poster/large/"+imdb+"/img"),
          year:row["date"]?["value"]?.take(#"^(\d{4})"#))
        item.source = "Wikidata"
        item.imdbKey = imdb
        items.append(item)
      }
    } else if path.hasPrefix("person-name/") {
      let name = String(path.dropFirst(12))
      let found = await suggest(name)
      guard let person = found.first(where: {
        MediaName.key($0.name) == MediaName.key(name)
      }) else { throw Problem.unavailable }
      return try await primaryCredits(person.path)
    } else if path.hasPrefix("director/") {
      let name = String(path.dropFirst(9))
      let data = await request("https://itunes.apple.com/search",["term":name,"entity":"movie","attribute":"directorTerm","country":"us","limit":"150"])
      guard let rows = data?["results"] as? [[String:Any]] else { throw Problem.unavailable }
      for row in rows {
        guard let title = row["trackName"] as? String, let artist = row["artistName"] as? String,
          MediaName.key(name) == MediaName.key(artist), let track = row["trackId"] as? Int else { continue }
        var item = Work(path:"/filmas/store-" + String(track),title:title,
          poster:(row["artworkUrl100"] as? String).flatMap { URL(string:$0.replacingOccurrences(of:"100x100bb",with:"1200x1200bb")) },
          year:(row["releaseDate"] as? String)?.take(#"^(\d{4})"#))
        item.source = "Apple"
        items.append(item)
      }
    }
    return Catalog.mergeSearch(Shelf(items:[],genres:[],more:false),items)
  }
}

// Cinemeta (already used for trailer IDs) supplies the "most watched now"
// catalog and full metadata for titles found via an actor, which otherwise
// opened as an empty record (no synopsis, IMDb "-", age "Nenurodyta").
enum Cinemeta {
  private struct Page: Decodable { let metas: [Entry] }
  private struct Single: Decodable { let meta: Entry }
  private struct Clip: Decodable { let ytId: String?; let source: String?; let type: String? }
  private struct Video: Decodable { let season: Int?; let episode: Int? }
  private struct YearValue: Decodable {
    let value:String?
    init(from decoder:Decoder) throws {
      let box = try decoder.singleValueContainer()
      if let number = try? box.decode(Int.self) { value = String(number) }
      else { value = try? box.decode(String.self) }
    }
  }
  private struct Entry: Decodable {
    let id: String
    let name: String?
    let type: String?
    let releaseInfo: String?
    let year: YearValue?
    let released: String?
    let poster: String?
    let background: String?
    let description: String?
    let imdbRating: String?
    let runtime: String?
    let genres: [String]?
    let country: String?
    let cast: [String]?
    let director: [String]?
    let trailers: [Clip]?
    let trailerStreams: [Clip]?
    let videos: [Video]?
  }

  private static func fetch<T: Decodable>(_ type: T.Type, _ path: String) async -> T? {
    guard let url = URL(string: "https://v3-cinemeta.strem.io/" + path) else { return nil }
    var request = URLRequest(url: url, timeoutInterval: 4)
    request.setValue("RezkaLT/3.0 (catalog)", forHTTPHeaderField: "User-Agent")
    guard let (data, response) = try? await URLSession.shared.data(for: request),
      (response as? HTTPURLResponse)?.statusCode == 200
    else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }

  private static func work(_ entry: Entry, series: Bool) -> Work? {
    guard entry.id.take(#"^(tt\d{7,10})$"#) != nil, let name = entry.name, !name.isEmpty
    else { return nil }
    var item = Work(
      path: (series ? "/serialai/" : "/filmas/") + entry.id, title: name,
      poster: entry.poster.flatMap { URL(string: $0) },
      year: (entry.releaseInfo ?? entry.year?.value ?? entry.released)?.take(#"^(\d{4})"#))
    item.release = entry.released?.take(#"^(\d{4}-\d\d-\d\d)"#)
    item.source = "Cinemeta"
    item.imdbKey = entry.id
    item.englishName = name
    item.score = FilmIndex.rating(entry.imdbRating)
    item.country = entry.country.map(TileFacts.short)
    item.summary = entry.description
    item.runtime = entry.runtime?.take(#"(\d+)"#).flatMap { Int($0) }
    item.genres = (entry.genres ?? []).compactMap(category)
    return item
  }

  static func searchTitles(_ query:String,series:Bool) async -> [Work] {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn:"/?#&=%")
    guard let term = query.addingPercentEncoding(withAllowedCharacters:allowed), !term.isEmpty else { return [] }
    let kind = series ? "series" : "movie"
    let rows = await fetch(Page.self,"catalog/\(kind)/top/search=\(term).json")?.metas ?? []
    return rows.compactMap { work($0,series:series) }
  }

  private static let genreNames = [
    "dramos": "Drama", "komedijos": "Comedy", "veiksmo": "Action",
    "trileriai": "Thriller", "siaubo": "Horror", "fantastiniai": "Fantasy",
    "animaciniai": "Animation", "kriminaliniai": "Crime", "nuotykiai": "Adventure",
    "romantiniai": "Romance", "vesternai": "Western", "dokumentiniai": "Documentary",
    "seimyniniai": "Family", "seimai": "Family", "moksliniai": "Sci-Fi", "mistiniai": "Mystery", "kariniai": "War",
    "biografiniai": "Biography", "istoriniai": "History", "muzikiniai": "Music",
    "sportas": "Sport", "fantasy": "Fantasy", "fantazija": "Fantasy",
  ]

  static func category(_ text:String) -> Link? {
    let name = text.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !name.isEmpty else { return nil }
    let normal = name == "Science Fiction" ? "Sci-Fi" : name
    if let link = Link.catalogGenres.first(where:{ $0.genreKey == GenreLabels.key(name) }) { return link }
    if let link = Link.catalogGenres.first(where:{ genreNames[$0.genreKey]?.lowercased() == normal.lowercased() }) { return link }
    return Link(path:"/zanrai/"+SeasonTitle.key(normal),name:normal)
  }

  static func latest(index:Int,genre:Link?,series:Bool,needed:Bool) async -> [Work] {
    guard needed, !Task.isCancelled else { return [] }
    let today = String(ISO8601DateFormatter().string(from:Date()).prefix(10))
    let year = String(today.prefix(4))
    let kind = series ? "series" : "movie"
    let skip = max(0,index - 1) * 25
    let extra = skip == 0 ? "" : "&skip=\(skip)"
    let path = "catalog/\(kind)/year/genre=\(year)\(extra).json"
    let rows = await fetch(Page.self,path)?.metas ?? []
    return rows.prefix(25).compactMap { row -> Work? in
      guard row.type == nil || row.type == kind, let item = work(row,series:series),
            item.year == year, item.release.map({ $0 <= today }) ?? true,
            Kind.all.matches(item,genre:genre) else { return nil }
      return item
    }
  }

  // Most watched now: Cinemeta "top" catalogs, movies and series interleaved
  // by rank, endless via skip pagination.
  static func popular(index: Int, genre: Link?) async throws -> Shelf {
    let skip = max(0, index - 1) * 25
    let genreName = genre.flatMap { genreNames[$0.genreKey] ?? (genreNames.values.contains($0.name) ? $0.name : nil) }
    @Sendable func path(_ kind: String) -> String {
      var extra = [String]()
      if let genreName { extra.append("genre=" + genreName) }
      if skip > 0 { extra.append("skip=\(skip)") }
      return "catalog/\(kind)/top" + (extra.isEmpty ? "" : "/" + extra.joined(separator: "&")) + ".json"
    }
    async let movies = fetch(Page.self, path("movie"))
    async let shows = fetch(Page.self, path("series"))
    let filmRows = Array(((await movies)?.metas ?? []).prefix(25))
    let showRows = Array(((await shows)?.metas ?? []).prefix(25))
    var items = [Work]()
    for rank in 0..<max(filmRows.count, showRows.count) {
      if rank < filmRows.count, let item = work(filmRows[rank], series: false) { items.append(item) }
      if rank < showRows.count, let item = work(showRows[rank], series: true) { items.append(item) }
    }
    if let genre, genreName == nil {
      items = items.filter { Kind.popular.matches($0, genre: genre) }
    }
    guard !items.isEmpty else { throw index > 1 ? Problem.missing : Problem.unavailable }
    return Shelf(items: items, genres: [], more: filmRows.count >= 25 || showRows.count >= 25)
  }

  // Full details for an IMDb-keyed title (actor filmography, Populiariausi)
  // when no catalog listing matches: synopsis, cast, score, runtime, backdrop.
  static func record(_ seed: Work, linkedIMDb: String? = nil) async -> Record? {
    guard let imdb = linkedIMDb ?? seed.path.split(separator: "/").last.map(String.init),
      imdb.take(#"^(tt\d{7,10})$"#) != nil,
      let page = await fetch(Single.self, "meta/\(seed.series ? "series" : "movie")/\(imdb).json"),
      page.meta.id == imdb, var item = work(page.meta, series: seed.series)
    else { return nil }
    item.poster = seed.poster ?? item.poster
    item.year = item.year ?? seed.year
    let cast = (page.meta.cast ?? []).map {
      Link(path: "person-name/" + $0, name: $0)
    }
    let directors = (page.meta.director ?? []).prefix(6).map {
      Link(path: "person-name/" + $0, name: $0)
    }
    var episodes = [Episode]()
    var seasons:[Work]?
    let listing = linkedIMDb == nil ? nil : seed.listingURL
    if let url = listing {
      guard SevenMovies.valid(url), seed.series == url.path.hasPrefix("/tv/") else { return nil }
      var catalog = seed
      catalog.poster = seed.poster ?? item.poster
      catalog.score = item.score ?? seed.score
      catalog.year = seed.year ?? item.year
      catalog.country = seed.country ?? item.country
      catalog.summary = item.summary ?? seed.summary
      catalog.runtime = seed.runtime ?? item.runtime
      if catalog.genres.isEmpty { catalog.genres = item.genres }
      item = catalog
    }
    if seed.series {
      let videos = page.meta.videos ?? []
      let seasonList = Set(videos.compactMap(\.season).filter { (1...999).contains($0) }).sorted()
      let season = listing == nil ? (seasonList.first ?? 1) : (seed.seasonNumber ?? 1)
      let numbers = Set(videos.filter { ($0.season ?? season) == season }
        .compactMap(\.episode).filter { (1...9999).contains($0) }).sorted()
      episodes = (numbers.isEmpty ? [1] : numbers).map {
        Episode(number: $0, pages: listing.map { [$0] } ?? [], origin: listing)
      }
      if let url = listing {
        seasons = Set(seasonList + [season]).sorted().map { n in
          Work(path:"/serialai/seven-\(url.lastPathComponent)-\(n)-sezonas",
               title:item.showName + " \(n) Sezonas",poster:item.poster,year:item.year,score:item.score,
               genres:item.genres,originalName:item.originalName,englishName:item.englishName,
               russianName:item.russianName,age:item.age,source:ViewingServer.sevenMovies.label,listingURL:url)
        }
      }
    } else if let url = listing {
      episodes = [Episode(number:0,pages:[url],origin:url)]
    }
    let clips = ((page.meta.trailers ?? []) + (page.meta.trailerStreams ?? []))
      .compactMap { $0.ytId ?? $0.source }
    return Record(
      work: item, background: page.meta.background.flatMap { URL(string: $0) },
      synopsis: page.meta.description ?? seed.summary ?? "", cast: Array(cast),
      episodes: episodes, trailer: nil, original: nil, minutes: item.runtime,
      directors: Array(directors), seasons: seasons, metadataOnly: episodes.isEmpty,
      youtubeIDs: clips.isEmpty ? nil : clips, imdbID: imdb)
  }
}

actor PortraitCache {
  static let shared = PortraitCache()
  private var stored = [String:URL]()
  private var busy = [String:Task<URL?,Never>]()
  func load(_ name:String) async -> URL? {
    let key = MediaName.key(name)
    if let url = stored[key] { return url }
    if let pending = busy[key] { return await pending.value }
    let task = Task { await People.portrait(name) }
    busy[key] = task
    defer { busy[key] = nil }
    let result = await task.value
    if stored.count > 360 { stored.removeAll(keepingCapacity:true) }
    if let result { stored[key] = result }
    return result
  }
}

actor PeopleCache {
  static let shared = PeopleCache()
  private var jobs = [String:Task<[Link],Never>]()
  private var cache = [String:[Link]]()
  private var names = [String:String]()
  private var filmography = [String:(Date,Shelf)]()
  func credits(_ path:String) -> Shelf? {
    guard let hit = filmography[path], Date().timeIntervalSince(hit.0) < 6 * 3600 else { return nil }
    return hit.1
  }
  func store(_ shelf:Shelf, for path:String) {
    if filmography.count >= 80 { filmography.removeAll(keepingCapacity:true) }
    filmography[path] = (Date(), shelf)
  }
  func note(_ person:Link) {
    if names.count >= 400 { names.removeAll(keepingCapacity:true) }
    names[person.path] = person.name
  }
  func name(for path:String) -> String? {
    if path.hasPrefix("person-name/") { return String(path.dropFirst(12)) }
    return names[path]
  }
  func list(_ name:String) async -> [Link] {
    let key = name.lowercased()
    if let memo = cache[key] { return memo }
    if let task = jobs[key] { return await task.value }
    let task = Task { await FilmIndex.suggestions(name) }
    jobs[key] = task
    defer { jobs[key] = nil }
    let result = await task.value
    if cache.count >= 120 { cache.removeAll(keepingCapacity:true) }
    if !result.isEmpty { cache[key] = result }
    return result
  }
}
