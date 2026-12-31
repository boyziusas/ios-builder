import Foundation

// Cache only public catalogue data. Playback requests and manual confirmations
// never share browser state or an in-flight job with this index.
actor CataloguePool {
  static let shared = CataloguePool()
  private var fetched = [ViewingServer:(Date,Shelf)]()
  private var jobs = [ViewingServer:Task<Shelf,Never>]()

  func clearCache() {
    for job in jobs.values { job.cancel() }
    jobs.removeAll()
    fetched.removeAll()
  }

  func page(_ server:ViewingServer,force:Bool = false) async -> Shelf {
    if let job = jobs[server] { return await job.value }
    let previous = fetched[server]
    if !force, let (date,items) = previous, Date().timeIntervalSince(date) < (items.items.isEmpty ? 12 : 180) {
      return items
    }
    let job = Task(priority:.utility) {
      let batch = try? await Deadline.run(7.5) { try await Self.fetch(server) }
      if let value = batch, !value.items.isEmpty { return value }
      if let previous, Date().timeIntervalSince(previous.0) < 900 { return previous.1 }
      return Shelf(items:[],genres:[],more:false)
    }
    jobs[server] = job
    let next = await job.value
    fetched[server] = (Date(),next)
    jobs[server] = nil
    return next
  }

  nonisolated static func search(_ term:String,server:ViewingServer,
      send:@escaping @Sendable (URL) async throws -> (String,URL)) async throws -> [Work] {
    let choices:[URL]
    switch server {
    case .lookMovie: return try await LookMovie.search(term)
    case .movy: return try await Movy.search(term)
    case .huraWatch: return try await Hura.search(term)
    case .filmux: choices = [Filmux.home]
    case .filmuxCC: choices = Filmux.ccHosts
    case .ziuri: choices = [Filmux.ziuri]
    case .filmaiTO: choices = [Filmux.filmaiTO]
    case .sevenMovies,.cineLite,.auto: throw Problem.missing
    }
    return try await Deadline.firstValid(choices) { base in
      guard let url = Filmux.searchURL(term,at:base) else { throw Problem.missing }
      let (html,final) = try await send(url)
      guard Filmux.sameSite(final,base) else { throw Problem.page }
      let rows = IndependentCatalog.parse(html,at:final).items
      guard !rows.isEmpty else { throw Problem.missing }
      return rows
    }
  }

  nonisolated private static func sameOrigin(_ final:URL, _ origin:URL) -> Bool {
    guard let a = final.host?.lowercased(), let b = origin.host?.lowercased() else { return false }
    let strip: (String) -> String = { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
    return strip(a) == strip(b)
  }

  nonisolated static func fetch(_ server:ViewingServer) async throws -> Shelf {
    let origin:URL
    switch server {
    case .auto: throw Problem.missing
    case .lookMovie:
      return try await Deadline.firstValid(LookMovie.hosts) { home in
        let (body,final) = try await Net.text(home, seconds: 6)
        guard LookMovie.origin(final) == home else { throw Problem.page }
        let rows = LookMovie.parse(body,at:final)
        guard !rows.isEmpty else { throw Problem.missing }
        return Shelf(items:rows,genres:[],more:false)
      }
    case .filmux, .filmuxCC, .ziuri, .filmaiTO:
      let choices = server == .filmuxCC ? Filmux.ccHosts :
        [server == .ziuri ? Filmux.ziuri : server == .filmaiTO ? Filmux.filmaiTO : Filmux.home]
      return try await Deadline.firstValid(choices) { home in
        let (body,final) = try await Net.text(home, seconds: 6)
        guard Filmux.sameSite(final,home) else { throw Problem.page }
        let rows = IndependentCatalog.parse(body,at:final)
        guard !rows.items.isEmpty else { throw Problem.missing }
        return rows
      }
    case .huraWatch: origin = PushCatalog.home
    case .movy: origin = Movy.home
    case .sevenMovies: origin = SevenMovies.home
    case .cineLite: origin = URL(string:"https://cinelite.st/")!
    }
    let (body,final) = try await Net.text(origin, seconds: 6)
    guard final.scheme == "https", final.user == nil, final.password == nil, final.port == nil,
          sameOrigin(final, origin) || (server == .movy && Movy.origin(final)) else { throw Problem.page }
    let rows = server == .huraWatch ? PushCatalog.parse(body) : linked(body,at:final,server:server)
    return Shelf(items:rows,genres:[],more:false)
  }

  // Read only links published by the catalogue. A number in an embed URL
  // is never a search result or evidence of a playable stream.
  nonisolated static func linked(_ html:String,at base:URL,server:ViewingServer) -> [Work] {
    var cards = [Work]()
    var positions = [URL:Int]()
    var artwork = [URL:URL]()
    for row in html.rows(#"<a\b([^>]*)>(.*?)</a>"#) {
      guard !Task.isCancelled, let url = HTML.link(row[1].attr("href"),at:base),
        url.scheme == "https", url.port == nil, url.user == nil, url.password == nil,
        url.query == nil, url.fragment == nil else { continue }
      let pieces = url.path.split(separator:"/")
      guard pieces.count == 2, ["tv","movie"].contains(String(pieces[0])),
            let identity = ScreenIdentity(String(pieces[1]),series:pieces[0] == "tv") else { continue }
      switch server {
      case .movy: guard Movy.valid(url) else { continue }
      case .sevenMovies: guard SevenMovies.valid(url) else { continue }
      case .cineLite: guard url.host == "cinelite.st" else { continue }
      default: continue
      }
      if let image = HTML.poster(row[2],base:base), image.scheme == "https" {
        artwork[url] = ScreenInfo.cover(image.absoluteString,base:base) ?? image
        if let position = positions[url], cards[position].poster == nil { cards[position].poster = artwork[url] }
      }
      guard positions[url] == nil else { continue }
      let alt = row[2].take(#"<img\b[^>]*\balt=['"]([^'"]+)"#)
      let heading = row[2].take(#"<h[1-6]\b[^>]*>(.*?)</h[1-6]>"#)
      let label = heading ?? row[1].attr("title") ?? alt ?? row[2].inside("title|name") ?? row[2].plain
      let title = TitleSanitizer.clean(label.plain.replacingOccurrences(
        of:#"\s*\(?(?:19|20)\d{2}\)?\s*(?:★.*)?$"#,with:"",options:.regularExpression))
      guard TitleSanitizer.plausible(title), title.count < 190,
            !["watch","play","details","more","watch now","play now"].contains(title.lowercased()) else { continue }
      let year = row[2].plain.take(#"(?<!\d)((?:19|20)\d{2})(?!\d)"#)
      let prefix = identity.series ? "/serialai/" : "/filmas/"
      let path = prefix + (server == .sevenMovies ? "seven" : server.rawValue) + "-" + identity.number + (identity.series ? "-1-sezonas" : "")
      let listing = server == .cineLite ? nil : url
      positions[url] = cards.count
      cards.append(Work(path:path,title:identity.series ? title+" 1 Sezonas" : title,poster:artwork[url],year:year,
                        originalName:title,englishName:title,source:server.label,listingURL:listing,tmdbKey:identity.number))
    }
    return cards
  }

  nonisolated static func combined(_ lists:[Shelf],kind:Kind,genre:Link?) -> Shelf {
    var tags = Set<String>(), ids = [String:Int]()
    var batch = Shelf(items:[],genres:[],more:false)
    for page in lists {
      batch.genres += page.genres.filter { tags.insert($0.genreKey).inserted }
      for row in page.items where kind.matches(row,genre:genre) {
        if let i = ids[row.id] { batch.items[i] = batch.items[i].merged(with:row) }
        else { ids[row.id] = batch.items.count; batch.items.append(row) }
      }
    }
    if kind == .all {
      batch.items.sort { ($0.release ?? $0.displayYear ?? "") > ($1.release ?? $1.displayYear ?? "") }
    }
    return batch
  }

  nonisolated static func all(kind:Kind,genre:Link?,force:Bool) async -> Shelf {
    await withTaskGroup(of:(Int,Shelf).self) { group in
      for (i,server) in ViewingServer.native.enumerated() {
        group.addTask { (i,await shared.page(server,force:force)) }
      }
      var pages = [(Int,Shelf)]()
      for await pair in group { pages.append(pair) }
      return combined(pages.sorted { $0.0 < $1.0 }.map { $0.1 },kind:kind,genre:genre)
    }
  }
}
