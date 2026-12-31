import Foundation

struct Work: Identifiable, Hashable, Codable, Sendable {
  let path: String
  var title: String
  var poster: URL?
  var year: String?
  var score: String?
  var genres: [Link] = []
  var featured = false
  var country: String?
  var originalName: String?
  var englishName: String?
  var russianName: String?
  var votes: Int?
  var age: String?
  var release: String?
  var summary: String?
  var runtime: Int?
  var source: String?
  var listingURL: URL?
  var otherListings: [URL]?
  var imdbKey:String?
  var tmdbKey:String?
  var lithuanianName:String?
  var kinoScore:String?
  var searchAliases:[String]?
  var id: String { path }
  var series: Bool { path.hasPrefix("/serialai/") }
  var shareURL: URL { listingURL.flatMap { CatalogRoute.live($0) ? $0 : nil } ?? LookMovie.searchURL(originalName ?? showName) ?? LookMovie.home }
  var facts: String {
    [displayYear, score.map { "IMDb \($0)" }].compactMap { $0 }.joined(separator: "   ·   ")
  }
}

struct Link: Identifiable, Codable, Hashable, Sendable {
  let path: String
  let name: String
  var photo: URL?
  var id: String { path }
  var genreKey: String {
    let slug = path.split(separator: "/").last.map { String($0) } ?? name
    let named = SeasonTitle.key(name)
    let key = GenreLabels.key(named.isEmpty ? (slug.removingPercentEncoding ?? slug) : name)
    return ["animacija": "animaciniai", "dokumentika": "dokumentiniai",
            "drama": "dramos", "biografija": "biografiniai", "komedija": "komedijos",
            "trileris": "trileriai", "nuotykiu": "nuotykiai", "sportiniai": "sportas",
            "fantastika": "fantastiniai", "kriminalai": "kriminaliniai"][key] ?? key
  }
}

enum Kind: Int, CaseIterable, Sendable {
  case all, films, shows, popular

  func matches(_ work: Work, genre: Link?) -> Bool {
    guard self == .all || self == .popular || (self == .shows) == work.series else { return false }
    guard let genre else { return true }
    return work.genres.contains { $0.path == genre.path || $0.genreKey == genre.genreKey }
  }
}

struct Shelf: Sendable, Codable {
  var items: [Work]
  var genres: [Link]
  var more: Bool

  mutating func append(_ page: Self) {
    let before = items.count
    items = (items + page.items).cards
    more = page.more && items.count > before
    var tags = Set(genres.map(\.id))
    genres += page.genres.filter { tags.insert($0.id).inserted }
  }
}

struct Episode: Identifiable, Codable, Hashable, Sendable {
  let number: Int
  var pages: [URL]
  var origin: URL?
  var id: Int { number }
}

struct Record: Hashable, Codable, Sendable {
  var work: Work
  var background: URL?
  var synopsis: String
  var cast: [Link]
  var episodes: [Episode]
  var trailer: URL?
  var original: String?
  var minutes: Int?
  var directors: [Link]?
  var seasons: [Work]?
  var metadataOnly: Bool?
  var youtubeIDs: [String]?
  var imdbID: String?
  var hasRoutes: Bool { metadataOnly != true && !episodes.isEmpty }
}

struct Caption: Identifiable, Hashable, Codable, Sendable {
  let name: String
  let url: URL
  var referer: URL? = nil
  var id: URL { url }
  static func merged(_ primary:[Caption],_ secondary:[Caption]) -> [Caption] {
    var urls = Set<URL>()
    return (primary + secondary).filter { urls.insert($0.url).inserted }
  }
}

enum ViewingServer: String, CaseIterable, Codable, Sendable {
  case auto, lookMovie, huraWatch, movy, sevenMovies, cineLite, filmux, filmuxCC, ziuri, filmaiTO
  // Embedded players never participate in a native stream race.
  static var native: [Self] { allCases.filter { $0 != .auto } }
  var label: String {
    switch self {
    case .auto: return "Auto"
    case .lookMovie: return "LookMovie"
    case .huraWatch: return "HuraWatch"
    case .movy: return "Movy"
    case .sevenMovies: return "7Movies"
    case .cineLite: return "CineLite"
    case .filmuxCC: return "Filmux.cc"
    case .filmux: return "Filmux"
    case .ziuri: return "Ziuri"
    case .filmaiTO: return "FilmaiTO"
    }
  }
}

/// User-supplied media URLs; this path does not discover or extract streams.
enum DirectMedia {
  static func url(_ input:String) -> URL? {
    let raw = input.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !raw.isEmpty, raw.count <= 4096,
      let parts = URLComponents(string:raw), parts.scheme?.lowercased() == "https",
      let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
      parts.fragment == nil, let url = parts.url,
      ["m3u8","mp4","m4v","mov"].contains(url.pathExtension.lowercased()) else { return nil }
    return url
  }
}

struct Stream: Hashable, Sendable {
  var url: URL
  var referer: URL?
  var captions: [Caption] = []
  var playlist = false
  var server: String?
  var audioURL: URL?
  var siblingFiles = [URL]()
  var fileVariants = [QualityVariant]()
  var serverLabel: String {
    if let server { return server }
    let host = referer?.host?.lowercased() ?? ""
    if LookMovie.hosts.contains(where: { $0.host == host }) { return "LookMovie" }
    if Movy.origin(referer) { return "Movy" }
    if host == Hura.home.host || host == PushCatalog.home.host { return "HuraWatch" }
    if host == "embed.cinelite.st" { return "CineLite" }
    if host == "embed.vidrift.net" { return "7Movies" }
    if Filmux.ccHosts.contains(where: { $0.host == host }) { return "Filmux.cc" }
    if host == "filmux.to" || host.hasSuffix(".filmux.to") { return "Filmux" }
    if host == "45.12.2.7" { return "Ziuri" }
    if host == "45.134.173.63" { return "FilmaiTO" }
    return "Auto"
  }
  var hls: Bool {
    playlist || url.pathExtension.lowercased() == "m3u8" || url.pathExtension.lowercased() == "movpkg"
  }
}

struct PlayKey: Codable, Hashable, Sendable {
  let work: Work
  let episode: Int
  var id: String { "\(work.id)#\(episode)" }
  var title: String {
    let name = work.path.hasPrefix("local/") ? work.title : work.primaryName(original:false)
    return episode > 0 ? name + String(format:" · S%02dE%02d", work.seasonNumber ?? 1,episode) : name
  }
}

struct Resume: Identifiable, Codable, Sendable {
  let key: PlayKey
  let time: Double
  let length: Double
  var id: String { key.id }
  var fraction: Double { length > 0 ? min(time / length, 1) : 0 }
}

struct CollectionData: Codable, Sendable {
  var saved = [Work]()
  var history = [Resume]()
  var hiddenCards: [String]?

  mutating func update(_ key: PlayKey, time: Double, length: Double, ended: Bool = false) {
    guard time.isFinite, time >= 0 else { return }
    let known = history.first { $0.key.id == key.id }?.length ?? 0
    let total = length.isFinite && length > 0 ? length : known
    // A 0-position save (relay teardown) must not erase the resume point.
    guard ended || time >= 2 else { return }
    history.removeAll { $0.key.id == key.id }
    guard !ended, total == 0 || time < total - min(15, total * 0.05) else { return }
    hiddenCards?.removeAll { $0 == key.work.cardID }
    history.insert(Resume(key: key, time: time, length: total), at: 0)
    history = Array(history.prefix(60))
  }

  mutating func forget(_ id: String) {
    history.removeAll { $0.id == id }
  }

  mutating func clearHistory(_ ids: Set<String>? = nil) {
    if let ids {
      guard !ids.isEmpty else { return }
      history.removeAll { ids.contains($0.id) }
    } else { history.removeAll() }
  }

  mutating func clearSaved(_ cardIDs: Set<String>? = nil) {
    if let cardIDs {
      guard !cardIDs.isEmpty else { return }
      saved.removeAll { cardIDs.contains($0.cardID) }
    } else { saved.removeAll() }
  }

  mutating func toggle(_ work: Work) {
    if saved.contains(where: { $0.cardID == work.cardID }) {
      saved.removeAll { $0.cardID == work.cardID }
    } else {
      saved.insert(work, at: 0)
    }
  }
}

enum Problem: String, Error, Sendable {
  case offline, page, stream, file, codec, noSpace, captions, blocked, verification, timeout, missing, unavailable, indexTimeout

  static func classify(_ error: Error) -> Self {
    if let known = error as? Self { return known }
    if let url = error as? URLError {
      switch url.code {
      case .timedOut: return .timeout
      case .badServerResponse, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return .unavailable
      case .serverCertificateUntrusted, .secureConnectionFailed, .serverCertificateHasUnknownRoot:
        return .blocked
      default: return .offline
      }
    }
    return .file
  }
}

enum CatalogRoute {
  // Reserved origins are used exclusively by the injected HTML fixture transport.
  static let home = URL(string: "https://one.invalid")!
  static let publicSite = URL(string: "https://two.invalid")!
  static let origins = [home, publicSite, URL(string:"https://three.invalid")!]
  static func live(_ url:URL) -> Bool {
    guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil else { return false }
    return IndependentCatalog.hosts.contains { $0.host == url.host } || LookMovie.valid(url) || Hura.valid(url) || Movy.valid(url) || SevenMovies.valid(url)
  }

  static func allowed(_ url: URL) -> Bool {
    url.scheme == "https" && url.user == nil && url.password == nil
      && (url.port == nil || url.port == 443)
      && origins.contains { $0.host == url.host?.lowercased() }
  }

  static func sameRecord(_ asked: String, _ received: String) -> Bool {
    func slug(_ path: String) -> String {
      path.removingPercentEncoding?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        .lowercased().replacingOccurrences(
          of: #"-online(?:-[0-9]+)?$"#, with: "", options: .regularExpression) ?? path
    }
    let one = slug(asked)
    return !one.isEmpty && one == slug(received)
  }

  static func catalogPath(kind: Kind, genre: Link?) -> String {
    let raw = genre.map { $0.path.split(separator: "/").last.map { String($0) } ?? "" } ?? ""
    let decoded = raw.removingPercentEncoding ?? raw
    let slug = decoded.addingPercentEncoding(
      withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_~"))) ?? decoded
    switch kind {
    case .all:
      return genre.map { _ in "/zanrai/" + slug + "/" } ?? "/"
    case .films:
      return slug.isEmpty ? "/filmas/" : "/filmas/?_sft_genres=" + slug
    case .shows:
      return slug.isEmpty ? "/serialai/" : "/serialai/?_sft_genres=" + slug
    case .popular:
      return "/popular/"
    }
  }

  static func page(origin: URL, path: String = "/", query: String = "", index: Int = 1) -> URL {
    var parts = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
    let pieces = path.split(separator: "?", maxSplits: 1).map { String($0) }
    let clean = "/" + (pieces.first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let embedded = pieces.count > 1 ? pieces[1] : ""
    if !embedded.isEmpty {
      parts.path = clean + "/"
      var items = embedded.split(separator: "&").compactMap { pair -> URLQueryItem? in
        let kv = pair.split(separator: "=", maxSplits: 1).map { String($0) }
        return kv.count == 2 ? URLQueryItem(name: kv[0], value: kv[1]) : nil
      }
      if index > 1 { items.append(URLQueryItem(name: "sf_paged", value: String(index))) }
      parts.queryItems = items
      return parts.url ?? origin
    }
    let path = clean
    parts.path =
      path + (path == "/" ? "" : "/") + (index > 1 && query.isEmpty ? "page/\(index)/" : "")
    if !query.isEmpty {
      parts.queryItems = [
        URLQueryItem(name: "s", value: query), URLQueryItem(name: "paged", value: String(index)),
      ]
      parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(
        of: "+", with: "%2B")
    }
    return parts.url ?? origin
  }
}

extension Link {
  static func distinctGenres(_ genres: [Link]) -> [Link] {
    var names = Set<String>(), ids = Set<String>()
    return genres.filter {
      !["", "be-kategorijos", "uncategorized"].contains($0.genreKey)
        && names.insert($0.genreKey).inserted && ids.insert($0.id).inserted
    }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
  }
}
