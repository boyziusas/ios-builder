import Foundation

private enum Patterns {
  static let storage: NSCache<NSString, NSRegularExpression> = {
    let cache = NSCache<NSString, NSRegularExpression>()
    cache.countLimit = 180
    return cache
  }()
  static func compiled(_ pattern: String) -> NSRegularExpression? {
    if let regex = storage.object(forKey: pattern as NSString) { return regex }
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
    storage.setObject(regex, forKey: pattern as NSString)
    return regex
  }
}

extension String {
  func rows(_ pattern: String) -> [[String]] {
    guard let regex = Patterns.compiled(pattern) else { return [] }
    return regex.matches(in: self, range: NSRange(startIndex..., in: self)).map { match in
      (0..<match.numberOfRanges).map { i in
        guard let r = Range(match.range(at: i), in: self) else { return "" }
        return String(self[r])
      }
    }
  }

  func take(_ pattern: String) -> String? {
    guard let hit = Patterns.compiled(pattern)?.firstMatch(in: self, range: NSRange(startIndex..., in: self)),
      hit.numberOfRanges > 1, let range = Range(hit.range(at: 1), in: self), !range.isEmpty
    else { return nil }
    return String(self[range])
  }

  func attr(_ name: String) -> String? {
    take(#"(?:^|\s)"# + name + #"\s*=\s*['"]([^'"]+)['"]"#)?.unescaped
  }

  var unescaped: String {
    guard contains("&") else { return self }
    var result = self
    for match in rows(#"&#(x?[0-9a-f]{1,7});"#) {
      let code = match[1].lowercased()
      let hex = code.hasPrefix("x")
      if let value = UInt32(hex ? String(code.dropFirst()) : code, radix: hex ? 16 : 10),
        let scalar = UnicodeScalar(value)
      {
        result = result.replacingOccurrences(of: match[0], with: String(scalar))
      }
    }
    for (entity, value) in [
      ("&nbsp;", " "), ("&quot;", "\""), ("&apos;", "'"), ("&ndash;", "–"), ("&hellip;", "…"),
      ("&lt;", "<"),
      ("&gt;", ">"), ("&amp;", "&"),
    ] {
      result = result.replacingOccurrences(of: entity, with: value)
    }
    return result
  }

  var plain: String {
    (contains("<") ? replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression) : self).unescaped
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  func inside(_ className: String) -> String? {
    take(
      #"<[a-z0-9]+\b[^>]*\bclass=["'][^"']*\b(?:"# + className
        + #")\b[^"']*['"][^>]*>(.*?)</[a-z0-9]+>"#)
  }
}

enum HTML {
  static func link(_ raw: String?, at base: URL) -> URL? {
    guard let raw, !raw.isEmpty,
      let url = URL(
        string: raw.unescaped.replacingOccurrences(of: "\\/", with: "/"), relativeTo: base)?
        .absoluteURL,
      url.scheme == "https", url.host != nil, url.user == nil, url.password == nil
    else { return nil }
    return url
  }

  static let genrePaths = ["/zanrai/", "/zanras/", "/genre/"]

  static func personName(_ value: String) -> String {
    let spaced = value.plain.replacingOccurrences(
      of: #"(?<=[a-zà-ž])is(?=[A-ZÀ-Ž])"#, with: " is ", options: .regularExpression)
    let clean = spaced.replacingOccurrences(
      of: #"\s+(?:(?:is|as)(?=[A-ZÀ-Ž]|\s|:|\()|vaidina\s*:|[-–—]\s+).*"#,
      with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    let words = clean.split(separator: " ")
    if words.count >= 4, words.count.isMultiple(of: 2),
      words.prefix(words.count / 2).elementsEqual(words.suffix(words.count / 2))
    { return words.prefix(words.count / 2).joined(separator: " ") }
    return clean
  }

  static func links(_ text: String, prefixes: [String], base: URL = CatalogRoute.home) -> [Link] {
    var seen = Set<String>()
    var names = [String: Int]()
    var result = [Link]()
    for row in text.rows(#"<a\b([^>]*)>(.*?)</a>"#) {
      guard let url = link(row[1].attr("href"), at: base), url.host == base.host, url.port == base.port,
        prefixes.contains(where: url.path.hasPrefix)
      else { continue }
      let display = row[2].plain
      let fallback = row[1].attr("title") ?? row[2].attr("alt") ?? ""
      var name = display.isEmpty ? fallback : display
      if genrePaths.contains(where: url.path.hasPrefix) {
        guard url.path.split(separator: "/").count == 2, !name.isEmpty, name.count <= 74,
          seen.insert(url.path).inserted else { continue }
        result.append(Link(path: url.path, name: name))
        continue
      }
      let explicit = row[2].take(
        #"<(?:span|div|strong|b)\b[^>]*(?:itemprop=['"]name['"]|class=['"][^'"]*\b(?:name|actor-name)\b[^'"]*['"])[^>]*>(.*?)</(?:span|div|strong|b)>"#
      )?.plain
      if let explicit, !explicit.isEmpty { name = explicit }
      name = personName(name)
      let key = SeasonTitle.key(name)
      guard !key.isEmpty else { continue }
      let photo = poster(row[2], base: base)
      if let index = names[key] {
        if result[index].photo == nil { result[index].photo = photo }
        continue
      }
      guard seen.insert(url.path).inserted else { continue }
      names[key] = result.count
      result.append(Link(path: url.path, name: name, photo: photo))
    }
    return result
  }

  static func upgraded(_ url: URL) -> URL {
    var text = url.absoluteString
    // WordPress resized uploads: name-185x278.jpg -> name.jpg (original).
    text = text.replacingOccurrences(
      of: #"-(\d{2,4})x(\d{2,4})(\.(?:jpe?g|png|webp))(?=\?|$)"#, with: "$3",
      options: .regularExpression)
    if url.host == "image.tmdb.org" {
      text = text.replacingOccurrences(of:#"/t/p/(?:w|h)\d+/"#,with:"/t/p/original/",options:.regularExpression)
    }
    if ["m.media-amazon.com","ia.media-imdb.com"].contains(url.host ?? "") {
      text = text.replacingOccurrences(of:#"\._V1_[^/]*?\.(jpe?g|png|webp)(?=$|\?)"#,with:"._V1_.$1",options:.regularExpression)
    }
    if url.path.contains("/uploads/") {
      text = text.replacingOccurrences(of:"/thumbs/",with:"/").replacingOccurrences(of:"/medium/",with:"/")
    }
    text = text.replacingOccurrences(of:"/images/small/",with:"/images/original/")
    text = text.replacingOccurrences(of: "/poster/medium/", with: "/poster/large/")
    text = text.replacingOccurrences(of: "100x100bb", with: "1200x1200bb")
    text = text.replacingOccurrences(of: "600x600bb", with: "1200x1200bb")
    return URL(string: text) ?? url
  }

  static func poster(_ block: String, base: URL = CatalogRoute.home) -> URL? {
    func candidate(_ raw:String?) -> URL? {
      guard var text = raw?.trimmingCharacters(in:.whitespacesAndNewlines), !text.isEmpty else { return nil }
      if text.lowercased().hasPrefix("http://") { text = "https://" + String(text.dropFirst(7)) }
      guard let url = link(text,at:base) else { return nil }
      let path = url.path.lowercased()
      guard !path.isEmpty, !path.hasSuffix(".gif"), !path.hasSuffix(".svg"),
         !["/flags/","/icons/","placeholder","no-poster","no_image","no-image","lazyload","/blank.","/spacer."].contains(where:{path.contains($0)})
      else { return nil }
      return url
    }
    for tag in block.rows(#"<(?:img|source)\b[^>]+>"#) {
      // Prefer the largest srcset candidate over a thumbnail src.
      for attr in ["data-srcset", "srcset"] {
        guard let set = tag[0].attr(attr) else { continue }
        let candidates = set.split(separator: ",").compactMap { part -> (Int, URL)? in
          let fields = part.split(whereSeparator: \.isWhitespace)
          guard let first = fields.first, let url = candidate(String(first)) else { return nil }
          let width = fields.dropFirst().first.flatMap {
            Int($0.filter(\.isNumber))
          } ?? 0
          return (width, url)
        }
        if let best = candidates.max(by: { $0.0 < $1.0 }) { return best.1 }
      }
      for attr in ["data-src","data-lazy-src","data-original","data-original-src","data-lazy","data-poster","src"] {
        if let url = candidate(tag[0].attr(attr)) { return url }
      }
    }
    if let url = candidate(block.attr("data-poster")) { return url }
    for style in block.rows(#"background(?:-image)?\s*:\s*url\(\s*['"]?([^'")\s]+)"#) {
      if let url = candidate(style[1]) { return url }
    }
    return nil
  }

  static func rating(_ block: String) -> String? {
    let value = block.take(#"\bIMDb(?:\s|:|<[^>]+>){1,12}([0-9]{1,2}(?:[.,]\d{1,2})?)(?![\d.,])"#)
      ?? block.take(#"<(?:div|span)\b[^>]*\bclass=["'][^"']*\bimdb(?:-rating)?\b[^"']*["'][^>]*>\s*(?:<[^>]*>\s*)*([0-9]{1,2}(?:[.,]\d{1,2})?)(?![\d.,])"#)
    return FilmIndex.rating(value)
  }

  static func list(_ html: String, genre: Link? = nil, base: URL = CatalogRoute.home) -> Shelf {
    var result = [Work]()
    var ids = [String: Int]()
    let genres = links(html, prefixes: genrePaths)
    var blocks = html.rows(#"<article\b([^>]*)>(.*?)</article>"#)
    if blocks.isEmpty {
      blocks = html.rows(
        #"<div\b([^>]*class=['"][^'"]*\bresult-item\b[^'"]*['"][^>]*)>(.*?)(?=<div\b[^>]*class=['"][^'"]*\b(?:result-item|pagination)\b|$)"#
      )
    }
    if blocks.isEmpty {
      blocks = html.rows(
        #"<(?:div|li)\b([^>]*class=['"][^'"]*\bitem\s+(?:movies|tvshows)\b[^'"]*['"][^>]*)>(.*?)(?=<(?:div|li)\b[^>]*class=['"][^'"]*\b(?:item\s+(?:movies|tvshows)|pagination)\b|$)"#
      )
    }
    for article in blocks {
      guard Programme.playerTag(article[1]) else { continue }
      let content = article[2]
      let anchors = content.rows(#"<a\b([^>]*)>(.*?)</a>"#)
      guard
        let url = anchors.compactMap({ link($0[1].attr("href"), at: CatalogRoute.home) })
          .first(where: {
            CatalogRoute.allowed($0) && ($0.path.hasPrefix("/filmas/") || $0.path.hasPrefix("/serialai/"))
          })
      else { continue }
      let named = anchors.first { row in
        link(row[1].attr("href"), at: CatalogRoute.home)?.path == url.path && !row[2].plain.isEmpty
      }
      let fallbackName = anchors.first(where: { link($0[1].attr("href"), at: CatalogRoute.home)?.path == url.path })?[1].attr("title")
      let label =
        content.inside("pname") ?? named?[2].components(separatedBy: "<span").first ?? content.take(
          #"<img\b[^>]*\salt=["']([^"']+)"#) ?? fallbackName ?? ""
      let title = label.plain.replacingOccurrences(
        of: #"(?i)\s+online$"#, with: "", options: .regularExpression)
      guard !title.isEmpty else { continue }
      let year =
        content.take(#"<span\b[^>]*>\s*((?:19|20)\d{2})\s*(?:<|$)"#)
        ?? content.take(#"(?:class|id)=["'][^"']*(?:year|date)[^"']*["'][^>]*>\s*((?:19|20)\d{2})"#)
        ?? content.take(#"datetime=["']((?:19|20)\d{2})"#)
        ?? content.take(#"\(((?:19|20)\d{2})\)"#)
        ?? title.take(#"\(((?:19|20)\d{2})\)"#)
      var tags = links(content, prefixes: genrePaths)
      if let genre,
        !tags.contains(where: { $0.path == genre.path || $0.genreKey == genre.genreKey })
      {
        tags.append(genre)
      }
      var item = Work(
        path: url.path, title: title, poster: poster(content, base: base), year: year, score: rating(content),
        genres: tags,
        featured: article[1].contains("featured"))
      item.country = content.inside("country|countries")?.plain
      item.originalName =
        content.inside("original_title|original-title")?.plain
        ?? named?[2].take(#"<span\b[^>]*>\s*/(.*?)</span>"#)?.plain
      item.summary = content.inside("texto|excerpt")?.plain
      item.runtime = Record.minutes(
        from: content.take(#"<span\b[^>]*>\s*(\d{1,4}\s*min\.?)\s*</span>"#))
      if let at = ids[item.id] {
        let old = result[at]
        item.featured = item.featured || old.featured
        item.year = item.year ?? old.year
        item.score = item.score ?? old.score
        item.poster = item.poster ?? old.poster
        item.country = item.country ?? old.country
        item.summary = item.summary ?? old.summary
        item.runtime = item.runtime ?? old.runtime
        item.originalName = item.originalName ?? old.originalName
        if item.genres.isEmpty { item.genres = old.genres }
        result[at] = item
      } else {
        ids[item.id] = result.count
        result.append(item)
      }
    }
    return Shelf(
      items: result, genres: genres,
      more: !result.isEmpty)
  }

  static func episodes(_ html: String, series: Bool, base: URL, season:Int? = nil) -> [Episode] {
    let cleaned = Programme.content(in: html)
    let values = cleaned.rows(#"(?:(?:var|let|const)\s+|\bwindow\.)data\s*=\s*['"]([^'"]+)['"]"#).map { $0[1] }
    let data =
      (values.first(where: { $0.contains("|") && (!series || $0.contains("=")) }) ?? values.first
      ?? "")
      .unescaped.replacingOccurrences(of: "\\/", with: "/")
    let parts = data.split(separator: ";", omittingEmptySubsequences: true)
    var episodes = [Int: [URL]]()
    for part in parts {
      let pair = part.split(separator: "=", maxSplits: 1)
      let number: Int
      let payload: String
      if pair.count == 2, let n = Int(pair[0].trimmingCharacters(in: .whitespacesAndNewlines)),
        series
      {
        guard n > 0 else { continue }
        number = n
        payload = String(pair[1])
      } else {
        guard !series else { continue }
        number = 0
        payload = String(part)
      }
      if let direct = link(payload, at: base), Media.accepts(direct), !payload.contains("|") {
        if Programme.allowed(direct), episodes[number]?.contains(direct) != true { episodes[number, default: []].append(direct) }
        continue
      }
      guard series || payload.contains("|") || payload.contains("/") else { continue }
      if payload.hasPrefix("https://") && !payload.contains("|") {
        if let page = link(payload, at: base), Programme.allowed(page), episodes[number]?.contains(page) != true {
          episodes[number, default: []].append(page)
        }
        continue
      }
      let fields = payload.components(separatedBy: "|")
      for (key, index) in [("n", 1), ("v", 2), ("str", 3), ("d", 0)]
      where fields.indices.contains(index) {
        let value = fields[index]
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token != "0", token != "-", token.count < 1500 else { continue }
        if let direct = link(token, at: base), Media.accepts(direct) {
          if Programme.allowed(direct), episodes[number]?.contains(direct) != true { episodes[number, default: []].append(direct) }
          continue
        }
        if token.hasPrefix("https://") || token.hasPrefix("//") {
          if let page = link(token, at: base), Programme.allowed(page), episodes[number]?.contains(page) != true {
            episodes[number, default: []].append(page)
          }
          continue
        }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = "/p2.php"
        components.queryItems = [URLQueryItem(name: key, value: token)]
        components.fragment = nil
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(
          of: "+", with: "%2B")
        if let url = components.url, !(episodes[number]?.contains(url) ?? false) {
          episodes[number, default: []].append(url)
        }
      }
    }
    if !series {
      if episodes[0] == nil {
        episodes[0] = [base]
      } else if cleaned.take(#"<(video|iframe|source)\b|\bid=['"]((?:fake)?player|dooplay_player_response)['"]"#) != nil,
        episodes[0]?.contains(base) == false {
        episodes[0, default: []].append(base)
      }
    }
    if series {
      let rows = PublishedRoutes.entries(cleaned)
      for row in PublishedRoutes.matches(rows,season:season,episode:nil) {
        guard let address = PublishedRoutes.link(row,at:base) else { continue }
        if episodes[row.number]?.contains(address) != true { episodes[row.number,default:[]].append(address) }
      }
    }
    return episodes.keys.sorted().map {
      Episode(number: $0, pages: episodes[$0] ?? [], origin: base)
    }
  }

  static func detail(_ html: String, work: Work, base: URL) -> Record? {
    let tags = html.rows(#"<meta\b[^>]+>"#).map { $0[0] }
    func meta(_ key: String) -> String? {
      tags.first { ($0.attr("property") ?? $0.attr("name")) == key }?.attr("content")
    }
    let scripts = html.rows(#"<script\b[^>]*application/ld\+json[^>]*>(.*?)</script>"#)
    let schemas: [[String: Any]] = scripts.flatMap { row -> [[String: Any]] in
      guard let dict = try? JSONSerialization.jsonObject(with: Data(row[1].utf8)) as? [String: Any]
      else {
        return []
      }
      return dict["@graph"] as? [[String: Any]] ?? [dict]
    }
    let movie = schemas.first {
      ["Movie", "TVSeries", "TVSeason"].contains($0["@type"] as? String ?? "")
    }
    let snippet =
      html.take(#"<div\b[^>]*class=['"][^'"]*\bwp-content\b[^'"]*['"][^>]*>(.*?)</div>"#)?.plain
      ?? html.take(#"<[^>]*\bitemprop=['"]description['"][^>]*>(.*?)</(?:div|section)>"#)?.plain
      ?? html.inside("wp-content|description|sinopsis")?.plain
      ?? (movie?["description"] as? String)?.plain
      ?? meta("og:description")?.plain ?? ""
    let synopsis = StoryText.best([StoryText.article(html), snippet, (movie?["description"] as? String)?.plain])
    let eps = episodes(html, series: work.series, base: base, season:work.seasonNumber ?? 1)
    let hasRoute = eps.contains { $0.pages.contains { $0 != base || Media.accepts($0) } }
    let inline = !hasRoute && !work.series ? Media.sources(html, from: base) : nil
    let hasPlayer = !hasRoute && !work.series && Programme.content(in: html).take(
      #"\bid\s*=\s*['"](player|dooplay_player_response|fakeplayer)['"]"#) != nil
    let videoMarkup = hasRoute || hasPlayer || inline?.streams.isEmpty == false || inline?.frames.isEmpty == false
    let trailerIDs = TrailerIDs.extract(html)
    guard videoMarkup || movie != nil || html.contains("<h1") && (!synopsis.isEmpty || !trailerIDs.isEmpty)
    else { return nil }
    let trailer =
      (movie?["trailer"] as? [String: Any])?["contentUrl"] as? String
      ?? html.take(#"(?i)(?:data-trailer|trailer(?:URL|_url)?["']?)\s*[:=]\s*['"]([^'"]+)"#)
      ?? html.take(#"<(?:source|video)[^>]*\bsrc=['"]([^'"]*(?:trailer|anons)[^'"]+)['"]"#)
    let preview = link(trailer, at: base).flatMap { Media.accepts($0) ? $0 : nil }
    let art = html.take(
      #"(?:background-image|background)\s*:\s*url\(['"]?([^'")]*?(?:backdrop|/original/|/w1280/)[^'")]+)"#
    )
    var updated = work
    updated.year =
      work.year ?? html.inside("date|year")?.plain.take(#"((?:19|20)\d{2})"#)
      ?? (movie?["datePublished"] as? String).map { String($0.prefix(4)) }
    let detail = html.replacingOccurrences(
      of: #"<article\b[^>]*class=['"][^'"]*\bitem\s+(?:movies|tvshows)\b[\s\S]*?</article>"#,
      with: "", options: .regularExpression)
    let sections = detail.rows(
      #"<(div|span|ul|section|p)\b[^>]*class=['"][^'"]*\b(?:sgeneros|genres|genres-list|zanrai|generos|genre-list)\b[^'"]*['"][^>]*>(.*?)</\1>"#
    )
    let scoped = sections.map { $0[2] }.joined(separator: " ")
    updated.score = rating(detail) ?? work.score
    updated.kinoScore = DetailDirectory.kinoScore(detail) ?? updated.kinoScore
    var genres = links(scoped, prefixes: genrePaths)
    if genres.isEmpty {
      let region =
        detail.take(
          #"<(?:div|section)\b[^>]*class=['"][^'"]*(?:sheader|dtinfo|single-header)[^'"]*['"][^>]*>(.*?)(?:<article|<footer|<aside|<nav|$)"#
        ) ?? ""
      let markup =
        region.isEmpty
        ? detail.replacingOccurrences(
          of: #"(?is)<(header|aside|nav|footer|article|menu)\b.*?</\1>"#, with: "",
          options: .regularExpression) : region
      let candidates = links(markup, prefixes: genrePaths)
      if candidates.count <= 8 { genres = candidates }
    }
    let namesInMetadata =
      (movie?["genre"] as? [String])
      ?? ((movie?["genre"] as? String) ?? "").components(separatedBy: ",")
    for raw in namesInMetadata {
      let name = SeasonTitle.key(raw)
      if let match = Link.catalogGenres.first(where: { SeasonTitle.key($0.name) == name }),
        !genres.contains(where: { $0.id == match.id })
      {
        genres.append(match)
      }
    }
    if !genres.isEmpty { updated.genres = genres }
    let duration =
      Record.minutes(from: movie?["duration"] as? String)
      ?? Record.minutes(from: html.inside("runtime|duration")?.plain) ?? work.runtime
    let countries = movie?["countryOfOrigin"]
    let single = (countries as? [String: Any])?["name"] as? String ?? countries as? String
    let names = (countries as? [[String: Any]])?.compactMap { $0["name"] as? String }
    updated.country =
      names?.joined(separator: ", ") ?? single ?? html.inside("country|countries")?.plain
      ?? work.country
    updated.age =
      (movie?["contentRating"] as? String) ?? html.inside("content-rating|age-rating")?.plain
      ?? html.take(#"(?i)itemprop=["']contentRating["'][^>]*content=["']([^"']{1,15})["']"#)
      ?? html.take(#"(?i)(?:amžiaus cenzas|amžiaus indeksas)\s*:?(?:\s|<[^>]+>)*([NS]-?\d{1,2}|\d{1,2}\+|V\b)"#)
      ?? work.age
    updated.release = (movie?["datePublished"] as? String) ?? updated.year
    updated.originalName =
      html.inside("original_title|original-title")?.plain
      ?? html.take(#"Originalus pavadinimas</b>\s*<span[^>]*>(.*?)</span>"#)?.plain
      ?? (movie?["alternateName"] as? String)
      ?? work.originalName
    let directors = links(html, prefixes: ["/rezisieriai/", "/rezisierius/", "/director/"], base: base)
    let cast = links(
      html, prefixes: ["/aktoriai/", "/aktorius/", "/cast/", "/actor/", "/vaidina/", "/aktore/"], base: base)
    let alternatives = work.series ? seasonLinks(html, for: work) : []
    updated.runtime = duration
    if !synopsis.isEmpty { updated.summary = synopsis }
    return Record(
      work: updated, background: link(art ?? meta("og:image"), at: base).map(upgraded),
      synopsis: synopsis.isEmpty ? (work.summary ?? "") : synopsis,
      cast: cast, episodes: eps, trailer: preview, original: updated.originalName,
      minutes: duration, directors: directors, seasons: alternatives, metadataOnly: !videoMarkup,
      youtubeIDs: TrailerIDs.extract((trailer ?? "") + " " + detail),
      imdbID: detail.take(#"imdb\.com/title/(tt[0-9]{7,10})\b"#))
  }

  static func seasonLinks(_ html: String, for work: Work) -> [Work] {
    let slug = SeasonTitle.parse(work.path, path: true).title
      .replacingOccurrences(of: #"-online(?:-\d+)?/?$"#, with: "", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    var seen = Set([work.path])
    return html.rows(#"<(?:a|option)\b([^>]+)>(.*?)</(?:a|option)>"#).compactMap { row -> Work? in
      guard let url = link(row[1].attr("href") ?? row[1].attr("value"), at: CatalogRoute.home),
        CatalogRoute.allowed(url), url.path.hasPrefix("/serialai/"), seen.insert(url.path).inserted
      else { return nil }
      let parsed = SeasonTitle.parse(url.path, path: true)
      let label = row[2].plain
      var candidate = Work(path: url.path, title: label, poster: poster(row[2]))
      if parsed.title.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == slug,
        let n = parsed.number
      {
        candidate.title = "\(work.showName) \(n) Sezonas"
      }
      guard candidate.seasonNumber != nil, candidate.cardID == work.cardID else { return nil }
      return candidate
    }
  }
}
