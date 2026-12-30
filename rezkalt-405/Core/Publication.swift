import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct Publication: Sendable, Codable {
  var age: String?
  var minutes: Int?

  static func match(_ data: Data, work: Work, market: String) -> Self? {
    guard !work.series, let year = work.displayYear,
      let json = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
      let rows = json["results"] as? [[String:Any]] else { return nil }
    let names = Set([work.originalName,work.showName].compactMap { $0 }.map(SeasonTitle.key))
    let matched = rows.filter { row in
      guard let title = row["trackName"] as? String, let date = row["releaseDate"] as? String,
            date.prefix(4) == year, names.contains(SeasonTitle.key(title)),
            row["kind"] as? String == "feature-movie" else { return false }
      return true
    }
    guard matched.count == 1, let row = matched.first else { return nil }
    var result = Self()
    if let rating = row["contentAdvisoryRating"] as? String,
       !["","NR","UNRATED","NOT RATED"].contains(rating.uppercased()), rating.count < 16 {
      result.age = market.uppercased() + " · " + rating
    }
    if let ms = row["trackTimeMillis"] as? Int, (60000...86400000).contains(ms) {
      result.minutes = Int((Double(ms)/60000).rounded())
    }
    return result
  }
}

actor PublicationIndex {
  static let shared = PublicationIndex()
  private var cache = [String:(Date,Publication)]()
  func lookup(_ work: Work) async -> Publication {
    guard !work.path.hasPrefix("local/"),
      Publication.rating(work.age) == nil || work.runtime == nil else { return Publication() }
    let name = work.originalName ?? work.showName
    let id = work.id + "|" + name + "|" + (work.displayYear ?? "")
    if let (expiry, value) = cache[id], expiry > Date() { return value }
    var result = Publication.saved(work)
    if result.age != nil && result.minutes != nil { return result }
    async let wiki = Publication.wiki(work)
    async let metadata = Publication.supplemental(work)
    for market in ["lt","us"] where !work.series && work.displayYear != nil {
      if Task.isCancelled { return result }
      var parts = URLComponents(string:"https://itunes.apple.com/search")!
      parts.queryItems = [URLQueryItem(name:"term",value:name), URLQueryItem(name:"country",value:market),
        URLQueryItem(name:"entity",value:"movie"), URLQueryItem(name:"limit",value:"12")]
      guard let url = parts.url,
        let (data, response) = try? await URLSession.shared.data(for: URLRequest(url:url,timeoutInterval:3)),
        (response as? HTTPURLResponse)?.statusCode == 200,
        let match = Publication.match(data,work:work,market:market) else { continue }
      result.age = result.age ?? match.age
      result.minutes = result.minutes ?? match.minutes
      if result.age != nil && result.minutes != nil { break }
    }
    if result.age == nil || result.minutes == nil {
      let additional = await metadata
      result.age = result.age ?? additional.age
      result.minutes = result.minutes ?? additional.minutes
    }
    if result.age == nil || result.minutes == nil {
      let additional = await wiki
      result.age = result.age ?? additional.age
      result.minutes = result.minutes ?? additional.minutes
    }
    if !Task.isCancelled {
      result.save(work)
      if cache.count > 250 { cache.removeAll() }
      cache[id] = (Date().addingTimeInterval(result.age == nil ? 600 : 86400),result)
    }
    return result
  }
}

extension Publication {
  static func certificate(_ raw:String?) -> String? {
    guard let valid = rating(raw) else { return nil }
    let code = valid.uppercased()
    if code.take(#"^(G|PG|PG-13|R|NC-17|TV-(?:G|Y|Y7|Y7-FV|PG|14|MA))$"#) != nil { return "US · " + code }
    if code.take(#"^(V|N-7|N-13|N-16|S)$"#) != nil { return "LT · " + code }
    return valid
  }
  static func preferred(_ values:[String?]) -> String? {
    let labels = values.compactMap(certificate)
    return labels.first(where:{ $0.hasPrefix("LT · ") }) ?? labels.first
  }
  static func rating(_ raw:String?) -> String? {
    guard let value = raw?.trimmingCharacters(in:.whitespacesAndNewlines), !value.isEmpty,
      value.count < 22, !["—","-","–","NR","N/A","UNRATED","NOT RATED","UNKNOWN","NULL","NENURODYTA","NENURODYTAS","NĖRA DUOMENŲ","NOT AVAILABLE"].contains(value.uppercased()) else { return nil }
    return value
  }

  static func supplemental(_ work:Work) async -> Publication {
    let kind = work.series ? "series" : "movie"
    let name = work.originalName ?? work.showName
    let type = work.series ? "TVSeries" : "Movie"
    var parts = URLComponents(string:"https://v3-cinemeta.strem.io")!
    parts.path = "/catalog/" + kind + "/top/search=" + name.replacingOccurrences(of:"/",with:" ") + ".json"
    func data(_ url:URL) async -> [String:Any]? {
      guard !Task.isCancelled,
        let (bytes,reply) = try? await URLSession.shared.data(for:URLRequest(url:url,timeoutInterval:3)),
        (reply as? HTTPURLResponse)?.statusCode == 200 else { return nil }
      return try? JSONSerialization.jsonObject(with:bytes) as? [String:Any]
    }
    let id:String
    if let known = ScreenMetadata.explicitID(work) { id = known }
    else {
      guard let url = parts.url, let rows = await data(url)?["metas"] as? [[String:Any]] else { return Publication() }
      let names = Set(Visi.titles(work).map(MediaName.key))
      let valid = rows.filter { row in
        row["type"] as? String == kind && names.contains(MediaName.key(row["name"] as? String ?? ""))
          && (work.displayYear == nil || (row["releaseInfo"] as? String)?.prefix(4) == work.displayYear?.prefix(4))
      }
      guard valid.count == 1, let linked = valid.first?["id"] as? String, linked.take(#"^(tt\d{7,10})$"#) != nil else { return Publication() }
      id = linked
    }
    let endpoint = URL(string:"https://v3-cinemeta.strem.io/meta/" + kind + "/" + id + ".json")!
    let meta = await data(endpoint)?["meta"] as? [String:Any]
    var facts = Publication(age:rating(FilmIndex.string(meta?["certification"] ?? meta?["contentRating"])),minutes:Record.minutes(from:FilmIndex.string(meta?["runtime"])))
    if let page = URL(string:"https://www.imdb.com/title/" + id + "/"),
       let (html,final) = try? await Net.text(page,seconds:3), final.host == page.host, final.path == page.path {
      for block in html.rows(#"<script[^>]*type=['"]application/ld\+json['"][^>]*>(.*?)</script>"#) {
        guard let item = try? JSONSerialization.jsonObject(with:Data(block[1].utf8)) as? [String:Any],
              item["@type"] as? String == type else { continue }
        facts.minutes = facts.minutes ?? Record.minutes(from:item["duration"] as? String)
        if let age = rating(item["contentRating"] as? String),
          age.take(#"^(G|PG|PG-13|R|NC-17|TV-(?:G|Y|Y7|PG|14|MA))$"#) != nil { facts.age = "US · " + age }
      }
    }
    return facts
  }
}

extension Publication {
  static func extract(_ claims:[String:Any]) -> Publication {
    func values(_ key:String) -> [[String:Any]] {
      let rows = (claims[key] as? [[String:Any]] ?? []).filter { $0["rank"] as? String != "deprecated" }
      let top = rows.filter { $0["rank"] as? String == "preferred" }
      return (top.isEmpty ? rows : top).compactMap { row in
        let snak = row["mainsnak"] as? [String:Any]
        let payload = snak?["datavalue"] as? [String:Any]
        return payload?["value"] as? [String:Any]
      }
    }
    let markets:[(String,String,[String:String])] = [
      ("P1981","DE",["Q20644794":"0+","Q20644795":"6+","Q20644796":"12+","Q20644797":"16+","Q20644798":"18+"]),
      ("P2629","UK",["Q23301853":"U","Q23301854":"PG","Q23301855":"12A","Q23301856":"12","Q4550895":"15","Q4557532":"18"]),
      ("P1657","US",["Q18665330":"G","Q18665334":"PG","Q18665339":"PG-13","Q18665344":"R","Q18665349":"NC-17"])
    ]
    var result = Publication()
    for (property,market,labels) in markets {
      let ratings = Set(values(property).compactMap { labels[$0["id"] as? String ?? ""] })
      if ratings.count == 1, let rating = ratings.first { result.age = market + " · " + rating; break }
    }
    let times = Set(values("P2047").compactMap { value -> Int? in
      guard let unit = value["unit"] as? String, let raw = value["amount"] as? String,
            let amount = Double(raw), amount.isFinite else { return nil }
      let time:Double
      if unit.hasSuffix("/Q7727") { time = amount }
      else if unit.hasSuffix("/Q11574") { time = amount/60 }
      else if unit.hasSuffix("/Q25235") { time = amount*60 }
      else { return nil }
      return (1...1440).contains(time) ? Int(time.rounded()) : nil
    })
    if times.count == 1 { result.minutes = times.first }
    return result
  }

  static func wiki(_ work:Work) async -> Publication {
    let labels = await TitleLookup.shared.names(work.originalName ?? work.showName,year:work.displayYear)
    if labels.series == work.series, let cached = labels.facts { return cached }
    guard let entity = labels.entity, labels.series == work.series,
        let data = await People.request("https://www.wikidata.org/w/api.php",
          ["action":"wbgetentities","ids":entity,"props":"claims","format":"json"]),
        let entities = data["entities"] as? [String:[String:Any]],
        let claims = entities[entity]?["claims"] as? [String:Any] else { return Publication() }
    return extract(claims)
  }

  static func diskKey(_ work:Work) -> String {
    "publication.3." + work.id + "|" + (work.displayYear ?? "") + "|" + MediaName.key(work.showName)
  }
  static func saved(_ work:Work) -> Publication {
    guard let data = UserDefaults.standard.data(forKey:diskKey(work)),
      let record = try? JSONDecoder().decode(CacheBox<Publication>.self,from:data),
      record.fresh(30*86400) else { return Publication() }
    return record.value
  }
  func save(_ work:Work) {
    guard age != nil || minutes != nil, let bytes = try? JSONEncoder().encode(CacheBox(saved:Date(),value:self)) else { return }
    UserDefaults.standard.set(bytes,forKey:Self.diskKey(work))
  }
}
