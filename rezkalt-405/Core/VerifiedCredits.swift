import Foundation

// Join credits, certificates and scores by an exact title identifier.
// Never transfer a score from one rating service to another.
enum VerifiedCredits {
  typealias Row = FilmIndex.Row
  struct Kinopoisk: Sendable {
    var score:String?
    var age:String?
  }
  struct Linked: Sendable {
    var kinopoisk:String?
    var cast:[Link] = []
  }
  static func linked(_ id:String) async -> Linked {
    guard id.take(#"^(tt\d{7,10})$"#) == id else { return Linked() }
    let query = """
    SELECT DISTINCT ?film ?kp ?person ?personLabel ?nm WHERE {
      ?film wdt:P345 "\(id)" .
      OPTIONAL { ?film wdt:P2603 ?kp . }
      OPTIONAL { ?film wdt:P161 ?person . OPTIONAL { ?person wdt:P345 ?nm . } }
      SERVICE wikibase:label { bd:serviceParam wikibase:language "en,lt" . }
    }
    """
    guard let data = await People.request("https://query.wikidata.org/sparql",
            ["query":query,"format":"json"],timeout:5),
          let result = data["results"] as? Row, let rows = result["bindings"] as? [Row] else { return Linked() }
    return links(rows)
  }

  static func links(_ rows:[Row]) -> Linked {
    func value(_ row:Row,_ name:String) -> String? { (row[name] as? Row)?["value"] as? String }
    let ids = Set(rows.compactMap { value($0,"film") })
    guard ids.count == 1 else { return Linked() }
    let kp = Set(rows.compactMap { value($0,"kp")?.take(#"^([1-9]\d{0,9})$"#) })
    let members = rows.compactMap { row -> Link? in
      guard let name = value(row,"personLabel"), !name.isEmpty, name.take(#"^(Q\d+)$"#) == nil else { return nil }
      let id = value(row,"nm")?.take(#"^(nm\d{7,10})$"#)
      return Link(path:id.map { "person/"+$0 } ?? "person-name/"+name,name:name)
    }
    return Linked(kinopoisk:kp.count == 1 ? kp.first : nil,cast:FilmIndex.merge(members,[]))
  }

  static func kpURL(_ url:URL,id:String,series:Bool) -> Bool {
    guard url.scheme == "https", ["kinopoisk.ru","www.kinopoisk.ru"].contains(url.host ?? ""),
          url.user == nil, url.password == nil, url.port == nil,
          id.take(#"^([1-9]\d{0,9})$"#) == id else { return false }
    return url.path.split(separator:"/").map(String.init) == [series ? "series" : "film",id]
  }
  static func kino(_ html:String,url:URL,id:String,series:Bool) -> Kinopoisk? {
    guard kpURL(url,id:id,series:series), !ProviderPage.challenge(html) else { return nil }
    for block in html.rows(#"<script\b[^>]*type=['"]application/ld\+json['"][^>]*>(.*?)</script>"#) {
      guard let json = try? JSONSerialization.jsonObject(with:Data(block[1].utf8)) else { continue }
      let base = json as? Row
      let entries = (base?["@graph"] as? [Row]) ?? (json as? [Row]) ?? (base.map { [$0] } ?? [])
      for row in entries {
        guard let type = row["@type"] as? String,
              (series ? ["TVSeries","TVMiniSeries"] : ["Movie","TVMovie"]).contains(type) else { continue }
        if let link = (row["url"] ?? row["@id"]) as? String {
          guard let target = URL(string:link,relativeTo:url)?.absoluteURL, kpURL(target,id:id,series:series) else { continue }
        } else if entries.count != 1 { continue }
        var result = Kinopoisk()
        if let rating = row["aggregateRating"] as? Row,
           (FilmIndex.string(rating["bestRating"]).flatMap { Double($0) } ?? 10) == 10,
           let raw = FilmIndex.string(rating["ratingValue"]) {
          result.score = DetailDirectory.kinoScore("KinoPoisk: " + raw)
        }
        if let age = (row["contentRating"] as? String)?.take(#"^((?:0|6|12|16|18)\+)$"#) {
          result.age = "RU · " + age
        }
        if result.score != nil || result.age != nil { return result }
      }
    }
    return nil
  }
  static func kino(_ id:String,series:Bool) async -> Kinopoisk? {
    let path = (series ? "series/" : "film/") + id + "/"
    guard let url = URL(string:"https://www.kinopoisk.ru/" + path), kpURL(url,id:id,series:series),
          let (html,final) = try? await Net.text(url,seconds:4) else { return nil }
    return kino(html,url:final,id:id,series:series)
  }

  static func tvCast(_ id:String) async -> [Link] {
    guard id.take(#"^(tt\d{7,10})$"#) == id,
          let show = await People.request("https://api.tvmaze.com/lookup/shows",["imdb":id],timeout:3),
          (show["externals"] as? Row)?["imdb"] as? String == id, let n = show["id"] as? Int,
          let page = await People.request("https://api.tvmaze.com/shows/"+String(n),["embed":"cast"],timeout:4),
          page["id"] as? Int == n, (page["externals"] as? Row)?["imdb"] as? String == id,
          let body = page["_embedded"] as? Row, let rows = body["cast"] as? [Row] else { return [] }
    return rows.compactMap { row -> Link? in
      guard let person = row["person"] as? Row, let name = person["name"] as? String, !name.isEmpty else { return nil }
      let image = person["image"] as? Row
      let url = ScreenMetadata.safePoster((image?["original"] ?? image?["medium"]) as? String)
      return Link(path:"person-name/"+name,name:name,photo:url)
    }
  }

  static func actors(_ rows:[Row]) -> [Link] {
    FilmIndex.people(rows.filter { row in
      let category = (row["category"] as? String ?? "").lowercased()
      return ["actor","actress","cast","voice_actor","voice_actress"].contains(category)
    })
  }
  struct Page: Sendable {
    let cast:[Link]
    let next:String?
  }
  static func page(id:String,token:String?) async -> Page? {
    guard !Task.isCancelled,id.take(#"^(tt\d{7,10})$"#) == id else { return nil }
    var params = ["pageSize":"50"]
    params["pageToken"] = token
    guard let data = await People.request(FilmIndex.api+"titles/"+id+"/credits",params,timeout:5),
          let rows = data["credits"] as? [Row],
          (data["titleId"] as? String ?? id) == id else { return nil }
    let next = data["nextPageToken"] as? String
    return Page(cast:actors(rows),next:next?.isEmpty == false ? next : nil)
  }
}
