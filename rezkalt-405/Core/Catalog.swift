import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
enum Net {
  #if os(macOS)
  // Diagnostics for the macOS CLI only. Do not log addresses or payloads.
  @TaskLocal static var testServer: String?
  #endif
  static let agent =
    "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
  static let session: URLSession = {
    let config = URLSessionConfiguration.default
    config.allowsCellularAccess = true
    config.httpMaximumConnectionsPerHost = 12
    config.timeoutIntervalForResource = 15
    #if !os(Linux)
      config.allowsConstrainedNetworkAccess = true
      config.allowsExpensiveNetworkAccess = true
      config.waitsForConnectivity = false
    #endif
    return URLSession(configuration: config)
  }()

  static func request(_ url: URL, ref: URL? = nil, seconds: TimeInterval = 5) -> URLRequest {
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: seconds)
    request.setValue(agent, forHTTPHeaderField: "User-Agent")
    if let ref { request.setValue(ref.absoluteString, forHTTPHeaderField: "Referer") }
    return request
  }

  static func validate(_ response: URLResponse) throws -> URL {
    guard let http = response as? HTTPURLResponse, let final = http.url, final.scheme == "https"
    else {
      throw Problem.page
    }
    if http.value(forHTTPHeaderField:"cf-mitigated")?.lowercased() == "challenge" { throw Problem.verification }
    if [401, 403, 429].contains(http.statusCode) { throw Problem.blocked }
    if [404, 410].contains(http.statusCode) { throw Problem.missing }
    if http.statusCode >= 500 { throw Problem.unavailable }
    guard (200...299).contains(http.statusCode) else { throw Problem.page }
    return final
  }

  static func text(_ url: URL, ref: URL? = nil, seconds: Double = 4) async throws -> (String, URL) {
    let bytes: Data
    let response: URLResponse
    do {
      (bytes,response) = try await session.data(for:request(url,ref:ref,seconds:seconds))
    } catch {
      #if os(macOS)
      if let testServer, !Task.isCancelled {
        print("CHECK \(testServer) transport=\((error as NSError).code)")
      }
      #endif
      throw error
    }
    #if os(macOS)
    if let testServer, let http = response as? HTTPURLResponse {
      print("CHECK \(testServer) HTTP \(http.statusCode) bytes=\(bytes.count)")
    }
    #endif
    if let http = response as? HTTPURLResponse, [403,429,503].contains(http.statusCode),
       ProviderPage.challenge(String(decoding:bytes.prefix(32000),as:UTF8.self)) { throw Problem.verification }
    let page = try validate(response)
    guard !bytes.isEmpty, bytes.count <= 5_000_000 else { throw Problem.page }
    let html = String(decoding: bytes, as: UTF8.self)
    if ProviderPage.challenge(html) { throw Problem.verification }
    return (html, page)
  }
}

struct CacheBox<Value: Codable>: Codable {
  let saved: Date
  let value: Value

  func fresh(_ seconds: TimeInterval, now: Date = Date()) -> Bool {
    (0..<seconds).contains(now.timeIntervalSince(saved))
  }
}

private enum Attempt: Sendable {
  case response(String, URL)
  case failed(Problem)
  case advance
}

private final class CachedRecord: NSObject {
  let saved = Date()
  let record: Record
  init(_ record: Record) { self.record = record }
}

private final class RecordStore: @unchecked Sendable {
  let cache = NSCache<NSString, CachedRecord>()
  init() { cache.countLimit = 60 }
}

actor Catalog {
  static let shared = Catalog()
  private let fixture:Bool
  private var preferred = CatalogRoute.origins[0]
  private nonisolated let memory = RecordStore()
  private var inFlight = [String: Task<Record, Error>]()
  private var shows = [String: [Int: Work]]()
  private var categories = [String: Link]()
  private var writesSincePrune = 0
  private let folder: URL
  private let fetch: @Sendable (URL) async throws -> (String, URL)

  init(
    folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent(
        "catalog120"),
    fetch: (@Sendable (URL) async throws -> (String, URL))? = nil
  ) {
    self.folder = folder
    self.fixture = fetch != nil
    self.fetch = fetch ?? { try await Net.text($0, seconds:4) }
  }

  private func cache(_ id: String) -> URL {
    let hash = id.utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
      ($0 ^ UInt64($1)) &* 1_099_511_628_211
    }
    return folder.appendingPathComponent(String(hash, radix: 16) + ".json")
  }

  private func read<T: Codable>(_ id: String, _ type: T.Type) -> CacheBox<T>? {
    guard let data = try? Data(contentsOf: cache(id)) else { return nil }
    return try? JSONDecoder().decode(CacheBox<T>.self, from: data)
  }

  private func store<T: Codable>(_ value: T, _ id: String) {
    let fm = FileManager.default
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try? JSONEncoder().encode(CacheBox(saved: Date(), value: value)).write(
      to: cache(id), options: .atomic)
    writesSincePrune += 1
    guard writesSincePrune >= 24 else { return }
    writesSincePrune = 0
    if let files = try? fm.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.contentModificationDateKey]), files.count > 240
    {
      let dated = files.map {
        (
          $0,
          (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
        )
      }
      for file in dated.sorted(by: { $0.1 < $1.1 }).prefix(40) { try? fm.removeItem(at: file.0) }
    }
  }

  func clearCache() {
    memory.cache.removeAllObjects()
    recentlyIndexed.removeAll()
    shows.removeAll()
    categories.removeAll()
    discovered.removeAll()
    try? FileManager.default.removeItem(at: folder)
  }

  func snapshotHome36() -> Shelf? {
    guard !fixture else { return nil }
    let cached = read("home36|v1", Shelf.self)?.value
    if let cached { index(cached) }
    return cached
  }

  func persistHome36(_ shelf: Shelf) {
    guard !fixture, !shelf.items.isEmpty else { return }
    let compact = Shelf(items: Array(shelf.items.prefix(36)), genres: shelf.genres, more: shelf.more)
    store(compact, "home36|v1")
  }

  private func load<T: Codable & Sendable>(
    _ key: String, force: Bool, ttl: Double, makeURL: (URL) -> URL,
    complete: (T) -> Bool = { _ in true }, parse: (String, URL) -> T?
  ) async throws -> T {
    let hit = read(key, T.self)
    if !force, let hit, hit.fresh(ttl), complete(hit.value) { return hit.value }
    let roots = [preferred] + CatalogRoute.origins.filter { $0 != preferred }
    let urls = roots.map(makeURL)
    let send = fetch
    let result = await withTaskGroup(of: Attempt.self, returning: Result<T, Problem>.self) {
      group in
      var failures = [Problem]()
      var partial: T?
      var outstanding = 1
      var next = 0
      func request(_ i: Int) -> @Sendable () async -> Attempt {
        let url = urls[i]
        return {
          do {
            try Task.checkCancellation()
            let (html, page) = try await send(url)
            try Task.checkCancellation()
            return Attempt.response(html, page)
          } catch { return Attempt.failed(Problem.classify(error)) }
        }
      }
      group.addTask(operation: request(next))
      next += 1
      group.addTask {
        try? await Task.sleep(for: .milliseconds(250))
        return .advance
      }
      while let event = await group.next() {
        if Task.isCancelled {
          group.cancelAll()
          break
        }
        switch event {
        case .response(let html, let page):
          outstanding -= 1
          if CatalogRoute.allowed(page), let value = parse(html, page) {
            if complete(value) {
              group.cancelAll()
              if let live = roots.first(where: { $0.host == page.host }) { preferred = live }
              return .success(value)
            }
            if partial == nil { partial = value }
          }
          failures.append(.page)
        case .failed(let reason):
          outstanding -= 1
          failures.append(reason)
        case .advance: break
        }
        if next < urls.count {
          outstanding += 1
          group.addTask(operation: request(next))
          next += 1
          if next < urls.count {
            group.addTask {
              try? await Task.sleep(for: .milliseconds(220))
              return .advance
            }
          }
        } else if outstanding == 0 {
          group.cancelAll()
          break
        }
      }
      if let partial { return .success(partial) }
      return .failure(failures.allSatisfy { $0 == .missing } && !failures.isEmpty ? .missing : (failures.first(where: { $0 != .offline && $0 != .missing }) ?? failures.first ?? .page))
    }
    try Task.checkCancellation()
    switch result {
    case .success(let value):
      if !complete(value) {
        if let hit, complete(hit.value) { return hit.value }
        return value
      }
      store(value, key)
      return value
    case .failure(let issue):
      if let hit, !force { return hit.value }
      throw issue
    }
  }

  private var recentlyIndexed = [String: Work]()
  func localMatches(_ genre: Link) -> [Work] {
    Array(recentlyIndexed.values.filter { Kind.all.matches($0, genre: genre) })
      .sorted { ($0.year ?? "") > ($1.year ?? "") }
  }

  private func index(_ shelf: Shelf) {
    for tag in shelf.genres { categories[tag.path] = tag }
    if recentlyIndexed.count > 1200 { recentlyIndexed.removeAll(keepingCapacity: true) }
    for item in shelf.items {
      recentlyIndexed[item.id] = item
    }
    if shows.count > 600 { shows.removeAll(keepingCapacity: true) }
    for item in shelf.items where item.series {
      if let number = item.seasonNumber { shows[item.cardID, default: [:]][number] = item }
    }
  }

  func knownTags() -> [Link] { Array(categories.values) }

  private func cachePath(_ path:String,genre:Link?) -> String {
    if path == "/popular/", let genre { return path + "#" + genre.genreKey }
    if !fixture && (path == "/" || path.hasPrefix("/zanrai/") || path.hasPrefix("/filmas/") || path.hasPrefix("/serialai/")) {
      return "browse124|" + path + "|" + (genre?.genreKey ?? "")
    }
    return path
  }

  func persistShelf(_ shelf: Shelf, path: String, term: String, genre:Link? = nil) {
    guard term.isEmpty else { return }
    store(shelf, "list|\(cachePath(path,genre:genre))|\(term)|1")
    index(shelf)
  }

  func knownSeasons(_ work: Work) -> [Work] {
    shows[work.cardID].map { Array($0.values) } ?? []
  }

  func seasons(_ work: Work) async -> [Work] {
    guard work.series else { return [] }
    await withTaskGroup(of: Void.self) { group in
      for i in 1...4 {
        group.addTask { _ = try? await self.page(term: work.showName, index: i) }
      }
    }
    return knownSeasons(work)
  }

  func snapshot(path: String, term: String, genre:Link? = nil) -> Shelf? {
    let cached = read("list|\(cachePath(path,genre:genre))|\(term)|1", Shelf.self)?.value
    if let cached { index(cached) }
    return cached
  }

  func page(
    path: String = "/", term: String = "", index: Int = 1, genre: Link? = nil, force: Bool = false
  )
    async throws -> Shelf
  {
    if path.hasPrefix("person/") || path.hasPrefix("director/") || path.hasPrefix("person-name/") {
      return try await People.credits(path)
    }
    if path == "/popular/" {
      let result = try await Cinemeta.popular(index: index, genre: genre)
      self.index(result)
      if index == 1 && !result.items.isEmpty { persistShelf(result, path:path,term:term,genre:genre) }
      return result
    }
    if fixture { return try await primaryPage(path:path,term:term,index:index,genre:genre,force:force) }
    if path.hasPrefix("/actors/") || path.hasPrefix("/directors/") {
      return try await LookMovie.person(path)
    }
    let isLatest = term.isEmpty && (path == "/" || path.hasPrefix("/zanrai/"))
    let result: Shelf
    do {
      if isLatest {
        let fresh = await CatalogSelection.loadLatest(path:path,term:term,index:index,genre:genre)
        try Task.checkCancellation()
        guard !fresh.items.isEmpty else { throw Problem.missing }
        result = fresh
      } else {
        result = try await IndependentCatalog.page(path:path,term:term,index:index,genre:genre)
      }
    } catch {
      try Task.checkCancellation()
      if let genre {
        var items = try await Cinemeta.popular(index:index,genre:genre)
        let kind:Kind = path.hasPrefix("/serialai/") ? .shows : path.hasPrefix("/filmas/") ? .films : .all
        items.items = items.items.filter { kind.matches($0,genre:nil) }
        guard !items.items.isEmpty else { throw Problem.missing }
        result = items
      } else if path.hasPrefix("/serialai/") {
        var items = try await Cinemeta.popular(index:index,genre:nil)
        items.items = items.items.filter { $0.series }
        result = items
      } else {
        let films = path.hasPrefix("/filmas/")
        do {
          var items = try await Deadline.run(6) { try await LookMovie.page(term:term,index:index) }
          if films { items.items.removeAll { $0.series } }
          guard !items.items.isEmpty || !term.isEmpty else { throw Problem.missing }
          result = items
        } catch {
          try Task.checkCancellation()
          guard term.isEmpty else { throw error }
          var items = try await Cinemeta.popular(index:index,genre:nil)
          if films { items.items.removeAll { $0.series } }
          guard !items.items.isEmpty else { throw Problem.missing }
          result = items
        }
      }
    }
    try Task.checkCancellation()
    self.index(result)
    if index == 1 && !result.items.isEmpty { persistShelf(result,path:path,term:term,genre:genre) }
    return result
  }

  private func primaryPage(
    path: String = "/", term: String = "", index: Int = 1, genre: Link? = nil, force: Bool = false
  )
    async throws -> Shelf
  {
    if path == "/" && term.isEmpty && genre == nil && index > 1 {
      async let films = page(path: "/filmas/", index: index, force: force)
      async let shows = page(path: "/serialai/", index: index, force: force)
      let (a, b) = try await (films, shows)
      var seen = Set<String>()
      var items = [Work]()
      for i in 0..<max(a.items.count, b.items.count) {
        if i < a.items.count, seen.insert(a.items[i].id).inserted { items.append(a.items[i]) }
        if i < b.items.count, seen.insert(b.items[i].id).inserted { items.append(b.items[i]) }
      }
      let merged = Shelf(items: items, genres: a.genres + b.genres, more: a.more || b.more)
      self.index(merged)
      return merged
    }
    let result: Shelf = try await load(
      "list|\(path)|\(term)|\(index)", force: force, ttl: 180,
      makeURL: { CatalogRoute.page(origin: $0, path: path, query: term, index: index) }
    ) { html, final in
      if let genre {
        let slug = genre.path.split(separator: "/").last.map { String($0) } ?? ""
        let decoded = slug.removingPercentEncoding ?? slug
        let echo = (final.path.removingPercentEncoding ?? final.path)
          + "?" + (final.query?.removingPercentEncoding ?? final.query ?? "")
        guard !decoded.isEmpty,
          echo.contains("/zanrai/" + decoded) || echo.contains("_sft_genres=" + decoded)
            || echo.contains("genres=" + decoded)
        else { return nil }
      }
      let shelf = HTML.list(html, genre: genre, base: final)
      if !shelf.items.isEmpty { return shelf }
      if html.range(
        of: #"(?i)(nieko nerasta|no results|paieška nedavė|class=['"]no-results)"#,
        options: .regularExpression)
        != nil
      {
        return shelf
      }
      return nil
    }
    self.index(result)
    return result
  }
  private enum Answer:Sendable {
    case titles(MovieNames)
    case hits([Work])
    case unavailable
  }

  func smartSearch(_ term:String) -> AsyncStream<Shelf> {
    let (stream,sink) = AsyncStream<Shelf>.makeStream(bufferingPolicy:.bufferingNewest(1))
    let send = fetch
    let job = Task {
      let cleaned = MediaName(term)
      var titles = MovieNames(names:[cleaned.title],year:cleaned.year)
      var all = recentlyIndexed.values.filter { $0.listingURL != nil }
      var displayed = [Work]()
      await withTaskGroup(of:Answer.self) { group in
        func search(_ name:String,group:inout TaskGroup<Answer>) {
          for server in ViewingServer.native {
            if (server == .movy || server == .huraWatch) && name != cleaned.title && name != titles.en { continue }
            group.addTask {
              guard !Task.isCancelled else { return .unavailable }
              let base:URL
              switch server {
              case .lookMovie: return .hits((try? await LookMovie.search(name)) ?? [])
              case .movy: return .hits((try? await Movy.search(name)) ?? [])
              case .huraWatch: return .hits((try? await Hura.search(name)) ?? [])
              case .filmux: base = Filmux.home
              case .ziuri: base = Filmux.ziuri
              case .filmaiTO: base = Filmux.filmaiTO
              case .filmuxCC:
                let found = try? await Deadline.firstValid(Filmux.ccHosts) { home -> [Work] in
                  guard let url = Filmux.searchURL(name,at:home) else { throw Problem.missing }
                  let (html,final) = try await send(url)
                  guard Filmux.sameSite(final,home) else { throw Problem.page }
                  let items = IndependentCatalog.parse(html,at:final).items
                  guard !items.isEmpty else { throw Problem.missing }
                  return items
                }
                return .hits(found ?? [])
              case .auto, .sevenMovies, .cineLite: return .unavailable
              }
              guard let url = Filmux.searchURL(name,at:base),
                let (html,final) = try? await send(url), final.host == base.host else { return .unavailable }
              return .hits(IndependentCatalog.parse(html,at:final).items)
            }
          }
        }
        // Every provider contributes its cached/front-page listings even
        // when there is no text-search endpoint (ID-based players).
        group.addTask {
          let batch = await CataloguePool.all(kind:.all,genre:nil,force:false)
          return .hits(batch.items)
        }
        group.addTask { .titles(await TitleLookup.shared.names(cleaned.title,year:cleaned.year)) }
        group.addTask { .hits(await FilmIndex.search(cleaned.title)) }
        group.addTask { .hits(await Cinemeta.searchTitles(cleaned.title, series: false)) }
        group.addTask { .hits(await Cinemeta.searchTitles(cleaned.title, series: true)) }
        search(cleaned.title,group:&group)
        for await response in group {
          guard !Task.isCancelled else { group.cancelAll(); return }
          switch response {
          case .titles(let result):
            titles = result
            if let english = result.en, MediaName.key(english) != MediaName.key(cleaned.title) {
              group.addTask { .hits(await FilmIndex.search(english)) }
              group.addTask { .hits(await Cinemeta.searchTitles(english, series: false)) }
              group.addTask { .hits(await Cinemeta.searchTitles(english, series: true)) }
            }
            if let seed = SevenMovies.seed(result) {
              group.addTask { .hits(await SevenMovies.listed(seed)) }
            }
            for alias in result.names.dropFirst().prefix(3) where alias != cleaned.title {
              search(alias,group:&group)
            }
          case .hits(let rows): all += rows
          case .unavailable: continue
          }
          let shelf = MatchList.combine(all,titles:titles,year:cleaned.year)
          if displayed != shelf.items && !shelf.items.isEmpty {
            displayed = shelf.items
            sink.yield(shelf)
          }
        }
      }
      if displayed.isEmpty { sink.yield(Shelf(items:[],genres:[],more:false)) }
      sink.finish()
    }
    sink.onTermination = { _ in job.cancel() }
    return stream
  }

  nonisolated static func mergeSearch(_ base: Shelf, _ others: [Work]) -> Shelf {
    var items = [Work]()
    for work in base.items + others {
      let key = Set(Visi.titles(work).map(MediaName.key))
      guard !key.isEmpty else {
        if !items.contains(where: { $0.id == work.id }) { items.append(work) }
        continue
      }
      if let kept = items.firstIndex(where: { kept in
        kept.canMerge(with: work, allowMissingYear: true)
          && (!work.series || (kept.seasonNumber ?? 1) == (work.seasonNumber ?? 1))
      }) {
        items[kept] = items[kept].merged(with: work)
      } else {
        items.append(work)
      }
    }
    return Shelf(items: items, genres: base.genres, more: base.more)
  }

  nonisolated func peek(_ work: Work) -> Record? {
    guard let entry = memory.cache.object(forKey: work.id as NSString),
      Date().timeIntervalSince(entry.saved) < 300
    else { return nil }
    return entry.record.enriching(work)
  }

  func stored(_ work: Work) -> Record? {
    if let stored = peek(work) ?? read("record55|\(work.id)", Record.self)?.value.enriching(work) {
      return stored
    }
    guard var prior = read("detail|\(work.id)", Record.self)?.value else { return nil }
    prior.episodes = []
    return prior.enriching(work)
  }

  func details(_ work: Work, force: Bool = false) async throws -> Record {
    if fixture || !work.series { return try await rawDetails(work,force:force) }
    let guideTask = Task { await TitleDirectory.shared.entry(work) }
    let seed = Record(work:work,synopsis:work.summary ?? "",cast:[],episodes:[])
    let source:Record
    if work.path.hasPrefix("/serialai/guide-") {
      source = seed
    } else {
      do { source = try await rawDetails(work,force:force) }
      catch {
        try Task.checkCancellation()
        let verified = await Deadline.value(6) { await guideTask.value } ?? nil
        guard let verified, !verified.episodes.isEmpty else { throw error }
        return verified.apply(seed,seed:work)
      }
    }
    try Task.checkCancellation()
    // The guide enriches episodes/metadata, but must not hold the whole
    // details screen hostage: cap the extra wait once the source is ready.
    var checked = await Deadline.value(source.episodes.isEmpty ? 6 : 2) { await guideTask.value } ?? nil
    if checked == nil, let id = source.imdbID ?? source.work.imdbKey {
      var connected = work
      connected.imdbKey = id
      checked = await Deadline.value(3) { await TitleDirectory.shared.entry(connected) } ?? nil
    }
    return checked?.apply(source,seed:work) ?? source
  }

  private func rawDetails(_ work: Work, force: Bool = false) async throws -> Record {
    if !fixture && work.listingURL.map(CatalogRoute.live) != true {
      guard !work.path.hasPrefix("local/") else { throw Problem.missing }
      if let live = (work.otherListings ?? []).first(where: CatalogRoute.live) {
        var promoted = work
        promoted.listingURL = live
        return try await rawDetails(promoted, force: force)
      }
      var candidate:Work?
      for await row in smartSearch(work.showName) {
        if let match = row.items.first(where: { hit in
          hit.listingURL.map(CatalogRoute.live) == true && hit.series == work.series &&
          (!work.series || (hit.seasonNumber ?? 1) == (work.seasonNumber ?? 1)) &&
          (work.displayYear == nil || hit.displayYear == nil || hit.displayYear == work.displayYear) &&
          Visi.titles(hit).map(MediaName.key).contains(MediaName.key(work.showName))
        }) { candidate = match; if match.displayYear != nil { break } }
      }
      guard var candidate else {
        if let meta = await Cinemeta.record(work) { return meta }
        throw Problem.missing
      }
      candidate.poster = work.poster ?? candidate.poster
      do { return try await rawDetails(candidate,force:force) }
      catch {
        try Task.checkCancellation()
        if let meta = await Cinemeta.record(work) { return meta }
        throw error
      }
    }
    if !force, let record = peek(work) { return record }
    if let current = inFlight[work.id] { return try await current.value.enriching(work) }
    let task = Task {
      if let url = work.listingURL {
        let row:Record
        if LookMovie.valid(url) { row = try await LookMovie.details(work,url) }
        else if Movy.valid(url) { row = try await Movy.details(work,url) }
        else if SevenMovies.valid(url) { row = try await SevenMovies.details(work,url) }
        else if Hura.valid(url) { row = try await Hura.details(work,url) }
        else { row = try await IndependentCatalog.record(work,url) }
        store(row,"record55|\(work.id)")
        return row
      }
      return try await self.record(work, force: force)
    }
    inFlight[work.id] = task
    defer { inFlight[work.id] = nil }
    let result = try await task.value
    if result.hasRoutes {
      memory.cache.setObject(CachedRecord(result), forKey: work.id as NSString)
    }
    index(
      Shelf(items: [result.work] + (result.seasons ?? []), genres: result.work.genres, more: false))
    return result
  }

  func retryEpisode(_ work: Work, number: Int, replacing old: Episode?) async throws -> Episode {
    let result:Record
    if fixture { result = try await record(work, force:true, required:number, excluding:old) }
    else { result = try await details(work,force:true) }
    guard result.hasRoutes, let next = result.episodes.first(where: { $0.number == number }),
      next != old
    else { throw Problem.stream }
    memory.cache.setObject(CachedRecord(result), forKey: work.id as NSString)
    return next
  }

  private func record(
    _ work: Work, force: Bool, required: Int? = nil, excluding old: Episode? = nil
  ) async throws -> Record {
    try await load(
      "record55|\(work.id)", force: force, ttl: 300,
      makeURL: { CatalogRoute.page(origin: $0, path: work.path) }, complete: { $0.hasRoutes }
    ) { html, url in
      guard CatalogRoute.sameRecord(work.path, url.path) else { return nil }
      guard let result = HTML.detail(html, work: work, base: url) else { return nil }
      if let required {
        guard result.hasRoutes,
          result.episodes.contains(where: {
            $0.number == required && $0 != old
          })
        else { return nil }
      }
      return result
    }
  }

  func enrich(_ shelf:Shelf, budget:Double = 4.5) async -> Shelf {
    guard !fixture else { return shelf }
    var result = shelf
    let values = await facts(for:shelf.items,budget:budget)
    result.applyFacts(values)
    return result
  }

  // Throttle offscreen prefetching independently from user-initiated detail opens.
  private var warming = 0
  private var discovered = [String:(Date,TileFacts)]()
  func visibleFacts(_ work:Work) async -> TileFacts {
    if fixture || work.path.hasPrefix("local/") { return await tileFacts(for:work) }
    if let hit = discovered[work.id], hit.0 > Date() { return hit.1 }
    if let disk = read("card405|" + work.id,TileFacts.self), disk.fresh(7*86400),
       !work.withFacts(disk.value).needsCardData {
      discovered[work.id] = (Date().addingTimeInterval(10800), disk.value)
      return disk.value
    }
    while warming >= 7 && !Task.isCancelled {
      do { try await Task.sleep(for:.milliseconds(100)) } catch { break }
    }
    guard !Task.isCancelled else { return await tileFacts(for:work) }
    if let hit = discovered[work.id], hit.0 > Date() { return hit.1 }
    warming += 1
    defer { warming -= 1 }
    var item = peek(work)?.work ?? work
    var facts = await tileFacts(for:work)
    if let url = work.listingURL, !facts.complete, peek(work) == nil, ScreenMetadata.explicitID(work) == nil,
       CatalogRoute.live(url), !Movy.valid(url), !Hura.valid(url), !SevenMovies.valid(url),
       let row = try? await Deadline.run(1.7,{ try await self.rawDetails(work) }) {
      item = row.work
      facts = TileFacts(year:item.displayYear,country:item.country,genre:item.genres.first?.name,
                        original:item.originalName ?? row.original,youtube:row.youtubeIDs?.first,imdb:row.imdbID ?? item.imdbKey,score:item.score,age:item.age)
    }
    if let year = work.displayYear, let other = facts.year, year != other, !work.series {
      item = work
      facts = TileFacts(year:year,country:work.country,genre:work.genres.first?.name,original:work.originalName,imdb:work.imdbKey)
    }
    item.imdbKey = work.imdbKey ?? item.imdbKey ?? facts.imdb
    item.originalName = item.originalName ?? facts.original
    let candidate = item
    if !facts.complete, !Task.isCancelled,
       let match = try? await Deadline.run(2.4,{ await TitleDirectory.shared.entry(candidate) }) {
      facts.imdb = match.imdb
      facts.score = match.score ?? facts.score
      facts.country = match.country ?? facts.country
      facts.year = match.year ?? facts.year
      facts.original = match.name ?? facts.original
      facts.genre = facts.genre ?? match.genre
      facts.age = match.age ?? facts.age
      facts.poster = match.poster
      facts.release = match.release
    }
    if !Task.isCancelled {
      if facts.complete { store(facts,"card405|" + work.id) }
      if discovered.count >= 700 { discovered.removeAll(keepingCapacity:true) }
      discovered[work.id] = (Date().addingTimeInterval(facts.complete ? 10800 : 100),facts)
    }
    return facts
  }

  func tileFacts(for work: Work) async -> TileFacts {
    let entry = peek(work)
    let item = entry?.work ?? work
    return TileFacts(year:item.displayYear, country:item.country, genre:item.genres.first?.name,
      original:item.originalName ?? entry?.original, youtube:entry?.youtubeIDs?.first, imdb:item.imdbKey ?? entry?.imdbID,score:item.score,age:item.age)
  }

  // The initial paint only waits for fast answers. The deadline is
  // shared by all cards so one slow host cannot hold the feed indefinitely.
  func facts(for works:[Work], budget:Double = 4.5) async -> [String:TileFacts] {
    var values = [String:TileFacts]()
    var pending = [Work]()
    var seen = Set<String>()
    for work in works where work.needsCardData && seen.insert(work.id).inserted {
      if let hit = discovered[work.id], hit.0 > Date() { values[work.id] = hit.1 }
      else if let disk = read("card405|" + work.id,TileFacts.self), disk.fresh(7*86400),
              !work.withFacts(disk.value).needsCardData {
        values[work.id] = disk.value
        discovered[work.id] = (Date().addingTimeInterval(10800), disk.value)
      } else { pending.append(work) }
    }
    guard !pending.isEmpty else { return values }
    let due = Date().addingTimeInterval(budget)
    let jobs = pending
    return await withTaskGroup(of:(String,TileFacts?).self) { group in
      var cursor = 0
      func schedule(_ work:Work) {
        group.addTask {
          let left = due.timeIntervalSinceNow
          guard left > 0, !Task.isCancelled else { return (work.id,nil) }
          let value = await Deadline.value(left) { await self.visibleFacts(work) }
          return (work.id,value)
        }
      }
      while cursor < min(8,jobs.count) { schedule(jobs[cursor]); cursor += 1 }
      for await (key,value) in group {
        if let value { values[key] = value }
        if Task.isCancelled { group.cancelAll(); break }
        if cursor < jobs.count && Date() < due { schedule(jobs[cursor]); cursor += 1 }
      }
      return values
    }
  }

  func prefetch(_ work: Work) {
    guard peek(work) == nil, inFlight[work.id] == nil else { return }
    Task(priority: .utility) { _ = try? await details(work) }
  }


}

struct TileFacts: Sendable, Codable {
  var year: String?
  var country: String?
  var genre: String?
  var original: String?
  var youtube: String?
  var imdb: String? = nil
  var poster: URL? = nil
  var release: String? = nil
  var score:String? = nil
  var age:String? = nil
  var complete: Bool {
    year != nil && country != nil && genre != nil && score != nil && age != nil
  }
  static func short(_ name: String) -> String {
    let first = name.split(separator: ",").first.map {
      $0.trimmingCharacters(in: .whitespaces)
    } ?? name
    switch first {
    case "Jungtinės Amerikos Valstijos", "United States of America", "United States", "USA":
      return "JAV"
    case "Jungtinė Karalystė", "United Kingdom", "Great Britain":
      return "JK"
    case "Pietų Korėja", "South Korea", "Korea, Republic of":
      return "P. Korėja"
    default:
      return countrySlug("x-"+SeasonTitle.key(first)) ?? first
    }
  }
  static func countryName(in object: [String: Any]) -> String? {
    let keys: Set<String> = ["country", "countries", "salis", "šalis", "country_of_origin",
      "origin_country", "countryoforigin", "dt_country", "film_country"]
    func value(_ raw: Any?) -> String? {
      if let text = raw as? String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
      }
      if let list = raw as? [Any] {
        let names = list.compactMap { value($0) }
        return names.isEmpty ? nil : names.joined(separator: ", ")
      }
      if let dict = raw as? [String: Any] {
        return value(dict["name"]) ?? value(dict["title"]) ?? value(dict["label"])
      }
      return nil
    }
    func search(_ dict: [String: Any], depth: Int) -> String? {
      for (key, raw) in dict where keys.contains(key.lowercased()) {
        if let found = value(raw) { return found }
      }
      guard depth < 2 else { return nil }
      for raw in dict.values {
        if let nested = raw as? [String: Any], let found = search(nested, depth: depth + 1) {
          return found
        }
      }
      return nil
    }
    return search(object, depth: 0)
  }

  static func countrySlug(_ className: String) -> String? {
    let slug = className.split(separator: "-").dropFirst().joined(separator: "-")
    let names = [
      "jav": "JAV", "usa": "JAV", "united-states": "JAV", "united-states-of-america": "JAV",
      "jungtines-amerikos-valstijos": "JAV", "jk": "JK", "united-kingdom": "JK",
      "jungtine-karalyste": "JK", "lietuva": "Lietuva", "lithuania": "Lietuva",
      "prancuzija": "Prancūzija", "france": "Prancūzija", "vokietija": "Vokietija",
      "germany": "Vokietija", "italija": "Italija", "italy": "Italija",
      "ispanija": "Ispanija", "spain": "Ispanija", "kanada": "Kanada", "canada": "Kanada",
      "australija": "Australija", "australia": "Australija", "japonija": "Japonija",
      "japan": "Japonija", "pietu-koreja": "P. Korėja", "south-korea": "P. Korėja",
      "indija": "Indija", "india": "Indija", "kinija": "Kinija", "china": "Kinija",
      "rusija": "Rusija", "russia": "Rusija", "ukraina": "Ukraina", "ukraine": "Ukraina",
      "lenkija": "Lenkija", "poland": "Lenkija", "latvija": "Latvija", "latvia": "Latvija",
      "estija": "Estija", "estonia": "Estija", "svedija": "Švedija", "sweden": "Švedija",
      "norvegija": "Norvegija", "norway": "Norvegija", "danija": "Danija", "denmark": "Danija",
      "suomija": "Suomija", "finland": "Suomija", "airija": "Airija", "ireland": "Airija",
      "naujoji-zelandija": "N. Zelandija", "new-zealand": "N. Zelandija",
      "meksika": "Meksika", "mexico": "Meksika", "brazilija": "Brazilija", "brazil": "Brazilija",
      "belgija": "Belgija", "belgium": "Belgija", "olandija": "Nyderlandai",
      "netherlands": "Nyderlandai", "nydrelandai": "Nyderlandai", "sveicarija": "Šveicarija",
      "switzerland": "Šveicarija", "austrija": "Austrija", "austria": "Austrija",
      "cekija": "Čekija", "czech-republic": "Čekija", "czechia": "Čekija",
      "slovakija": "Slovakija", "slovakia": "Slovakija", "vengrija": "Vengrija",
      "hungary": "Vengrija", "rumunija": "Rumunija", "romania": "Rumunija",
      "bulgarija": "Bulgarija", "bulgaria": "Bulgarija", "kroatija": "Kroatija",
      "croatia": "Kroatija", "serbija": "Serbija", "serbia": "Serbija",
      "graikija": "Graikija", "greece": "Graikija", "turkija": "Turkija",
      "turkey": "Turkija", "turkiye": "Turkija", "izraelis": "Izraelis", "israel": "Izraelis",
      "egiptas": "Egiptas", "egypt": "Egiptas", "pietu-afrika": "P. Afrika",
      "south-africa": "P. Afrika", "argentina": "Argentina", "cile": "Čilė", "chile": "Čilė",
      "kolumbija": "Kolumbija", "colombia": "Kolumbija", "peru": "Peru",
      "tailandas": "Tailandas", "thailand": "Tailandas", "vietnamas": "Vietnamas",
      "vietnam": "Vietnamas", "indonezija": "Indonezija", "indonesia": "Indonezija",
      "filipinai": "Filipinai", "philippines": "Filipinai", "malaizija": "Malaizija",
      "malaysia": "Malaizija", "singapuras": "Singapūras", "singapore": "Singapūras",
      "taivanas": "Taivanas", "taiwan": "Taivanas", "hongkongas": "Honkongas",
      "hong-kong": "Honkongas", "baltarusija": "Baltarusija", "belarus": "Baltarusija",
      "kazachstanas": "Kazachstanas", "kazakhstan": "Kazachstanas", "gruzija": "Gruzija",
      "georgia": "Gruzija", "armenija": "Armėnija", "armenia": "Armėnija",
      "azerbaidzanas": "Azerbaidžanas", "azerbaijan": "Azerbaidžanas", "moldova": "Moldova",
      "albanija": "Albanija", "albania": "Albanija", "bosnija": "Bosnija",
      "bosnia-and-herzegovina": "Bosnija", "slovenija": "Slovėnija", "slovenia": "Slovėnija",
      "juodkalnija": "Juodkalnija", "montenegro": "Juodkalnija", "makedonija": "Š. Makedonija",
      "north-macedonia": "Š. Makedonija", "islandija": "Islandija", "iceland": "Islandija",
      "liuksemburgas": "Liuksemburgas", "luxembourg": "Liuksemburgas", "malta": "Malta",
      "kipras": "Kipras", "cyprus": "Kipras", "portugalija": "Portugalija",
      "portugal": "Portugalija", "siaures-koreja": "Š. Korėja", "north-korea": "Š. Korėja",
      "iran": "Iranas", "iranas": "Iranas", "irakas": "Irakas", "iraq": "Irakas",
      "libanas": "Libanas", "lebanon": "Libanas", "marokas": "Marokas", "morocco": "Marokas",
      "tunesas": "Tunisas", "tunisia": "Tunisas", "alzyras": "Alžyras", "algeria": "Alžyras",
      "nigerija": "Nigerija", "nigeria": "Nigerija", "kenija": "Kenija", "kenya": "Kenija",
      "pakistanas": "Pakistanas", "pakistan": "Pakistanas", "bangladesas": "Bangladešas",
      "bangladesh": "Bangladešas", "sri-lanka": "Šri Lanka", "nepalas": "Nepalas",
      "nepal": "Nepalas", "mongolija": "Mongolija", "mongolia": "Mongolija",
      "kuba": "Kuba", "cuba": "Kuba", "venesuela": "Venesuela", "venezuela": "Venesuela",
      "urugvajus": "Urugvajus", "uruguay": "Urugvajus", "paragvajus": "Paragvajus",
      "paraguay": "Paragvajus", "bolivija": "Bolivija", "bolivia": "Bolivija",
      "ekvadoras": "Ekvadoras", "ecuador": "Ekvadoras", "dominikos-respublika": "Dominika",
      "dominican-republic": "Dominika", "puerto-rikas": "Puerto Rikas",
      "puerto-rico": "Puerto Rikas", "jamaika": "Jamaika", "jamaica": "Jamaika",
    ]
    return names[slug]
  }

  static func category(_ name: String) -> Link? {
    if let canonical = Link.catalogGenres.first(where: { $0.name == name }) { return canonical }
    guard let slug = genres.first(where: { $0.value == name })?.key else { return nil }
    return Link(path: "/zanrai/" + slug, name: name)
  }
  static let genres = [
    "animaciniai": "Animaciniai", "dokumentika": "Dokumentiniai", "dokumentiniai": "Dokumentiniai",
    "dramos": "Dramos", "fantastiniai": "Fantastiniai", "istoriniai": "Istoriniai",
    "kariniai": "Kariniai", "komedijos": "Komedijos", "kriminaliniai": "Kriminaliniai",
    "mistiniai": "Mistiniai", "moksliniai": "Moksliniai", "muzikiniai": "Muzikiniai",
    "nuotykiai": "Nuotykiai", "romantiniai": "Romantiniai", "seimai": "Šeimai",
    "siaubo": "Siaubo", "sportas": "Sportas", "trileriai": "Trileriai",
    "veiksmo": "Veiksmo", "vesternai": "Vesternai",
  ]
}
