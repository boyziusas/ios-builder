import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum TrailerIDs {
  static func valid(_ value: String) -> Bool {
    value.utf8.count == 11 && value.utf8.allSatisfy {
      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
    }
  }

  static func extract(_ source: String, thumbnail: Bool = false) -> [String] {
    let bare = source.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n[]\"'"))
    if valid(bare) { return [bare] }
    let html = source.unescaped.replacingOccurrences(of: "\\/", with: "/")
      .replacingOccurrences(of: "\\u0026", with: "&")
    let patterns = [
      #"(?:\b(?:www\.|m\.)?youtube(?:-nocookie)?\.com/(?:embed/|v/|shorts/|watch\?(?:[^"'\s<>]*?&)?v=)|\byoutu\.be/)([A-Za-z0-9_-]{11})(?![A-Za-z0-9_-])"#,
      #"(?:\byt\s*=|data-(?:youtube(?:-id)?|video-id|trailer)|["'](?:youtubeId|youtube_id|ytid|trailer)["'])\s*[:=]\s*['"]([A-Za-z0-9_-]{11})['"]"#,
    ]
    var seen = Set<String>()
    let values = patterns.flatMap { html.rows($0).map { $0[1] } }
      .filter { valid($0) && seen.insert($0).inserted }
    if values.isEmpty, thumbnail,
       let id = html.take(#"ytimg\.com/vi(?:_webp)?/([A-Za-z0-9_-]{11})/"#), valid(id) {
      return [id]
    }
    return Array(values.prefix(5))
  }
}

struct Extras: Sendable {
  let summary: String?
  let page: URL
  let pages: [URL]
  let ids: [String]
  let original: String?
  let imdb: String?
}

enum Visi {
  static let home = URL(string: "https://www.visifilmai.lt")!
  static func allows(_ url: URL) -> Bool {
    url.scheme == "https" && url.user == nil && url.password == nil &&
      (url.port == nil || url.port == 443) &&
      ["visifilmai.lt", "www.visifilmai.lt"].contains(url.host?.lowercased() ?? "")
  }
  static func path(_ work: Work) -> String { work.series ? "/serialas/" : "/filmas/" }
  static func titles(_ work: Work) -> [String] {
    var seen = Set<String>()
    return (work.titleVariants + [work.showName, work.originalName].compactMap { $0 }).compactMap { value -> String? in
      let name = SeasonTitle.parse(value).title
      let slug = SeasonTitle.key(name)
      return !slug.isEmpty && seen.insert(slug).inserted ? name : nil
    }
  }
  static func year(_ work: Work) -> String? { work.displayYear }
  static func candidates(_ html: String, work: Work) -> [URL] {
    let slugs = titles(work).map(SeasonTitle.key)
    let year = year(work)
    let prefixes = work.series ? ["/serialas/", "/serialai/"] : ["/filmas/", "/filmai/"]
    var seen = Set<String>()
    let matches = html.rows(#"<a\b([^>]*)>(.*?)</a>"#).compactMap { row -> URL? in
      guard let url = HTML.link(row[1].attr("href"), at: home), allows(url),
        prefixes.contains(where: url.path.hasPrefix), url.path.split(separator: "/").count == 2
      else { return nil }
      let slug = url.lastPathComponent
      let date = slug.take(#"-((?:19|20)\d{2})$"#) ?? row[2].plain.take(#"\(((?:19|20)\d{2})\)"#)
      let base = date != nil && slug.hasSuffix("-" + date!) ? String(slug.dropLast(5)) : slug
      let label = row[2].plain
      let labelName = label.take(#"^(.+?)\s*\((?:19|20)\d{2}"#) ?? label
      guard year == nil || year == date,
        slugs.contains(base) || slugs.contains(SeasonTitle.key(labelName)),
        seen.insert(slug).inserted else { return nil }
      return url
    }
    return year == nil && matches.count != 1 ? [] : matches
  }

  static func parse(_ html: String, at url: URL, work: Work) -> Extras? {
    let prefixes = work.series ? ["/serialas/", "/serialai/"] : ["/filmas/", "/filmai/"]
    guard allows(url), prefixes.contains(where: url.path.hasPrefix),
      url.path.split(separator: "/").count == 2,
      let header = html.take(#"<h1\b[^>]*>(.*?)</h1>"#)?.plain,
      let date = header.take(#"\(((?:19|20)\d{2})"#) ?? url.lastPathComponent.take(#"-((?:19|20)\d{2})$"#),
      year(work) == nil || year(work) == date else { return nil }
    let name = header.take(#"^(.+?)\s*\((?:19|20)\d{2}"#) ?? header
    let subtitle = html.take(#"</h1>\s*((?:(?!<h[12]\b).){1,450}?)\s*(?:•|&bull;|&#8226;)"#)?.plain
    let original = subtitle.flatMap { $0.isEmpty || $0.count > 115 ? nil : $0 }
    let names = Set(titles(work).map(SeasonTitle.key))
    guard names.contains(SeasonTitle.key(name)) || names.contains(SeasonTitle.key(original ?? "")) else { return nil }
    let block = html.take(#"<h[23]\b[^>]*>\s*(?:<[^>]+>\s*)*(?:Apie\s+(?:filmą|serialą)|Aprašymas|Sinopsis)\s*(?:</[^>]+>\s*)*?</h[23]>(.*?)(?=<h[1-4]\b|</section>|</article>|<footer|$)"#) ?? ""
    let stripped = block.replacingOccurrences(of: #"(?is)<(script|style|button|aside|nav)\b.*?</\1>"#, with: "", options: .regularExpression)
    let paragraphs = stripped.rows(#"<p\b[^>]*>(.*?)</p>"#).map { $0[1].plain }.filter { !$0.isEmpty }
    var text = paragraphs.isEmpty ? stripped.plain : paragraphs.joined(separator: "\n\n")
    if text.count < 24 {
      let tags = html.rows(#"<meta\b[^>]*>"#).map { $0[0] }
      text = tags.first { $0.attr("property") == "og:description" }?.attr("content")?.plain ?? ""
    }
    if text.count < 24 {
      let raw = html.take(#"<(?:div|p)\b[^>]*itemprop=['"]description['"][^>]*>(.*?)</(?:div|p)>"#)
      text = raw?.plain ?? html.rows(#"<meta\b[^>]*>"#).first { $0[0].attr("name") == "description" }?[0].attr("content")?.plain ?? ""
    }
    let slug = url.lastPathComponent
    var seen = Set<String>()
    let videos = html.rows(#"<a\b[^>]*>"#).compactMap { row -> URL? in
      guard let video = HTML.link(row[0].attr("href"), at: url), allows(video),
        video.path.hasPrefix("/video/" + slug + "-"), video.path.split(separator: "/").count == 2,
        video.lastPathComponent.range(of: #"(anons|treiler|trailer|teaser|tyzer)"#, options: .regularExpression) != nil,
        seen.insert(video.path).inserted else { return nil }
      return video
    }
    let main = html.take(#"<h1\b[^>]*>(.*?)(?=<h[23]\b[^>]*>[^<]*(?:Panaš|Kiti filmai|Rekomend)|<footer|$)"#) ?? block
    let ids = TrailerIDs.extract(main)
    return Extras(summary: text.count >= 24 ? text : nil, page: url,
      pages: Array(videos.prefix(3)), ids: ids, original: original,
      imdb: main.take(#"imdb\.com/title/(tt[0-9]{7,10})\b"#))
  }

  static func video(_ html: String, at url: URL, expected: URL) -> [String] {
    guard allows(url), url.path == expected.path, url.path.hasPrefix("/video/") else { return [] }
    let content = html.components(separatedBy: "<footer").first ?? html
    let limited = content.take(#"^(.*?)(?=<h[2-4]\b|<aside\b|<a\b[^>]*href=['"][^'"]*/video/[^'"]+['"][^>]*>\s*<img)"#)
    return TrailerIDs.extract(limited ?? content, thumbnail: true)
  }
}

enum TrailerSearch {
  static func ids(_ html: String, work: Work, original: String?) -> [String] {
    let names = [work.originalName, original, work.showName].compactMap { $0 }
      .map { SeasonTitle.key(SeasonTitle.parse($0).title) }
    let year = Visi.year(work)
    var seen = Set<String>()
    var exact = [String]()
    var loose = [String]()
    for row in html.rows(#"\\?"videoId\\?":\\?"([A-Za-z0-9_-]{11})\\?".{0,900}?\\?"title\\?":\{(?:\\?"runs\\?":\[\{\\?"text\\?":\\?"([^\\"]+)\\?"|\\?"simpleText\\?":\\?"([^\\"]+)\\?")"#) {
      let id = row[1]
      guard TrailerIDs.valid(id), seen.insert(id).inserted else { continue }
      let title = (row[2].isEmpty ? row[3] : row[2]).unescaped
      let key = SeasonTitle.key(title)
      let trailer = key.contains("trailer") || key.contains("treiler") || key.contains("anons")
        || key.contains("teaser") || key.contains("preview") || key.contains("promo")
      let named = names.contains { !$0.isEmpty && key.contains($0) }
      let titleWords = key.split(separator: "-").map { String($0) }
      let fuzzy = names.contains { name in
        let words = name.split(separator: "-").map { String($0) }
        let stem = words.contains { word in
          word.count >= 4 && titleWords.contains {
            $0.hasPrefix(String(word.prefix(4))) || word.hasPrefix(String($0.prefix(4)))
          }
        }
        let numbers = words.filter { $0.allSatisfy(\.isNumber) }
        return stem && (numbers.isEmpty || numbers.allSatisfy(titleWords.contains))
      }
      if named || fuzzy {
        if trailer, year == nil || title.contains(year!) {
          exact.append(id)
        } else {
          loose.append(id)
        }
      }
    }
    return Array((exact + loose).prefix(8))
  }

  static func youtube(_ work: Work, original extraOriginal: String? = nil) async -> [String] {
    let original = SeasonTitle.parse(extraOriginal ?? work.originalName ?? work.showName).title
    let local = SeasonTitle.parse(work.showName).title
    var queries = [String]()
    for query in [
      [original, work.year ?? "", "official trailer"].joined(separator: " "),
      original + " trailer",
      local + " treileris",
      local + " official trailer",
      original + " teaser",
    ] where !queries.contains(query) { queries.append(query) }
    return await withTaskGroup(of: [String].self) { group in
      for query in queries {
        group.addTask {
          var parts = URLComponents(string: "https://www.youtube.com/results")!
          parts.queryItems = [URLQueryItem(name: "search_query", value: query)]
          guard let url = parts.url,
            let (html, final) = try? await Net.text(url, seconds: 2.5),
            final.host == "www.youtube.com"
          else { return [] }
          return ids(html, work: work, original: extraOriginal ?? work.originalName)
        }
        group.addTask { await innertube(query, work: work, original: extraOriginal) }
      }
      var found = [String]()
      for await ids in group {
        for id in ids where !found.contains(id) { found.append(id) }
      }
      return Array(found.prefix(8))
    }
  }

  private static func innertube(_ query: String, work: Work, original: String? = nil) async -> [String] {
    guard let url = URL(string: "https://www.youtube.com/youtubei/v1/search?prettyPrint=false")
    else { return [] }
    let body: [String: Any] = [
      "context": ["client": ["clientName": "WEB", "clientVersion": "2.20241201.00.00",
                             "hl": "en", "gl": "US"]],
      "query": query,
    ]
    guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return [] }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
    request.httpMethod = "POST"
    request.httpBody = payload
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(Net.agent, forHTTPHeaderField: "User-Agent")
    guard let (data, response) = try? await Net.session.data(for: request),
      (try? Net.validate(response)) != nil,
      let text = String(data: data, encoding: .utf8)
    else { return [] }
    return ids(text, work: work, original: original ?? work.originalName)
  }
}

actor MovieExtras {
  typealias Fetch = @Sendable (URL) async throws -> (String, URL)
  static let shared = MovieExtras()
  private let fetch: Fetch
  private var stored = [String: (until: Date, info: Extras?)]()
  private var pending = [String: Task<Extras?, Never>]()
  init(fetch: @escaping Fetch = { try await Net.text($0, seconds: 2.8) }) { self.fetch = fetch }

  static func key(_ work: Work) -> String {
    Visi.path(work) + Visi.titles(work).map(SeasonTitle.key).joined(separator: "|") + "|" + (Visi.year(work) ?? "")
  }

  func lookup(_ work: Work, force: Bool = false) async -> Extras? {
    guard work.path.hasPrefix("/filmas/") || work.series else { return nil }
    let key = Self.key(work)
    if !force, let cached = stored[key], cached.until > Date() { return cached.info }
    if let job = pending[key] { return await job.value }
    let job = Task { [fetch] in
      try? await Deadline.run(5) { await Self.find(work, fetch: fetch) }
    }
    pending[key] = job
    let result = await job.value
    pending[key] = nil
    if stored.count > 160 { stored.removeAll(keepingCapacity: true) }
    stored[key] = (Date().addingTimeInterval(result == nil ? 40 : 86400), result)
    return result
  }

  private static func find(_ work: Work, fetch: @escaping Fetch) async -> Extras? {
    var urls = [URL]()
    var seen = Set<String>()
    for title in Visi.titles(work) {
      if let year = Visi.year(work) {
        let path = Visi.path(work) + SeasonTitle.key(title) + "-" + year + "/"
        if let page = HTML.link(path, at: Visi.home), seen.insert(page.path).inserted {
          urls.append(page)
        }
      }
      var query = URLComponents(url: Visi.home, resolvingAgainstBaseURL: false)!
      query.path = "/"
      query.queryItems = [URLQueryItem(name: "s", value: title)]
      if let url = query.url, seen.insert(url.absoluteString).inserted { urls.append(url) }
    }
    return await withTaskGroup(of: Extras?.self) { group in
      for url in urls {
        group.addTask {
          guard let (html, final) = try? await fetch(url), Visi.allows(final) else { return nil }
          if let page = Visi.parse(html, at: final, work: work) { return page }
          for candidate in Visi.candidates(html, work: work).prefix(2) {
            guard !Task.isCancelled, let (body, landed) = try? await fetch(candidate) else { continue }
            if let result = Visi.parse(body, at: landed, work: work) { return result }
          }
          return nil
        }
      }
      for await result in group {
        if let result { group.cancelAll(); return result }
      }
      return nil
    }
  }

  func videos(_ extra: Extras) async -> [String] {
    await withTaskGroup(of: (Int, [String]).self) { group in
      for (index, page) in extra.pages.enumerated() {
        group.addTask { [fetch] in
          guard let (html, final) = try? await fetch(page) else { return (index, []) }
          return (index, Visi.video(html, at: final, expected: page))
        }
      }
      var results = [(Int, [String])]()
      for await item in group { results.append(item) }
      return results.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
    }
  }
}

enum TrailerIndex {
  private static let home = URL(string: "https://v3-cinemeta.strem.io")!
  private struct Index: Decodable { let metas: [Entry] }
  private struct ResultPage: Decodable { let meta: Entry }
  private struct Clip: Decodable {
    let source: String?
    let ytId: String?
    let type: String?
    let title: String?
  }
  private struct Entry: Decodable {
    let id: String
    let name: String?
    let type: String?
    let releaseInfo: String?
    let trailerStreams: [Clip]?
    let trailers: [Clip]?
    var ids: [String] {
      let clips = (trailers ?? []) + (trailerStreams ?? [])
      return clips.compactMap { clip -> String? in
        if let kind = clip.type?.lowercased(), !["trailer","teaser"].contains(kind) { return nil }
        guard let id = clip.ytId ?? clip.source, TrailerIDs.valid(id) else { return nil }
        return id
      }
    }
  }

  static func find(_ work: Work, imdb: String?, original: String?, fetch: @escaping MovieExtras.Fetch) async -> [String] {
    let type = work.series ? "series" : "movie"
    func data(_ url: URL) async -> Data? {
      guard !Task.isCancelled, let (json, final) = try? await fetch(url),
        final.scheme == "https", final.host == home.host else { return nil }
      return Data(json.utf8)
    }
    var selected = imdb?.take(#"^(tt[0-9]{7,10})$"#)
    if selected == nil, let year = Visi.year(work) {
      let title = SeasonTitle.parse(work.originalName ?? original ?? work.showName).title
      var path = URLComponents(url: home, resolvingAgainstBaseURL: false)!
      path.path = "/catalog/" + type + "/top/search=" + title.replacingOccurrences(of: "/", with: " ") + ".json"
      guard let url = path.url, let content = await data(url),
        let results = try? JSONDecoder().decode(Index.self, from: content) else { return [] }
      let exact = results.metas.filter { entry in
        entry.type == type && SeasonTitle.key(entry.name ?? "") == SeasonTitle.key(title)
          && entry.releaseInfo?.prefix(4) == year[...]
      }
      guard exact.count == 1, let match = exact.first else { return [] }
      if !match.ids.isEmpty { return match.ids }
      selected = match.id.take(#"^(tt[0-9]{7,10})$"#)
    }
    guard let id = selected else { return [] }
    let url = home.appendingPathComponent("meta/" + type + "/" + id + ".json")
    guard let content = await data(url), let row = try? JSONDecoder().decode(ResultPage.self, from: content).meta,
      row.id == id, row.type == type else { return [] }
    return row.ids
  }
}

extension MovieExtras {
  func indexed(_ work: Work, imdb: String?, original: String?) async -> [String] {
    await TrailerIndex.find(work, imdb: imdb, original: original, fetch: fetch)
  }
}


actor TrailerCache {
  static let shared = TrailerCache()
  private var stored = [String: [String]]()
  private var pending = [String: Task<[String], Never>]()
  private var pendingToken = [String: UUID]()
  private var pendingFull = [String: Bool]()
  private var searched = Set<String>()

  private var viewers = [String: [UUID: AsyncStream<[String]>.Continuation]]()

  func updates(_ work: Work) -> AsyncStream<[String]> {
    let key = MovieExtras.key(work)
    let id = UUID()
    let (events, sink) = AsyncStream<[String]>.makeStream(bufferingPolicy: .bufferingNewest(1))
    viewers[key, default: [:]][id] = sink
    if let current = stored[key], !current.isEmpty { sink.yield(current) }
    sink.onTermination = { [weak self] _ in
      Task { await self?.removeViewer(id, key: key) }
    }
    return events
  }

  private func removeViewer(_ id: UUID, key: String) {
    viewers[key]?[id] = nil
    if viewers[key]?.isEmpty == true { viewers[key] = nil }
  }

  private func offer(_ ids: [String], for key: String, token: UUID? = nil) {
    if let token, pendingToken[key] != token { return }
    var seen = Set<String>()
    let values = (ids + (stored[key] ?? [])).filter { TrailerIDs.valid($0) && seen.insert($0).inserted }
    guard !values.isEmpty, values != stored[key] else { return }
    if stored.count > 200, let victim = stored.keys.first(where: { viewers[$0] == nil }) {
      stored[victim] = nil
      searched.remove(victim)
    }
    stored[key] = values
    if let active = viewers[key] { for observer in active.values { observer.yield(values) } }
  }

  func prefetch(_ work: Work, known: [String], imdb: String?) {
    let key = MovieExtras.key(work)
    offer(known, for: key)
    guard stored[key] == nil, pending[key] == nil else { return }
    start(work, known: known, imdb: imdb, force: false)
  }

  func isSearching(_ work: Work) -> Bool {
    pending[MovieExtras.key(work)] != nil
  }

  func clear(_ work: Work) {
    let key = MovieExtras.key(work)
    stored[key] = nil
    searched.remove(key)
    pending[key]?.cancel()
    pending[key] = nil
    pendingToken[key] = nil
    pendingFull[key] = nil
  }

  func ids(_ work: Work, known: [String], imdb: String?, force: Bool = false) async -> [String] {
    let key = MovieExtras.key(work)
    if force {
      if searched.contains(key), let hit = stored[key], !hit.isEmpty { return hit }
      if let job = pending[key], pendingFull[key] != true {
        _ = await job.value
      }
      if let job = pending[key], pendingFull[key] == true {
        return await awaitJob(job)
      }
      stored[key] = nil
      searched.remove(key)
      return await awaitJob(start(work, known: known, imdb: imdb, force: true))
    }
    if let hit = stored[key], !hit.isEmpty { return hit }
    if let job = pending[key] {
      return await awaitJob(job)
    }
    return await awaitJob(start(work, known: known, imdb: imdb, force: false))
  }

  private func awaitJob(_ job: Task<[String], Never>) async -> [String] {
    (try? await Deadline.run(25) { await job.value }) ?? []
  }

  @discardableResult
  private func start(_ work: Work, known: [String], imdb: String?, force: Bool) -> Task<[String], Never> {
    let key = MovieExtras.key(work)
    let token = UUID()
    let full = force || known.filter(TrailerIDs.valid).isEmpty
    let job = Task { await self.resolve(work, known: known, imdb: imdb, force: force, token: token) }
    pending[key] = job
    pendingToken[key] = token
    pendingFull[key] = full
    return job
  }

  private func resolve(_ work: Work, known: [String], imdb: String?, force: Bool, token: UUID) async -> [String] {
    let key = MovieExtras.key(work)
    defer {
      if pendingToken[key] == token {
        pending[key] = nil
        pendingToken[key] = nil
        pendingFull[key] = nil
      }
    }
    let ready = known.filter(TrailerIDs.valid)
    if !ready.isEmpty, !force {
      offer(ready, for: key, token: token)
      return ready
    }
    let service = MovieExtras.shared
    var found = ready
    var extraOriginal: String?
    let collected = await withTaskGroup(of: ([String], String?).self) { group in
      group.addTask {
        guard let extra = await service.lookup(work, force: force) else { return ([], nil) }
        if !extra.ids.isEmpty { return (extra.ids, extra.original) }
        async let clips = service.videos(extra)
        async let indexed = service.indexed(work, imdb: imdb ?? extra.imdb, original: extra.original)
        let (a, b) = await (clips, indexed)
        return (a + b, extra.original)
      }
      group.addTask { (await service.indexed(work, imdb: imdb, original: work.originalName), nil) }
      group.addTask { (await TrailerSearch.youtube(work, original: work.originalName), nil) }
      var all = [([String], String?)]()
      for await item in group {
        if Task.isCancelled { break }
        self.offer(item.0, for: key, token: token)
        all.append(item)
      }
      return all
    }
    for item in collected {
      if extraOriginal == nil { extraOriginal = item.1 }
      for id in item.0 where TrailerIDs.valid(id) && !found.contains(id) { found.append(id) }
    }
    if found.isEmpty, let extraOriginal, extraOriginal != work.originalName, !Task.isCancelled {
      for id in await TrailerSearch.youtube(work, original: extraOriginal)
      where TrailerIDs.valid(id) && !found.contains(id) { found.append(id) }
    }
    if pendingToken[key] == token {
      offer(found, for: key, token: token)
      searched.insert(key)
    }
    return found
  }
}
