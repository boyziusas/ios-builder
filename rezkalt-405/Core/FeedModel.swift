import Foundation
import Observation

struct BrowseIndex: Sendable {
  var shelf = Shelf(items: [], genres: [], more: false)
  var cards = [Work]()
  var movies = [Work]()
  var series = [Work]()
  var hero = [Work]()
  var picks = [Work]()
  var homeGrid = [Work]()
  private var known = Set<String>()
  private var paths = Set<String>()

  nonisolated static func including(_ batch: Shelf, prior: BrowseIndex?, genre: Link?, home: Bool) async -> BrowseIndex {
    var output = prior ?? BrowseIndex()
    let oldCount = output.cards.count
    for var work in batch.items {
      if let existing = output.cards.firstIndex(where: { $0.id == work.id || $0.canMerge(with: work) }) {
        let merged = output.cards[existing].merged(with: work)
        output.cards[existing] = merged
        if let shelfIndex = output.shelf.items.firstIndex(where: { $0.id == merged.id }) {
          output.shelf.items[shelfIndex] = merged
        }
        continue
      }
      guard output.paths.insert(work.id).inserted else { continue }
      if let genre,
        !work.genres.contains(where: { $0.path == genre.path || $0.genreKey == genre.genreKey })
      {
        work.genres.append(genre)
      }
      output.shelf.items.append(work)
      guard output.known.insert(work.cardID).inserted else { continue }
      output.cards.append(work)
    }
    // Mirrors found after the first page must also reach the filtered views.
    output.movies = output.cards.filter { !$0.series }
    output.series = output.cards.filter(\.series)
    output.shelf.more = batch.more
    var ids = Set(output.shelf.genres.map(\.id))
    output.shelf.genres += batch.genres.filter { ids.insert($0.id).inserted }
    if prior == nil && home {
      let featured = output.cards.filter(\.featured)
      output.hero = Array((featured.isEmpty ? output.cards : featured).prefix(min(6, max(1, output.cards.count / 3))))
      let blocked = Set(output.hero.map(\.cardID))
      output.picks = Array(output.cards.filter { !blocked.contains($0.cardID) && $0.poster != nil }.sorted {
        ($0.ratingFraction ?? 0) > ($1.ratingFraction ?? 0)
      }.prefix(10))
    }
    if !output.hero.isEmpty {
      let promoted = Set(output.hero.map(\.id))
      for item in output.cards.dropFirst(oldCount) {
        // No poster, no grey tile: posterless cards stay out of the grid
        // until enrichment gives them artwork.
        if !promoted.contains(item.id), item.poster != nil { output.homeGrid.append(item) }
      }
    } else {
      output.homeGrid = output.cards.filter { $0.poster != nil }
    }
    let merged = Dictionary(output.cards.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
    output.homeGrid = output.homeGrid.map { merged[$0.id] ?? $0 }
    return output
  }

  mutating func applyFacts(_ facts: [String:TileFacts]) {
    func merge(_ items: inout [Work]) {
      for index in items.indices {
        guard let data = facts[items[index].id] else { continue }
        items[index] = items[index].withFacts(data)
      }
    }
    merge(&shelf.items)
    merge(&cards)
    merge(&movies)
    merge(&series)
    merge(&hero)
    merge(&picks)
    merge(&homeGrid)
  }

  func items(_ kind: Kind) -> [Work] {
    switch kind {
    case .all: return cards
    case .films: return movies
    case .shows: return series
    case .popular: return cards
    }
  }
}

extension Work {
  var needsCardData: Bool {
    !path.hasPrefix("local/") && (displayYear == nil || country?.isEmpty != false || genres.isEmpty
      || FilmIndex.rating(score) == nil || Publication.certificate(age) == nil)
  }
  func withFacts(_ facts:TileFacts?) -> Work {
    guard let facts else { return self }
    if !series, let expected = displayYear, let actual = facts.year, expected != actual { return self }
    if let id = imdbKey, let found = facts.imdb, id != found { return self }
    var item = self
    if displayYear == nil { item.year = facts.year }
    if country?.isEmpty != false { item.country = facts.country.map(TileFacts.short) }
    if genres.isEmpty, let genre = facts.genre,
       let tag = TileFacts.category(genre) ?? Cinemeta.category(genre) { item.genres = [tag] }
    if originalName?.isEmpty != false { item.originalName = facts.original }
    item.imdbKey = imdbKey ?? facts.imdb
    item.score = FilmIndex.rating(facts.score) ?? FilmIndex.rating(item.score) ?? item.score
    item.age = Publication.preferred([facts.age, item.age])
    item.release = release ?? facts.release
    item.poster = poster ?? facts.poster
    return item
  }
}

extension Shelf {
  // Preserve every exact genre link (including provider paths) while refreshing
  // a matching card. Rebuilding the first link from its display text loses its route.
  mutating func keepFacts(from previous:Shelf) {
    var values = [String:Work]()
    for row in previous.items { values[row.id] = row }
    for i in items.indices where items[i].needsCardData {
      var fresh = items[i]
      guard let old = values[fresh.id], old.series == fresh.series else { continue }
      if let mine = fresh.imdbKey, let other = old.imdbKey, mine != other { continue }
      if let mine = fresh.tmdbKey, let other = old.tmdbKey, mine != other { continue }
      if let mine = fresh.displayYear, let other = old.displayYear, mine != other { continue }
      if fresh.genres.isEmpty { fresh.genres = old.genres }
      if fresh.country?.isEmpty != false { fresh.country = old.country }
      if fresh.displayYear == nil { fresh.year = old.year }
      fresh.originalName = fresh.originalName ?? old.originalName
      fresh.release = fresh.release ?? old.release
      fresh.imdbKey = fresh.imdbKey ?? old.imdbKey
      fresh.score = fresh.score ?? old.score
      fresh.age = fresh.age ?? old.age
      fresh.kinoScore = fresh.kinoScore ?? old.kinoScore
      fresh.poster = fresh.poster ?? old.poster
      items[i] = fresh
    }
  }

  mutating func applyFacts(_ facts: [String:TileFacts]) {
    for index in items.indices {
      items[index] = items[index].withFacts(facts[items[index].id])
    }
  }
}

@MainActor
@Observable
final class Feed {
  private let catalog: Catalog
  init(catalog: Catalog = .shared) { self.catalog = catalog }
  private var index = BrowseIndex()
  var shelf: Shelf { index.shelf }
  var cards: [Work] { index.cards }
  var loading = false
  var issue: Problem?
  var page = 0
  var tags = Link.catalogGenres
  private(set) var hero = [Work]()
  private(set) var picks = [Work]()
  private var request = UUID()
  @ObservationIgnored private var warmup:Task<Void,Never>?
  private(set) var posterRevision = 0
  private var failedPage = 1
  private var path = "/"
  private var term = ""
  private var genre: Link?
  @MainActor private static var searchCache = [String: Shelf]()
  static func clearSearchCache() { searchCache.removeAll() }

  func visible(_ kind: Kind, genre filter: Link?, shelf: Bool? = nil) -> [Work] {
    if let shelf, path == "/", term.isEmpty, kind == .all && filter == nil && genre == nil {
      return shelf ? index.cards : index.homeGrid
    }
    guard filter?.id != genre?.id else { return index.items(kind) }
    return index.items(kind).filter { kind.matches($0, genre: filter) }
  }

  func prepare(term: String) {
    if self.term != term {
      request = UUID()
      page = 0
      // Repeat searches paint instantly from cache while refreshing.
      if let cached = Self.searchCache[term.lowercased()], !cached.items.isEmpty {
        index = BrowseIndex()
        Task { @MainActor in
          let ready = await BrowseIndex.including(cached, prior: nil, genre: nil, home: false)
          if self.term == term, self.page == 0 { self.index = ready }
        }
      } else {
        index = BrowseIndex()
      }
    }
    self.term = term
    issue = nil
    loading = !term.isEmpty
  }

  func open(path: String = "/", term: String = "", genre: Link? = nil, force: Bool = false) async {
    guard !Task.isCancelled else { return }
    let changed = self.path != path || self.term != term || self.genre != genre
    if !changed && !force && page > 0 && issue == nil && !cards.isEmpty && !loading { return }
    let marker = UUID()
    warmup?.cancel()
    request = marker
    if changed { page = 0 }
    self.path = path
    self.term = term
    self.genre = genre
    issue = nil
    loading = true
    if !term.isEmpty, catalog === Catalog.shared {
      defer { if marker == request { loading = false } }
      // Surname/name search: a matching person's filmography is merged into
      // the results, so "Ortega" finds Jenna Ortega's titles immediately
      // instead of black tiles and "Nieko nerasta".
      // Person filmography races in parallel and merges when it lands;
      // it never blocks the first search results (111 waited up to 4s).
      async let personTask = (try? await Deadline.run(14) {
        await Self.personResults(term)
      }) ?? []
      let stream = await catalog.smartSearch(term)
      var lastResult: Shelf?
      for await result in stream {
        guard marker == request, !Task.isCancelled else { return }
        lastResult = result
        let updated = await BrowseIndex.including(result,prior:nil,genre:nil,home:false)
        guard marker == request, !Task.isCancelled else { return }
        if !updated.cards.isEmpty || index.cards.isEmpty { index = updated }
        page = 1
      }
      if let result = lastResult, !result.items.isEmpty {
        if Self.searchCache.count >= 60 { Self.searchCache.removeAll(keepingCapacity: true) }
        Self.searchCache[term.lowercased()] = result
      }
      if let result = lastResult {
        let facts = await catalog.facts(for:result.items)
        guard marker == request, !Task.isCancelled else { return }
        index.applyFacts(facts)
      }
      let personItems = await personTask
      guard marker == request, !Task.isCancelled, !personItems.isEmpty else { return }
      let base = lastResult ?? Shelf(items: [], genres: [], more: false)
      let merged = await catalog.enrich(Catalog.mergeSearch(base, personItems))
      let updated = await BrowseIndex.including(merged,prior:nil,genre:nil,home:false)
      guard marker == request, !Task.isCancelled, !updated.cards.isEmpty else { return }
      index = updated
      page = 1
      return
    }
    let isHomeRoot = path == "/" && term.isEmpty && genre == nil && catalog === Catalog.shared
    if isHomeRoot && shelf.items.isEmpty, let fast = await catalog.snapshotHome36(),
       marker == request && !Task.isCancelled {
      await update(fast, index: 1, marker: marker, cached:true)
    }
    async let snapshot = catalog.snapshot(path: path, term: term, genre:genre)
    async let tagList = catalog.knownTags()
    let cached = await snapshot
    guard marker == request && !Task.isCancelled else { if marker == request { loading = false }; return }
    if let cached, changed || shelf.items.isEmpty || (isHomeRoot && cached.items.count > shelf.items.count) {
      await update(cached, index: 1, marker: marker, cached:true)
    } else if changed && cached == nil && shelf.items.isEmpty {
      index = BrowseIndex(); hero = []; picks = []
    }
    let incoming = await tagList
    guard marker == request else { return }
    if Task.isCancelled { loading = false; return }
    collect(incoming)
    if let genre { collect([genre]) }
    let refreshed = await fetch(marker, index: 1, force: force || cached != nil)
    if refreshed && force && marker == request { posterRevision &+= 1 }
  }

  private func collect(_ incoming: [Link]) {
    var merged = tags
    for tag in incoming {
      if let i = merged.firstIndex(where: { $0.path == tag.path || $0.name == tag.name }) {
        merged[i] = tag
      } else {
        merged.append(tag)
      }
    }
    if merged != tags { tags = merged }
  }

  private func update(_ shelf: Shelf, index number: Int, marker: UUID, cached:Bool = false) async {
    var next = shelf
    if !cached {
      if number == 1 { next.keepFacts(from:index.shelf) }
      next = await catalog.enrich(next,budget: number == 1 ? 0.32 : 0.6)
    }
    guard marker == request, !Task.isCancelled else { return }
    let home = term.isEmpty && number == 1 && path == "/" && genre == nil
    let ready = await BrowseIndex.including(next, prior: number > 1 ? index : nil, genre: genre, home: home)
    guard marker == request, !Task.isCancelled else { return }
    index = ready
    page = number
    collect(next.genres)
    if home {
      if hero != ready.hero { hero = ready.hero }
      if picks != ready.picks { picks = ready.picks }
    }
    if cached { return }
    if number == 1 && term.isEmpty && catalog === Catalog.shared {
      await catalog.persistShelf(ready.shelf,path:path,term:term,genre:genre)
      if home { await catalog.persistHome36(ready.shelf) }
    }
    // A slow first batch must never starve later offscreen cards. Continue
    // missing groups in the background without any scroll or view callback.
    let remaining = next.items.filter(\.needsCardData)
    guard catalog === Catalog.shared, !remaining.isEmpty else { return }
    let job = Task(priority:.utility) { [weak self, catalog] in
      for start in stride(from:0,to:remaining.count,by:6) {
        guard self?.request == marker, !Task.isCancelled else { break }
        let batch = Array(remaining[start..<min(start+6,remaining.count)])
        let data = await catalog.facts(for:batch)
        guard let self, self.request == marker, !Task.isCancelled else { break }
        if data.isEmpty { continue }
        self.index.applyFacts(data)
        if home {
          self.picks = self.index.picks
          self.hero = self.index.hero
        }
      }
      if number == 1, let self, self.page == 1, self.term.isEmpty, self.request == marker, !Task.isCancelled {
        await catalog.persistShelf(self.index.shelf,path:self.path,term:self.term,genre:self.genre)
        if home { await catalog.persistHome36(self.index.shelf) }
      }
    }
    if number == 1 { warmup = job }
  }

  @discardableResult private func fetch(_ marker: UUID, index: Int, force: Bool) async -> Bool {
    defer { if marker == request { loading = false } }
    let aggregate = catalog === Catalog.shared && index == 1 && term.isEmpty &&
      (path == "/" || path.hasPrefix("/zanrai/") || path.hasPrefix("/serialai/") || path.hasPrefix("/filmas/"))
    let kind:Kind = path.hasPrefix("/serialai/") ? .shows : path.hasPrefix("/filmas/") ? .films : .all
    let filter = genre
    let additions:Task<Shelf,Never>? = aggregate ? Task(priority:.utility) {
      await CataloguePool.all(kind:kind,genre:filter,force:force)
    } : nil
    // NOTE: additions is deliberately not cancelled on return: the
    // aggregate appends late in its own task (see below) and must not
    // hold `loading` or first paint. Marker checks discard stale work.
    do {
      var next:Shelf
      do {
        next = try await catalog.page(path: path, term: term, index: index, genre: genre, force: force)
      } catch {
        guard let extra = await additions?.value, !extra.items.isEmpty else { throw error }
        next = extra
        next.more = true
      }
      guard request == marker, !Task.isCancelled else { return false }
      await update(next, index: index, marker: marker)
      // First usable result is already visible and `loading` clears when
      // this function returns. Append late catalogues once, in source
      // order, in a detached task so the aggregate (up to ~4s) never
      // blocks first paint or holds the spinner. Posterless rows stay
      // out of the grid (BrowseIndex filter), as before.
      if let additions {
        let nextItems = next.items
        let home = term.isEmpty && index == 1 && path == "/" && genre == nil
        Task(priority: .utility) { [weak self] in
          let extra = await additions.value
          guard let self, self.request == marker,
                !extra.items.isEmpty, extra.items != nextItems else { return }
          var expanded = self.index.shelf
          var known = Set(expanded.items.map(\.id))
          expanded.items += extra.items.filter { known.insert($0.id).inserted }
          expanded.genres += extra.genres
          guard self.request == marker else { return }
          let ready = await BrowseIndex.including(expanded, prior: self.index, genre: self.genre, home: home)
          guard self.request == marker else { return }
          self.index = ready
          if home {
            if self.hero != ready.hero { self.hero = ready.hero }
            if self.picks != ready.picks { self.picks = ready.picks }
          }
        }
      }
      guard request == marker, !Task.isCancelled else { return false }
      issue = nil
      if index == 1 && term.isEmpty && next.genres.isEmpty && path == "/" {
        Task { await self.loadGenres(marker) }
      }
      return true
    } catch {
      if request == marker && !Task.isCancelled {
        let reason = Problem.classify(error)
        if reason == .missing && index > 1 {
          self.index.shelf.more = false
          issue = nil
        } else {
          failedPage = index
          issue = reason
        }
      }
      return false
    }
  }

  private func loadGenres(_ marker: UUID) async {
    guard let extra = try? await catalog.page(index: 2), marker == request else { return }
    collect(extra.genres)
  }

  func next(kind: Kind = .all, genre filter: Link? = nil, shelf shelfMode: Bool? = nil) async {
    if let filter, filter.genreKey != genre?.genreKey { return }
    guard shelf.more && !loading && issue == nil && page > 0 && !Task.isCancelled else { return }
    let marker = request
    loading = true
    issue = nil
    let target = visible(kind, genre: filter, shelf: shelfMode).count
    var stale = 0
    for _ in 0..<8 {
      let shelfBefore = shelf.items.count
      loading = true
      guard await fetch(marker, index: page + 1, force: false), marker == request else { break }
      if visible(kind, genre: filter, shelf: shelfMode).count > target { break }
      if !shelf.more { break }
      if shelf.items.count == shelfBefore {
        stale += 1
        if stale >= 3 { index.shelf.more = false; break }
      } else { stale = 0 }
    }
    if marker == request { loading = false }
  }

  private static func personResults(_ term: String) async -> [Work] {
    let tokens = MediaName.key(term).split(separator: "-").map { String($0) }
    guard !tokens.isEmpty, tokens.count <= 3 else { return [] }
    let people = await People.suggest(term)
    guard let person = people.first(where: { candidate in
      let parts = MediaName.key(candidate.name).split(separator: "-").map { String($0) }
      return tokens.allSatisfy { parts.contains($0) }
        && (tokens.count > 1 || parts.first == tokens.first || parts.last == tokens.first)
    }) else { return [] }
    return (try? await People.credits(person.path))?.items ?? []
  }

  func retry() async {
    guard !loading else { return }
    loading = true
    posterRevision &+= 1
    await fetch(request, index: failedPage, force: true)
  }
}
