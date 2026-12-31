import Foundation

enum SeasonTitle {
  private static let suffix = try! NSRegularExpression(
    pattern:
      #"(?i)(?:[\s:–—-]+|\s*[\[(])(?:(\d{1,3})(?:[- ]?(?:as|asis))?\s*(?:sezonas|season|сезон)|(?:sezonas|season|сезон)\s*(\d{1,3})|s(\d{1,3})(?:e\d{1,4})?)(?:[\])])?(?:[\s:–—,-]+(?:online|(?:\d{1,4}\s*(?:serija|episode))|(?:serija|episode)\s*\d{1,4}))*\s*$"#
  )
  private static let pathSuffix = try! NSRegularExpression(
    pattern:
      #"(?i)-(?:([0-9]{1,3})(?:-as|-asis)?-(?:sezonas|season)|(?:sezonas|season)-([0-9]{1,3})|s([0-9]{1,3}))(?:-online)?(?:-\d+)?/?$"#
  )

  static func parse(_ raw: String, path: Bool = false) -> (title: String, number: Int?) {
    let index = (path ? "#" + raw : "." + raw) as NSString
    if let hit = cache.object(forKey: index) { return (hit.title, hit.number) }
    let value = match(raw, path: path)
    cache.setObject(CachedName(value.0, value.1), forKey: index)
    return value
  }

  private final class CachedName: NSObject {
    let title: String
    let number: Int?
    init(_ title: String, _ number: Int?) { self.title = title; self.number = number }
  }
  private static let cache: NSCache<NSString, CachedName> = {
    let cache = NSCache<NSString, CachedName>()
    cache.countLimit = 2000
    return cache
  }()

  private static func match(_ raw: String, path: Bool) -> (String, Int?) {
    let regex = path ? pathSuffix : suffix
    guard let hit = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
      let matched = Range(hit.range, in: raw)
    else { return (raw, nil) }
    let name = String(raw[..<matched.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return (raw, nil) }
    for i in 1..<hit.numberOfRanges {
      if let range = Range(hit.range(at: i), in: raw), let n = Int(raw[range]) { return (name, n) }
    }
    return (raw, nil)
  }

  static func key(_ value: String) -> String {
    value.folding(
      options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "lt_LT")
    )
    .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(
      separator: "-")
  }
}

extension Work {
  var seasonNumber: Int? {
    guard series else { return nil }
    return SeasonTitle.parse(title).number ?? SeasonTitle.parse(path, path: true).number
      ?? originalName.flatMap { SeasonTitle.parse($0).number }
  }
  var showName: String {
    let first = title.split(separator: "/").first.map { String($0) } ?? title
    let clean = first.trimmingCharacters(in: .whitespacesAndNewlines)
    return series ? SeasonTitle.parse(clean).title : clean
  }

  var cardID: String {
    guard series else { return id }
    let name = SeasonTitle.key(showName)
    return name.isEmpty ? id : "show|" + name
  }

  /// Semantic identity across providers. cardID stays stable for
  /// history/downloads; this key is only for de-duplicating shelves.
  var canonicalKey: String {
    let kind = series ? "show" : "film"
    if let imdbKey, imdbKey.hasPrefix("tt") { return kind + "|imdb|" + imdbKey }
    if let tmdbKey, !tmdbKey.isEmpty { return kind + "|tmdb|" + tmdbKey }
    let name = SeasonTitle.key(series ? showName : (originalName ?? showName))
    if !name.isEmpty, let displayYear {
      return kind + "|title|" + name + "|" + displayYear
    }
    return kind + "|path|" + id
  }

  func canMerge(with other: Work, allowMissingYear: Bool = false) -> Bool {
    guard series == other.series else { return false }
    if let a = imdbKey, let b = other.imdbKey, a != b { return false }
    if let a = tmdbKey, let b = other.tmdbKey, a != b { return false }
    if series, (seasonNumber ?? 1) != (other.seasonNumber ?? 1),
       seasonNumber != nil, other.seasonNumber != nil { return false }
    if !series, let a = displayYear, let b = other.displayYear, a != b { return false }
    if canonicalKey == other.canonicalKey { return true }
    let mine = Set(Visi.titles(self).map(MediaName.key)).subtracting([""])
    let theirs = Set(Visi.titles(other).map(MediaName.key)).subtracting([""])
    guard !mine.isDisjoint(with: theirs) else { return false }
    // Title-only merge needs a second signal: same year, or a shared
    // verified ID (handled above). Missing year on both sides is not enough
    // for generic titles, but identical poster/host listing is.
    if let a = displayYear, let b = other.displayYear { return a == b }
    if series { return SeasonTitle.key(showName) == SeasonTitle.key(other.showName) }
    if let a = poster, let b = other.poster, a == b { return true }
    // Search results for one query: exact title + type with one year missing
    // is the same work; browse shelves stay strict to avoid false merges.
    if allowMissingYear { return true }
    return displayYear != nil && other.displayYear != nil
  }

  func merged(with other: Work) -> Work {
    // A series card represents one season. Never combine episode links across seasons.
    if series, let a = seasonNumber, let b = other.seasonNumber, a != b { return self }
    var item = self
    if item.listingURL == nil { item.listingURL = other.listingURL }
    var links = item.otherListings ?? []
    for url in [other.listingURL].compactMap({ $0 }) + (other.otherListings ?? [])
    where url != item.listingURL && !links.contains(url) {
      links.append(url)
    }
    if !links.isEmpty { item.otherListings = links }
    item.lithuanianName = item.lithuanianName ?? other.lithuanianName
    item.imdbKey = item.imdbKey ?? other.imdbKey
    item.tmdbKey = item.tmdbKey ?? other.tmdbKey
    item.score = item.score ?? other.score
    item.kinoScore = item.kinoScore ?? other.kinoScore
    item.votes = item.votes ?? other.votes
    item.poster = item.poster ?? other.poster
    item.year = item.year ?? other.year
    item.release = item.release ?? other.release
    if item.genres.isEmpty { item.genres = other.genres }
    item.runtime = item.runtime ?? other.runtime
    item.age = item.age ?? other.age
    item.country = item.country ?? other.country
    item.originalName = item.originalName ?? other.originalName
    item.englishName = item.englishName ?? other.englishName
    item.russianName = item.russianName ?? other.russianName
    if (item.summary ?? "").isEmpty { item.summary = other.summary }
    item.source = item.source ?? other.source
    var names = item.searchAliases ?? []
    var known = Set(item.providerTitles.map(MediaName.key))
    for alias in other.providerTitles where known.insert(MediaName.key(alias)).inserted { names.append(alias) }
    if !names.isEmpty { item.searchAliases = names }
    return item
  }

  var displayLines:[String] {
    var seen = Set<String>()
    return visibleTitleVariants.map { series ? SeasonTitle.parse($0).title : $0 }
      .filter { !$0.isEmpty && seen.insert(SeasonTitle.key($0)).inserted }
  }

  // The hero, Now Playing and the resume card share one concise title.
  // Search and the information page still list all language variants.
  func primaryName(original: Bool) -> String {
    let names = displayLines
    if original, let raw = originalName ?? englishName {
      let name = String(raw.split(separator: "/").first ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
      let normal = series ? SeasonTitle.parse(name).title : name
      if !normal.isEmpty, let exact = names.first(where:{ SeasonTitle.key($0) == SeasonTitle.key(normal) }) {
        return exact
      }
    }
    return names.first ?? showName
  }

  func tileName(original: Bool) -> String {
    let variants = visibleTitleVariants.map { series ? SeasonTitle.parse($0).title : $0 }
    var seen = Set<String>()
    let unique = variants.filter { seen.insert(SeasonTitle.key($0)).inserted }
    return unique.isEmpty ? displayName(original: original) : unique.joined(separator: " / ")
  }

  func seasonOptions(_ choices: [Work]) -> [Work] {
    guard series else { return [] }
    var found = [Int: Work]()
    let key = cardID
    for other in choices where other.series && other.cardID == key {
      if let n = other.seasonNumber, found[n] == nil { found[n] = other }
    }
    if let n = seasonNumber { found[n] = self }
    var items = found.keys.sorted().compactMap { found[$0] }
    if seasonNumber == nil { items.insert(self, at: 0) }
    return items
  }
}

extension Array where Element == Work {
  var cards: [Work] {
    var result = [Work]()
    for work in self {
      if let index = result.firstIndex(where: { $0.cardID == work.cardID || $0.canMerge(with: work) }) {
        result[index] = result[index].merged(with: work)
      } else {
        result.append(work)
      }
    }
    return result
  }
}

extension CollectionData {
  var recentCards: [Resume] {
    var seen = Set<String>()
    let hidden = Set(hiddenCards ?? [])
    return history.filter { item in
      let key = item.key.work.cardID
      return !hidden.contains(key) && seen.insert(key).inserted
    }
  }

  mutating func removeCard(_ item: Resume) {
    forget(item.id)
    let key = item.key.work.cardID
    if history.contains(where: { $0.key.work.cardID == key }) {
      hiddenCards = ((hiddenCards ?? []).filter { $0 != key } + [key]).suffix(60).map { $0 }
    }
  }

  func recent(for work: Work) -> Resume? {
    let card = work.cardID
    return history.first { $0.key.work.cardID == card }
  }
}

extension Record {
  func selection(requested: Int, recent: Int?) -> Int {
    let value = requested > 0 ? requested : (recent ?? 0)
    return episodes.first(where: { $0.number == value })?.number ?? episodes.first?.number ?? 0
  }

  func enriching(_ seed: Work) -> Record {
    guard work.id == seed.id else { return self }
    var result = self
    result.work.poster = seed.poster ?? work.poster
    // A cached record may predate the other search providers' responses.
    result.work.listingURL = work.listingURL ?? seed.listingURL
    var links = [URL]()
    let candidates = [seed.listingURL].compactMap { $0 } + (seed.otherListings ?? []) + (work.otherListings ?? [])
    for url in candidates where url != result.work.listingURL && CatalogRoute.live(url) && !links.contains(url) {
      links.append(url)
    }
    result.work.otherListings = links.isEmpty ? nil : links
    result.work.year = work.year ?? seed.year
    result.work.score = work.score ?? seed.score
    result.work.kinoScore = work.kinoScore ?? seed.kinoScore
    result.work.originalName = work.originalName ?? seed.originalName
    result.work.englishName = work.englishName ?? seed.englishName
    result.work.russianName = work.russianName ?? seed.russianName
    result.work.lithuanianName = work.lithuanianName ?? seed.lithuanianName
    result.work.tmdbKey = work.tmdbKey ?? seed.tmdbKey
    result.work.imdbKey = work.imdbKey ?? seed.imdbKey
    if (result.work.country ?? "").isEmpty { result.work.country = seed.country }
    result.work.votes = work.votes ?? seed.votes
    result.work.age = work.age ?? seed.age
    result.work.release = work.release ?? seed.release
    result.work.summary = work.summary ?? seed.summary
    result.work.runtime = work.runtime ?? seed.runtime
    if result.work.genres.isEmpty { result.work.genres = seed.genres }
    func clean(_ people: [Link]) -> [Link] {
      var seen = Set<String>()
      return people.compactMap { person in
        let name = HTML.personName(person.name)
        let key = person.path.hasPrefix("person/nm") ? person.path : SeasonTitle.key(name)
        guard !name.isEmpty, seen.insert(key).inserted else { return nil }
        return Link(path: person.path, name: name, photo: person.photo)
      }
    }
    result.cast = clean(result.cast)
    if let directors = result.directors { result.directors = clean(directors) }
    return result
  }
}

extension CollectionData {
  func exactResume(_ key:PlayKey) -> Double {
    guard let point = history.first(where: { $0.id == key.id }), point.time.isFinite, point.time > 0,
          point.length <= 0 || point.time < point.length else { return 0 }
    return point.time
  }
}
