import Foundation

// Enrichment is separate from looking up a movie. Never make playback wait
// for photos. Only promote a unique, exact full name to a provider ID.
enum CastDirectory {
  static func person(_ link:Link) async -> Link {
    if link.photo != nil && !link.path.hasPrefix("person-name/") { return link }
    let names = await PeopleCache.shared.list(link.name)
    let matches = names.filter { candidate in
      if link.path.hasPrefix("person/nm") { return candidate.path == link.path }
      return MediaName.key(candidate.name) == MediaName.key(link.name)
    }
    guard matches.count == 1, let match = matches.first else { return link }
    return Link(path:link.path.hasPrefix("person-name/") ? match.path : link.path,
                name:link.name,photo:link.photo ?? match.photo)
  }

  static func resolve(_ cast:[Link]) async -> [Link] {
    var result = cast
    await withTaskGroup(of:(Int,Link).self) { group in
      for (i,p) in cast.prefix(5).enumerated() {
        group.addTask { (i,await person(p)) }
      }
      for await (i,p) in group { result[i] = p }
    }
    return result
  }

  // A movie-only search by actor is useful when primary filmography APIs
  // are offline. Use the store's actor attribute, never a generic text match.
  static func movieCredits(_ name:String) async -> Shelf? {
    guard !Task.isCancelled, name.count <= 100, name.split(separator:" ").count > 1,
      let result = await People.request("https://itunes.apple.com/search",
        ["term":name,"media":"movie","entity":"movie","attribute":"actorTerm",
         "country":"us","limit":"150"],timeout:5),
      let rows = result["results"] as? [FilmIndex.Row] else { return nil }
    var seen = Set<Int>()
    let items = rows.compactMap { row -> Work? in
      guard row["kind"] as? String == "feature-movie",let id = row["trackId"] as? Int,
        let title = row["trackName"] as? String,!title.isEmpty,seen.insert(id).inserted else { return nil }
      var item = Work(path:"/filmas/store-"+String(id),title:title,
        poster:(row["artworkUrl100"] as? String).flatMap { URL(string:$0.replacingOccurrences(of:"100x100bb",with:"1200x1200bb")) },
        year:(row["releaseDate"] as? String)?.take(#"^(\d{4})"#))
      item.englishName = title
      item.runtime = (row["trackTimeMillis"] as? Int).flatMap { $0 >= 60000 ? $0/60000 : nil }
      item.summary = row["longDescription"] as? String
      item.genres = [row["primaryGenreName"] as? String].compactMap { $0 }.compactMap(Cinemeta.category)
      item.source = "Apple"
      return item
    }
    return items.isEmpty ? nil : Shelf(items:items,genres:[],more:false)
  }

  // A public title page may still publish an aggregate rating and named
  // credits when the supplementary data service is missing a title.
  static func structured(_ html:String, id:String,series:Bool) -> FilmIndex.Detail? {
    guard id.take(#"^(tt\d{7,10})$"#) != nil else { return nil }
    for block in html.rows(#"<script\b[^>]*type=['"]application/ld\+json['"][^>]*>(.*?)</script>"#) {
      guard let data = block[1].data(using:.utf8),
        let row = try? JSONSerialization.jsonObject(with:data) as? FilmIndex.Row,
        let type = row["@type"] as? String, (series ? ["TVSeries","TVMiniSeries"] : ["Movie","TVMovie"]).contains(type),
        let raw = row["url"] as? String, let url = URL(string:raw,relativeTo:URL(string:"https://www.imdb.com")),
        ["www.imdb.com","imdb.com"].contains(url.host ?? ""),url.path.split(separator:"/").map(String.init) == ["title",id] else { continue }
      var result = FilmIndex.Detail(imdb:id)
      result.age = Publication.certificate(row["contentRating"] as? String)
      let rating = row["aggregateRating"] as? FilmIndex.Row
      result.score = FilmIndex.rating(rating?["ratingValue"])
      result.votes = FilmIndex.string(rating?["ratingCount"]).flatMap { Int($0) }
      func people(_ raw:Any?) -> [Link] {
        let entries = raw as? [FilmIndex.Row] ?? (raw as? FilmIndex.Row).map { [$0] } ?? []
        return entries.compactMap {
          guard let name = $0["name"] as? String, !name.isEmpty, let path = $0["url"] as? String,
                let ref = path.take(#"/name/(nm\d{7,10})\b"#) else { return nil }
          return Link(path:"person/"+ref,name:name.plain)
        }
      }
      result.cast = people(row["actor"])
      result.directors = people(row["director"])
      return result
    }
    return nil
  }

  static func title(_ id:String,series:Bool) async -> FilmIndex.Detail? {
    guard id.take(#"^(tt\d{7,10})$"#) != nil,
          let url = URL(string:"https://www.imdb.com/title/"+id+"/"),
          let (body,final) = try? await Net.text(url,seconds:4),
          final.scheme == "https", final.host == url.host, final.path == url.path else { return nil }
    return structured(body,id:id,series:series)
  }
}
