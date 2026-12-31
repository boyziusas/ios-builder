import Foundation

// Push2Play uses opaque slugs. Neither the slug nor the suffix is a TMDB ID.
enum PushCatalog {
  static let home = URL(string:"https://push2play.st")!
  static func origin(_ url:URL) -> Bool {
    guard url.scheme == "https", let host = url.host?.lowercased(), url.user == nil,
          url.password == nil, url.port == nil, url.fragment == nil else { return false }
    return host == home.host || host == "www." + (home.host ?? "")
  }
  static func valid(_ url:URL) -> Bool {
    origin(url) && url.query == nil && url.path.take(#"^/watch/((?:movie|tv)-[a-z0-9-]{2,240})$"#) != nil
  }
  static func searchURL(_ value:String) -> URL? {
    let name = value.trimmingCharacters(in:.whitespacesAndNewlines)
    guard (1...160).contains(name.count) else { return nil }
    var parts = URLComponents(url:home,resolvingAgainstBaseURL:false)!
    parts.path = "/search"
    parts.queryItems = [URLQueryItem(name:"keyword",value:name)]
    return parts.url
  }
  static func watch(_ url:URL, series:Bool, season:Int, episode:Int) -> URL? {
    guard valid(url), series == url.path.hasPrefix("/watch/tv-") else { return nil }
    if !series { return episode == 0 ? url : nil }
    guard (1...999).contains(season), (1...9999).contains(episode) else { return nil }
    return URL(string:url.absoluteString+"?s=\(season)&e=\(episode)")
  }
  static func parse(_ body:String) -> [Work] {
    var seen = Set<String>()
    var items = [Work]()
    for row in body.rows(#"<a\b([^>]*)>(.*?)</a>"#) {
      let text = row[2].inside("title|film-name|bf-title")?.plain ?? row[2].take(#"<h[1-5]\b[^>]*>(.*?)</h[1-5]>"#)?.plain
      guard let url = HTML.link(row[1].attr("href"),at:home),valid(url),
            let label = row[1].attr("title") ?? text ?? row[2].take(#"<img\b[^>]*alt=['"]([^'"]+)"#),
            !label.isEmpty, label.count < 240, seen.insert(url.path).inserted else { continue }
      let tv = url.path.hasPrefix("/watch/tv-")
      let title = TitleSanitizer.clean(label.plain).replacingOccurrences(of:#"(?i)\s*(?:-\s*Season\s+\d+|\((?:19|20)\d{2}\))\s*$"#,
                                                  with:"",options:.regularExpression)
      let year = label.take(#"\(((?:19|20)\d{2})\)"#)
        ?? row[2].inside("year|bf-year")?.plain.take(#"^((?:19|20)\d{2})$"#)
      let id = (tv ? "/serialai/" : "/filmas/")+"push-"+url.lastPathComponent+(tv ? "-1-sezonas":"")
      let poster = ScreenInfo.cover(HTML.poster(row[2],base:home)?.absoluteString,base:home)
      var work = Work(path:id,title:tv ? title+" 1 Sezonas" : title,poster:poster,year:year,originalName:title,
         englishName:title,source:ViewingServer.huraWatch.label,listingURL:url)
      if let tags = row[2].inside("bf-genres") {
        work.genres = tags.plain.components(separatedBy:",").compactMap(Cinemeta.category)
      }
      items.append(work)
    }
    return items
  }
  static func search(_ query:String) async throws -> [Work] {
    guard let url = searchURL(query) else { throw Problem.missing }
    let html = try await page(url,query:true)
    let rows = parse(html)
    guard !rows.isEmpty else { throw Problem.missing }
    return rows
  }
  static func page(_ url:URL,query:Bool) async throws -> String {
    guard origin(url) else { throw Problem.page }
    do {
      let (body,final) = try await Net.text(url,seconds:7)
      guard origin(final), query ? ["/search","/browser"].contains(final.path) : final.path == url.path else { throw Problem.page }
      if ProviderPage.challenge(body) { throw Problem.verification }
      if query ? body.contains("/watch/") : body.contains("wb-ep") || body.contains("og:title") {
        return body
      }
    } catch {
      if [.verification,.blocked].contains(Problem.classify(error)) { throw error }
      try Task.checkCancellation()
    }
    #if canImport(WebKit)
    return try await ScreenPage.push(url,query:query)
    #else
    throw Problem.unavailable
    #endif
  }
  static func options(_ html:String, _ key:String) -> [Int] {
    guard let block = html.take("<select\\b[^>]*\\b"+key+"\\b[^>]*>(.*?)</select>") else { return [] }
    return Set(block.rows(#"<option\b[^>]*value\s*=\s*['"]?(\d{1,4})\b"#)
      .compactMap { Int($0[1]) }.filter { $0 > 0 }).sorted()
  }
  static func record(_ item:Work, at url:URL) async throws -> Record {
    let season = item.seasonNumber ?? 1
    guard let target = watch(url,series:item.series,season:season,episode:item.series ? 1:0) else { throw Problem.missing }
    let html = try await page(target,query:false)
    let numbers = item.series ? options(html,"wb-ep") : [0]
    guard !numbers.isEmpty else { throw Problem.missing }
    let episodes = numbers.compactMap { n -> Episode? in
      guard let link = watch(url,series:item.series,season:season,episode:n) else { return nil }
      return Episode(number:n,pages:[link],origin:url)
    }
    let seasons = options(html,"wb-season").filter { $0 <= 999 }.map { n -> Work in
      var copy = Work(path:"/serialai/push-"+url.lastPathComponent+"-\(n)-sezonas",title:item.showName+" \(n) Sezonas",
        poster:item.poster,year:item.year,originalName:item.originalName,englishName:item.englishName,source:item.source,listingURL:url)
      copy.genres = item.genres
      return copy
    }
    let summary = html.rows(#"<meta\b[^>]*>"#).first { $0[0].attr("property") == "og:description" }?[0].attr("content")?.plain
    return Record(work:item,synopsis:summary ?? item.summary ?? "",cast:[],episodes:episodes,original:item.originalName,seasons:seasons)
  }
}
