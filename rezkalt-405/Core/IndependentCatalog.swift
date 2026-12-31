import Foundation

enum IndependentCatalog {
  static let hosts = [Filmux.ziuri, Filmux.filmaiTO, Filmux.home] + Filmux.ccHosts
  static func page(path:String, term:String, index:Int, genre:Link?) async throws -> Shelf {
    if index == 1, term.isEmpty, path == "/", genre == nil {
      let providers:[ViewingServer] = [.ziuri,.filmaiTO,.filmux,.filmuxCC]
      return try await Deadline.firstValid(providers) { server in
        var rows = await CataloguePool.shared.page(server)
        guard !rows.items.isEmpty else { throw Problem.missing }
        rows.more = true
        return rows
      }
    }
    return try await Deadline.firstValid(hosts) { home -> Shelf in
      let address: URL
      if !term.isEmpty {
        guard index == 1, let search = Filmux.searchURL(term,at:home) else { throw Problem.missing }
        address = search
      } else {
        let suffix = index == 1 ? "/" : "/page/\(index)/"
        let prefix: String
        if let genre, genre.path.hasPrefix("/dle/") { prefix = String(genre.path.dropFirst(4)) }
        else if let genre { prefix = "/" + genre.genreKey + "/" }
        else { prefix = "" }
        guard let origin = URL(string:prefix.trimmingCharacters(in:CharacterSet(charactersIn:"/")) + suffix,relativeTo:home)?.absoluteURL, origin.host == home.host else { throw Problem.missing }
        address = origin
      }
      let (html,base) = try await Net.text(address, seconds:6)
      guard Filmux.sameSite(base,home) else { throw Problem.page }
      let kind: Kind = path.hasPrefix("/serialai/") ? .shows : path.hasPrefix("/filmas/") ? .films : .all
      var list = parse(html,at:base)
      if term.isEmpty, genre == nil, kind != .all, let section = sectionPage(html,at:base,kind:kind,index:index),
         section != base, let (body,origin) = try? await Net.text(section,seconds:4), Filmux.sameSite(origin,home) {
        let specific = parse(body,at:origin)
        if specific.items.contains(where:{ kind.matches($0,genre:nil) }) { list = specific }
      }
      try Task.checkCancellation()
      if let genre, base.path.hasPrefix(genre.path.hasPrefix("/dle/") ? String(genre.path.dropFirst(4)) : "/" + genre.genreKey + "/") {
        for i in list.items.indices where !list.items[i].genres.contains(genre) { list.items[i].genres.append(genre) }
      }
      list.items = list.items.filter { kind.matches($0,genre:genre) }
      guard !list.items.isEmpty else { throw Problem.missing }
      list.more = term.isEmpty && !list.items.isEmpty
      return list
    }
  }

  // Follow the provider's own category link when available.
  static func sectionPage(_ html:String,at base:URL,kind:Kind,index:Int) -> URL? {
    guard kind == .films || kind == .shows else { return nil }
    let sections = kind == .films ? ["filmai","movies"] : ["serialai","serials","series","tv-shows"]
    for row in html.rows(#"<a\b([^>]*)>(.*?)</a>"#) {
      guard let url = HTML.link(row[1].attr("href"),at:base), url.host == base.host,
            url.scheme == base.scheme, url.query == nil, url.fragment == nil,
            let last = url.path.split(separator:"/").last, sections.contains(String(last).lowercased())
      else { continue }
      if index == 1 { return url }
      return url.appendingPathComponent("page").appendingPathComponent(String(index),isDirectory:true)
    }
    return nil
  }

  static func isSeries(title:String,slug:String,card:String) -> Bool {
    if card.take(#"\b(?:data-type|data-kind|itemtype)\s*=\s*['"](?:https?://schema.org/)?(series|serialai|tvshow|tvseries|tvepisode|tvseason|tv)['"]"#) != nil { return true }
    if card.take(#"\b(?:data-type|data-kind|itemtype)\s*=\s*['"](?:https?://schema.org/)?(movie|film|filmas)['"]"#) != nil { return false }
    if card.take(#"<a\b[^>]*\bhref=['"](?:https?://[^/]+)?/(serialai|tv-shows|series)/?['"]"#) != nil { return true }
    return (title+" "+slug).take(#"\b(sezon(?:as|ai|o|ų)?\b|season\b|s\d{1,2}(?:e\d{1,3})?\b|\d{1,3}\s+serij(?:a|os|ų)\b)"#) != nil
  }

  static func tags(_ html:String, _ base:URL) -> [Link] {
    var seen = Set<String>()
    var tags = [Link]()
    for row in html.rows(#"<a\b([^>]*)>(.*?)</a>"#) {
      guard let url = HTML.link(row[1].attr("href"),at:base), url.host == base.host,
            !url.path.contains(".html"), let slug = url.path.split(separator:"/").last else { continue }
      let key = String(slug).lowercased()
      guard ["drama","dramos","veiksmo","nuotykiu","siaubo","komedijos","komedija","animacija","animaciniai","trileriai","fantastiniai","fantastika","kriminaliniai","detektyvai","dokumentiniai","dokumentika","romantiniai","kariniai","istoriniai","seimai","biografiniai","mistiniai","muzikiniai","vesternai","sportiniai","anime"].contains(key),seen.insert(key).inserted else { continue }
      let label = row[2].plain
      if !label.isEmpty && label.count < 42 { tags.append(Link(path:"/dle"+url.path,name:label)) }
    }
    return tags
  }

  static func parse(_ html:String, at base:URL) -> Shelf {
    var items = [Work]()
    var byAddress = [URL:Int]()
    let articles = html.rows(#"<article\b[^>]*>(.*?)</article>"#)
    let blocks = articles.isEmpty ? [html] : articles.map { $0[0] }
    for block in blocks {
      let genres = articles.isEmpty ? [] : tags(block,base)
      let articleArt = articles.isEmpty ? nil : HTML.poster(block,base:base)
      var articleURL:URL?
      for row in block.rows(#"<a\b([^>]*)>(.*?)</a>"#) {
        guard let url = HTML.link(row[1].attr("href"),at:base), url.host == base.host,
          url.path.range(of:#"^/\d+-[\p{L}\d_-]+\.html$"#,options:.regularExpression) != nil else { continue }
        if articleURL == nil { articleURL = url }
        let art = HTML.poster(row[2],base:base) ?? (url == articleURL ? articleArt : nil)
        let alt = row[2].take(#"<img\b[^>]*\salt=['"]([^'"]+)"#)
        let display = row[2].inside("th-title|short-title|movie-title")?.plain ?? row[2].take(#"<h[1-5]\b[^>]*>(.*?)</h[1-5]>"#)?.plain
        let name = [display,alt,row[1].attr("title"),row[2].plain].compactMap{$0?.plain}.first { $0.count > 1 && $0.count < 155 }
        if let n = byAddress[url] {
          if items[n].poster == nil { items[n].poster = art }
          continue
        }
        let slug = url.deletingPathExtension().lastPathComponent.split(separator:"-").dropFirst().joined(separator:" ")
        var title = TitleSanitizer.clean(name ?? slug.capitalized)
        if !TitleSanitizer.plausible(title) {
          // Never drop a real listing: fall back to the slug title so the
          // resolver can still match it; sanitizer is for display quality.
          title = slug.capitalized
          guard !title.isEmpty else { continue }
        }
        let year = row[2].take(#"data-text=['"]((?:19|20)\d{2})['"]"#) ?? title.take(#"\(((?:19|20)\d{2})\)"#)
          ?? row[2].inside("th-year|short-year|year")?.plain.take(#"^((?:19|20)\d{2})$"#)
          ?? row[1].attr("title")?.take(#"\(((?:19|20)\d{2})\)"#)
        title = title.replacingOccurrences(of:#"\s*\((?:19|20)\d{2}\)\s*$"#,with:"",options:.regularExpression)
        let card = articles.isEmpty || articleURL != url ? row[0] : block
        let isShow = isSeries(title:title,slug:slug,card:card)
        if isShow && title.take(#"(?i)(sezon|season)"#) == nil, let n = slug.take(#"(\d{1,2})\s+sezon"#) { title += " \(n) Sezonas" }
        let key = SeasonTitle.key(title).replacingOccurrences(of:" ",with:"-")
        guard !key.isEmpty else { continue }
        let path = (isShow ? "/serialai/" : "/filmas/") + key + "-" + (year ?? String(url.lastPathComponent.prefix(while:{$0.isNumber}))) + "-online"
        guard !items.contains(where:{$0.id == path}) else { continue }
        let date = year ?? card.inside("th-year|short-year|year")?.plain.take(#"^((?:19|20)[0-9]{2})$"#)
        var work = Work(path:path,title:title,poster:art,year:date,genres:genres)
        let country = card.inside("country|countries|salis|šalis|th-country")?.plain
          ?? card.take(#"\bdata-country\s*=\s*['"]([^'"]+)['"]"#)
          ?? card.plain.take(#"(?:Šalis|Country)\s*:\s*([\p{L} .-]{2,30})(?=\s*(?:[,·|]|$))"#)
        if let country, !country.isEmpty, country.count < 90 { work.country = TileFacts.short(country) }
        work.listingURL = url
        work.source = base.host == Filmux.ziuri.host ? "Ziuri" : base.host == Filmux.filmaiTO.host ? "FilmaiTO" : (Filmux.ccHosts.contains(where: { $0.host == base.host }) ? "Filmux.cc" : "Filmux")
        byAddress[url] = items.count
        items.append(work)
      }
    }
    return Shelf(items:items,genres:tags(html,base),more:false)
  }

  static func record(_ work: Work,_ url:URL) async throws -> Record {
    guard hosts.contains(where:{$0.host == url.host}) else { throw Problem.page }
    let (html,base) = try await Net.text(url,seconds:7)
    guard Filmux.sameSite(base,url), base.path == url.path else { throw Problem.missing }
    var item = HTML.detail(html,work:work,base:base) ?? Record(work:work,background:nil,synopsis:work.summary ?? "",cast:[],episodes:[],trailer:nil,original:work.originalName,minutes:work.runtime)
    if item.synopsis.isEmpty {
      let meta = html.rows(#"<meta\b[^>]+>"#).first(where:{$0[0].attr("name") == "description"})?[0].attr("content")?.plain
      item.synopsis = StoryText.best([meta])
    }
    if item.youtubeIDs?.isEmpty != false { item.youtubeIDs = TrailerIDs.extract(html) }
    if item.work.genres.isEmpty, let article = html.take(#"<article\b[^>]*>(.*?)</article>"#) { item.work.genres = tags(article,base) }
    var eps = HTML.episodes(html,series:work.series,base:base,season:work.seasonNumber ?? 1)
    if work.series {
      var numbers = Set(eps.map(\.number))
      let controls = Programme.content(in:html)
      for row in controls.rows(#"(?i)<(?:option|button|a|li)\b[^>]*\bdata-(?:episode|serija|ep)=['"](\d{1,4})['"][^>]*>"#) {
        if let s = row[0].attr("data-season").flatMap(Int.init), s != (work.seasonNumber ?? 1) { continue }
        if let n = Int(row[1]), n>0 { numbers.insert(n) }
      }
      for row in controls.rows(#"(?i)<option\b[^>]*>\s*(?:(?:Serija|Episode)\s*(\d{1,4})|(\d{1,4})\s*(?:serija|episode))\s*</option>"#) {
        if let n = Int(row[1]) ?? Int(row[2]), n>0 { numbers.insert(n) }
      }
      eps = numbers.sorted().map { n in
        eps.first(where: { $0.number == n }) ?? Episode(number:n,pages:[base],origin:base)
      }
    }
    if !work.series && eps.isEmpty { eps = [Episode(number:0,pages:[base],origin:base)] }
    item.episodes = eps
    item.metadataOnly = false
    return item
  }
}

// Only Latest is mixed by date. Keep the provider's ranking for Popular
// and the full season records behind each visible card.
enum CatalogSelection {
  // Start the two independent indexes alongside the first local lookup. A full
  // local page wins immediately. Only await a supplement for a missing category.
  private enum Part:Sendable {
    case listings(Shelf?), movies([Work]), shows([Work]), initialWindow
  }
  static func loadLatest(path:String,term:String,index:Int,genre:Link?) async -> Shelf {
    await withTaskGroup(of:Part.self,returning:Shelf.self) { jobs in
      jobs.addTask {
        .listings(try? await IndependentCatalog.page(path:path,term:term,index:index,genre:genre))
      }
      for series in [false,true] {
        jobs.addTask {
          try? await Task.sleep(for:.milliseconds(135))
          let rows = await Cinemeta.latest(index:index,genre:genre,series:series,needed:true)
          return series ? .shows(rows) : .movies(rows)
        }
      }
      jobs.addTask {
        try? await Task.sleep(for:.milliseconds(850))
        return .initialWindow
      }
      defer { jobs.cancelAll() }
      var base = Shelf(items:[],genres:[],more:false)
      var received = false, window = false
      var films:[Work]?, tv:[Work]?
      for await part in jobs {
        switch part {
        case .listings(let shelf):
          received = true
          if let shelf { base = shelf }
        case .movies(let items): films = items
        case .shows(let items): tv = items
        case .initialWindow: window = true
        }
        let seriesCount = Set(base.items.filter(\.series).map(\.cardID)).count
        let moviesCount = base.items.filter { !$0.series }.count
        let threshold = max(2,(seriesCount + moviesCount)/4)
        let needFilms = moviesCount < threshold
        let needTV = seriesCount < threshold
        if received && (!needFilms || films != nil) && (!needTV || tv != nil) ||
           window && films?.isEmpty == false && tv?.isEmpty == false {
          return latest(base,movies:needFilms ? (films ?? []) : [],shows:needTV ? (tv ?? []) : [],genre:genre)
        }
      }
      return latest(base,movies:films ?? [],shows:tv ?? [],genre:genre)
    }
  }

  static func latest(_ source:Shelf, movies:[Work], shows:[Work], genre:Link?) -> Shelf {
    var native = source
    native.items.removeAll { !Kind.all.matches($0,genre:genre) }
    let extra = (movies + shows).filter { Kind.all.matches($0,genre:genre) }
    var page = extra.isEmpty ? native : Catalog.mergeSearch(native,extra)
    var known = Set<String>()
    let rows = page.items.filter { known.insert($0.id).inserted }
    func byDate(_ x:Work, _ y:Work) -> Bool {
      let lhs = x.release ?? x.displayYear ?? ""
      let rhs = y.release ?? y.displayYear ?? ""
      return lhs > rhs
    }
    let films = rows.filter { !$0.series }.sorted(by:byDate)
    let series = rows.filter { $0.series }.sorted(by:byDate)
    let showFirst = (series.first?.displayYear ?? "") > (films.first?.displayYear ?? "")
    let a = showFirst ? series : films
    let b = showFirst ? films : series
    page.items.removeAll(keepingCapacity:true)
    for i in 0..<max(a.count,b.count) {
      if i < a.count { page.items.append(a[i]) }
      if i < b.count { page.items.append(b[i]) }
    }
    page.more = page.more || movies.count >= 25 || shows.count >= 25
    return page
  }
}
