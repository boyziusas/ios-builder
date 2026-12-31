import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum SliderSnap {
  static func index(current:Int, offset:Double, travel:Double, predicted:Double, count:Int = 3) -> Int {
    let last = max(0, count - 1)
    let clamped = min(Double(last), max(0, offset))
    let nearest = Int(clamped.rounded())
    if nearest != current { return nearest }
    guard abs(travel) >= 0.08, abs(travel) >= 0.29 || abs(predicted) >= 0.5,
          travel * predicted >= 0 else { return current }
    return min(last,max(0,current + (travel > 0 ? 1 : -1)))
  }
}

struct MediaName: Sendable {
  let title: String
  let year: String?
  let episode: String?
  var display: String { title + (episode.map { " · " + $0 } ?? "") }

  init(_ value: String) {
    var raw = value.replacingOccurrences(of:#"[._]+"#,with:" ",options:.regularExpression)
      .replacingOccurrences(of:#"(?i)\s*\[?(?:https?://|www\.)\S+.*$"#,with:"",options:.regularExpression)
      .trimmingCharacters(in:.whitespacesAndNewlines)
    let ep = raw.take(#"(?i)\b(S\d{1,3}E\d{1,4})\b"#)
    episode = ep?.uppercased()
    if let ep, let r = raw.range(of:ep) { raw = String(raw[..<r.lowerBound]) }
    raw = raw.replacingOccurrences(of:#"(?i)[\s\[(-]+(?:bd[r]?ip|brrip|blu[ -]?ray|web[ -]?(?:dl|rip)|hdrip|dvd[r]?ip|remux|[xh]26[45]|hevc|4k|720p|1080[pi]|2160p)\b.*$"#,with:"",options:.regularExpression)
    let candidate = raw.rows(#"^(.+?)[\s\[(]+((?:19|20)\d{2})(?:\s*[\])]|$|\s*[-–\[])"#).last
    let maxYear = Calendar.current.component(.year,from:Date()) + 3
    let hit = candidate.flatMap { row -> [String]? in
      guard let release = Int(row[2]), release <= maxYear else { return nil }
      return row
    }
    year = hit?[2]
    let name = (hit?[1] ?? raw).trimmingCharacters(in:CharacterSet(charactersIn:" -–·(["))
    title = name.isEmpty ? value : name
  }

  static func key(_ value:String) -> String {
    SeasonTitle.key(value.replacingOccurrences(of:"’",with:"").replacingOccurrences(of:"'",with:""))
  }

  // Allow punctuation in a film title, including "Title: Subtitle", while
  // keeping filenames from cameras, addresses and paths out of web queries.
  static func usableTitle(_ value: String) -> Bool {
    guard (2...120).contains(value.count),
          value.rangeOfCharacter(from:.controlCharacters) == nil,
          value.rangeOfCharacter(from:CharacterSet(charactersIn:"@/\\")) == nil,
          value.range(of:#"(?i)^(IMG|VID|DCIM|Screen[ _-]?Recording|Recording|PXL|DSC|GOPR|DJI|MOV)(?:\b|[_.\s-]*\d)"#, options:.regularExpression) == nil,
          value.range(of:#"(?i)^(?:file|https?|mailto|tel|data|ftp):|^[a-zA-Z]:[\\/]|^www\."#,options:.regularExpression) == nil
    else { return false }
    return true
  }

  static func poster(_ data:Data, name:String, year:String?, series:Bool) -> URL? {
    struct Index: Decodable {
      struct Entry: Decodable {
        let name:String?
        let releaseInfo:String?
        let type:String?
        let poster:String?
      }
      let metas:[Entry]
    }
    guard let rows = try? JSONDecoder().decode(Index.self,from:data) else { return nil }
    let valid = rows.metas.filter { row in
      row.type == (series ? "series" : "movie") && key(row.name ?? "") == key(name)
        && (year == nil || row.releaseInfo?.prefix(4) == year?.prefix(4))
    }
    guard valid.count == 1, let value = valid.first?.poster, let url = URL(string:value),
      url.scheme == "https", url.user == nil, url.password == nil, let host = url.host,
      ["metahub.space","strem.io","media-amazon.com","tmdb.org","cinemeta.live"].contains(where:{host == $0 || host.hasSuffix("." + $0)})
    else { return nil }
    return url
  }
}

struct MovieNames: Sendable {
  var names:[String]
  var lt:String?
  var en:String?
  var ru:String?
  var year:String?
  var series:Bool?
  var entity:String?
  var databaseID:String?
  var facts:Publication?
  var artworkID:String?
  var keys:Set<String> { Set(names.map(MediaName.key)) }
  func matches(_ item:Work) -> Bool {
    (series == nil || series == item.series) && (item.series || year == nil || item.displayYear == nil || year == item.displayYear)
      && (item.tmdbKey == nil || databaseID == nil || item.tmdbKey == databaseID)
      && (item.imdbKey == nil || artworkID == nil || item.imdbKey == artworkID)
      && !keys.isDisjoint(with:item.providerTitles.map(MediaName.key))
  }
}

actor TitleLookup {
  static let shared = TitleLookup()
  private var previous = [String:MovieNames]()
  private var active = [String:Task<MovieNames,Never>]()

  private func json(_ params:[String:String]) async -> [String:Any]? {
    var address = URLComponents(string:"https://www.wikidata.org/w/api.php")!
    address.queryItems = params.map { URLQueryItem(name:$0.key,value:$0.value) } + [URLQueryItem(name:"format",value:"json")]
    guard let url = address.url, !Task.isCancelled else { return nil }
    var request = URLRequest(url:url,timeoutInterval:2.5)
    request.setValue("RezkaLT/4.0.0 (iOS movie title lookup)",forHTTPHeaderField:"User-Agent")
    guard let (data,response) = try? await URLSession.shared.data(for:request),
      (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return try? JSONSerialization.jsonObject(with:data) as? [String:Any]
  }

  func names(_ term:String, year:String? = nil) async -> MovieNames {
    let key = MediaName.key(term)
    if let resolved = FilmIndex.alias(term,year:year) { return resolved }
    let id = key + "|" + (year ?? "")
    if let saved = previous[id] { return saved }
    if let current = active[id] { return await current.value }
    guard !Task.isCancelled else { return MovieNames(names:[term],year:year) }
    let task = Task { await self.lookup(term,key:key,year:year) }
    active[id] = task
    defer { active[id] = nil }
    let result = await task.value
    if result.entity != nil {
      if previous.count >= 100 { previous.removeAll() }
      previous[id] = result
    }
    return result
  }

  private func lookup(_ term:String,key:String,year:String?) async -> MovieNames {
    let plain = MovieNames(names:[term],year:year)
    guard (2...100).contains(term.count), !Task.isCancelled else { return plain }
    let cyrillic = term.range(of:#"[А-Яа-яЁё]"#,options:.regularExpression) != nil
    let detected = cyrillic ? "ru" : (term.range(of:#"(?i)[ąčęėįšųūž]"#,options:.regularExpression) == nil ? "en" : "lt")
    // "Silo" the series is result #24 on Wikidata; limit 9 never reached it.
    // Try detected language first, then the other two, so LT/EN/RU terms all resolve.
    var candidates = [(String,String?,Bool)]()
    let languages = [detected] + ["lt","en","ru"].filter { $0 != detected }
    for language in languages where candidates.isEmpty && !Task.isCancelled {
    let query = ["action":"wbsearchentities","language":language,"uselang":"en","search":term,"limit":"50"]
    guard let rows = await json(query)?["search"] as? [[String:Any]] else { continue }
    for row in rows {
      guard let entity = row["id"] as? String, let info = row["description"] as? String,
        info.take(#"\b(film|movie|television series|TV series|miniseries|animated series)\b"#) != nil,
        info.take(#"\b(actor|director|character|franchise|soundtrack|video game)\b"#) == nil else { continue }
      let label = (row["match"] as? [String:Any])?["text"] as? String ?? ""
      let date = info.take(#"\b((?:19|20)\d{2})\b"#)
      guard MediaName.key(label) == key || MediaName.key(row["label"] as? String ?? "") == key,
        year == nil || year == date else { continue }
      candidates.append((entity,date,info.lowercased().contains("series")))
    }
    }
    guard candidates.count == 1, let best = candidates.first else { return plain }
    let lookup = ["action":"wbgetentities","ids":best.0,"props":"labels|claims|aliases"]
    guard let entries = await json(lookup)?["entities"] as? [String:[String:Any]],
      let labels = entries[best.0]?["labels"] as? [String:[String:String]] else { return plain }
    var result = plain
    result.lt = labels["lt"]?["value"]
    result.en = labels["en"]?["value"] ?? labels["mul"]?["value"]
    result.ru = labels["ru"]?["value"]
    for name in [result.en,result.lt,result.ru].compactMap({$0}) where !result.keys.contains(MediaName.key(name)) {
      result.names.append(name)
    }
    // Keep distinct labels in every returned language for local matching.
    // Prioritise the provider languages before rarer aliases in network retries.
    var keys = result.keys
    let aliases = entries[best.0]?["aliases"] as? [String:[[String:String]]] ?? [:]
    for code in ["lt","en","ru","mul"] + labels.keys.sorted().filter({ !["lt","en","ru","mul"].contains($0) }) {
      let words = [labels[code]?["value"]].compactMap { $0 } + (aliases[code] ?? []).compactMap { $0["value"] }
      for name in words where (2...160).contains(name.count) {
        let key = MediaName.key(name)
        if !key.isEmpty && keys.insert(key).inserted { result.names.append(name) }
      }
    }
    result.entity = best.0
    result.year = best.1 ?? year
    if Set(candidates.map(\.2)).count == 1 { result.series = best.2 }
    if let claims = entries[best.0]?["claims"] as? [String:Any] {
      result.facts = Publication.extract(claims)
      // No automatic ID for ambiguous titles or remakes without a known year.
      if candidates.count == 1, let series = result.series {
        result.databaseID = Self.identifier(claims,key:series ? "P4983" : "P4947")
        result.artworkID = Self.identifier(claims,key:"P345")
      }
    }
    return result
  }

  nonisolated static func identifier(_ claims:[String:Any],key:String) -> String? {
    guard ["P4983","P4947","P345"].contains(key), let rows = claims[key] as? [[String:Any]] else { return nil }
    let pattern = key == "P345" ? #"^(tt[0-9]{7,10})$"# : #"^([1-9][0-9]{0,11})$"#
    let valid = Set(rows.compactMap { row -> String? in
      guard row["rank"] as? String != "deprecated",
          let snak = row["mainsnak"] as? [String:Any],
          let value = snak["datavalue"] as? [String:Any],
          let text = value["value"] as? String else { return nil }
      return text.take(pattern)
    })
    return valid.count == 1 ? valid.first : nil
  }
}

enum MatchList {
  static func combine(_ batches:[Work], titles:MovieNames, year:String?) -> Shelf {
    let keys = titles.keys
    let partial = Set(([titles.names.first,titles.lt,titles.en,titles.ru].compactMap { $0 }).map(MediaName.key))
    var ranking = [(Work,Int)]()
    for var item in batches {
      if !item.series, let year, let actual = item.displayYear, year != actual { continue }
      let names = item.providerTitles.map(MediaName.key)
      var rank = keys.isDisjoint(with:names) ? 0 : 100
      for key in partial where rank < 100 && !key.isEmpty {
        for name in names {
          if name == key { rank = max(rank,100) }
          else if name.hasPrefix(key) { rank = max(rank,70) }
          else if name.contains(key) { rank = max(rank,52) }
          else if key.split(separator:"-").allSatisfy({ name.contains($0) }) { rank = max(rank,38) }
        }
      }
      guard rank > 0 else { continue }
      if rank == 100 && titles.matches(item) {
        item.lithuanianName = item.lithuanianName ?? titles.lt
        item.searchAliases = Array((item.searchAliases ?? []) + titles.names).reduce(into:[String]()) { if !$0.contains($1) { $0.append($1) } }
        if let series = titles.series, series == item.series, titles.year == item.displayYear {
          item.imdbKey = item.imdbKey ?? titles.artworkID
          item.tmdbKey = item.tmdbKey ?? titles.databaseID
        }
        if let en = titles.en, MediaName.key(en) != MediaName.key(item.showName) {
          item.englishName = item.englishName ?? en
          if item.originalName == nil { item.originalName = en }
        }
        if let ru = titles.ru { item.russianName = item.russianName ?? ru }
        if item.originalName == nil {
          let latin = titles.names.first { alias in
            alias.range(of:#"[a-zA-Z]"#,options:.regularExpression) != nil
          }
          if let latin, MediaName.key(latin) != MediaName.key(item.showName) { item.originalName = latin }
        }
        if item.year == nil { item.year = titles.year }
      }
      if item.listingURL != nil { rank += 9 }
      if item.poster != nil { rank += 4 }
      if item.displayYear != nil { rank += 2 }
      if item.source == nil { rank += 6 }
      ranking.append((item,rank))
    }
    let ordered = ranking.sorted { a,b in
      if a.1 != b.1 { return a.1 > b.1 }
      if a.0.title != b.0.title { return a.0.title < b.0.title }
      return (a.0.source ?? "") < (b.0.source ?? "")
    }.map(\.0)
    return Catalog.mergeSearch(Shelf(items:[],genres:[],more:false),ordered)
  }
}

extension Work {
  func address(at home:URL) -> URL? {
    ([listingURL].compactMap{$0} + (otherListings ?? [])).first {
      $0.host == home.host && $0.scheme == "https" && $0.port == nil && $0.user == nil && $0.password == nil
    }
  }
}

enum ProviderPage {
  static func challenge(_ html:String) -> Bool {
    let start = String(html.prefix(32000))
    return start.take(#"(?i)<title[^>]*>\s*(just a moment|attention required|captcha|quick check|verify (?:that )?you are (?:a )?human|security verification|checking your browser|robot check|подтвердите, что вы не робот)"#) != nil ||
      start.range(of:"/cdn-cgi/challenge-platform/",options:.caseInsensitive) != nil && start.contains("_cf_chl_opt")
  }
}

// Audio language naming: a dub track is often tagged "en" (the original
// language) while its NAME says Lithuanian. The name wins over the tag, and
// an unknown/und tag yields no label at all instead of a guessed language.
enum LanguageLabel {
  static func code(name: String?, tag: String?) -> String? {
    if let name {
      let text = name.lowercased()
      let named: [(String, [String])] = [
        ("lt", ["lietuv", "lithuanian", "litauisch", "литовск"]),
        ("en", ["anglų", "anglu", "english", "английск"]),
        ("ru", ["rusų", "rusu", "russian", "русск"]),
        ("de", ["vokiečių", "german", "deutsch", "немецк"]),
        ("fr", ["prancūzų", "french", "français", "французск"]),
        ("es", ["ispanų", "spanish", "español", "испанск"]),
        ("pl", ["lenkų", "polish", "polski", "польск"]),
        ("uk", ["ukrainiečių", "ukrainian", "украинск"]),
      ]
      for (code, words) in named where words.contains(where: { text.contains($0) }) {
        return code
      }
      let trimmed = text.trimmingCharacters(in: .whitespaces)
      if ["lt", "lit"].contains(trimmed) { return "lt" }
      if ["en", "eng"].contains(trimmed) { return "en" }
      if ["ru", "rus"].contains(trimmed) { return "ru" }
    }
    guard let tag, let raw = tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first
    else { return nil }
    let code = String(raw).lowercased()
    guard !["und", "zxx", "mul", "mis", ""].contains(code) else { return nil }
    return ["lit": "lt", "eng": "en", "rus": "ru", "ger": "de", "deu": "de",
            "fra": "fr", "spa": "es", "pol": "pl", "ukr": "uk"][code] ?? code
  }

  static func label(name: String?, tag: String?, lithuanian: Bool) -> String? {
    guard let code = code(name: name, tag: tag) else { return nil }
    let locale = Locale(identifier: lithuanian ? "lt" : "en")
    guard let text = locale.localizedString(forLanguageCode: code) else { return nil }
    return text.prefix(1).uppercased() + text.dropFirst()
  }
}

extension Work {
  var routeKey: String {
    let names = [englishName,originalName,lithuanianName,russianName,tmdbKey,imdbKey,listingURL?.absoluteString].compactMap { $0 }
    let links = (otherListings ?? []).map { $0.absoluteString }
    return (names + (searchAliases ?? []) + links).joined(separator:"|")
  }
}
