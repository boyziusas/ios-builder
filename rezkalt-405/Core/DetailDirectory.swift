import Foundation

struct AirDate: Identifiable, Hashable, Sendable {
  let season: Int
  let episode: Int
  let name: String?
  let date: String
  var id: String { "\(season)/\(episode)" }

  static func list(_ rows:[ScreenMetadata.Row], imdb:String) -> [Self] {
    var seen = Set<String>()
    var result = [Self]()
    for row in rows {
      guard let s = Int(FilmIndex.string(row["season"]) ?? ""), (1...999).contains(s),
            let e = Int(FilmIndex.string(row["episode"] ?? row["number"]) ?? ""), (1...9999).contains(e),
            let raw = (row["airdate"] ?? row["released"] ?? row["airstamp"]) as? String,
            let day = raw.take(#"^(\d{4}-\d{2}-\d{2})"#),
            let display = Premiere.label(day,year:nil,lt:false), display.count > 4 else { continue }
      if let id = row["id"] as? String, id.hasPrefix("tt"), id.contains(":"), id != "\(imdb):\(s):\(e)" { continue }
      guard seen.insert("\(s)/\(e)").inserted else { continue }
      let name = (row["name"] ?? row["title"]) as? String
      result.append(Self(season:s,episode:e,name:name?.plain,date:day))
    }
    return result.sorted { ($0.season,$0.episode) > ($1.season,$1.episode) }
  }
}

enum DetailDirectory {
  static func kinoScore(_ markup:String) -> String? {
    guard let raw = markup.take(#"(?i)\b(?:kinopoisk|кинопоиск)(?:\s|:|<[^>]{1,60}>){1,10}(\d{1,2}(?:[.,]\d{1,3})?)(?![\d.,])"#),
          let score = Double(raw.replacingOccurrences(of:",",with:".")),
          (0.001...10.0).contains(score) else { return nil }
    let decimals = raw.split(whereSeparator:{ $0 == "." || $0 == "," }).last?.count ?? 0
    return String(format:decimals == 3 ? "%.3f" : "%.2f",score)
  }

  // Membership comes from explicit series and franchise relationships. Titles
  // with the same prefix or an actor in common need not be related.
  static func franchise(_ work:Work, imdb:String) async -> [Work] {
    guard imdb.take(#"^(tt\d{7,10})$"#) == imdb else { return [] }
    let query = """
    SELECT DISTINCT ?id WHERE {
      ?seed wdt:P345 "\(imdb)" .
      { ?seed wdt:P179 ?group . ?part wdt:P179 ?group . }
      UNION { ?seed wdt:P8345 ?group . ?part wdt:P8345 ?group . }
      ?part wdt:P345 ?id .
      FILTER(STRSTARTS(?id, "tt") && ?id != "\(imdb)")
    } LIMIT 20
    """
    guard let data = await People.request("https://query.wikidata.org/sparql",["query":query,"format":"json"],timeout:5),
          let result = data["results"] as? [String:Any], let rows = result["bindings"] as? [[String:Any]] else { return [] }
    var seen = Set([imdb])
    let ids = rows.compactMap { ($0["id"] as? [String:String])?["value"] }.filter {
      $0.take(#"^(tt\d{7,10})$"#) == $0 && seen.insert($0).inserted
    }
    var items = [work]
    for start in stride(from:0,to:ids.count,by:4) {
      guard !Task.isCancelled else { return [] }
      await withTaskGroup(of:Work?.self) { tasks in
        for id in ids.dropFirst(start).prefix(4) {
          tasks.addTask {
            guard let row = await People.request(FilmIndex.api+"titles/"+id,[:],timeout:3),
                  let item = FilmIndex.work(row), item.imdbKey == id else { return nil }
            return item
          }
        }
        for await item in tasks { if let item { items.append(item) } }
      }
    }
    return items.sorted { ($0.displayYear ?? "",$0.id) > ($1.displayYear ?? "",$1.id) }
  }
}
