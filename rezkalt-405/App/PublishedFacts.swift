import SwiftUI

// Share the in-progress cast between the main title and its More page.
// Each stream of results is scoped to one verified series/film identifier.
@MainActor @Observable
final class PublishedFacts {
  private static var pool = [String:PublishedFacts]()
  static func item(_ id:String?,series:Bool) -> PublishedFacts? {
    guard let id, id.take(#"^(tt\d{7,10})$"#) == id else { return nil }
    let key = (series ? "series|" : "film|") + id
    if let hit = pool[key], hit.expiry > Date() { return hit }
    if pool.count >= 40, let first = pool.min(by:{ $0.value.expiry < $1.value.expiry })?.key {
      pool.removeValue(forKey:first)
    }
    let entry = PublishedFacts(id:id)
    pool[key] = entry
    entry.start(id,series:series)
    return entry
  }
  let id:String
  private init(id:String) { self.id = id }
  private let expiry = Date().addingTimeInterval(3600)
  private(set) var cast = [Link]()
  private(set) var kino:VerifiedCredits.Kinopoisk?
  private(set) var imdb:FilmIndex.Detail?
  private(set) var loading = true
  private func start(_ id:String,series:Bool) {
    Task { [weak self] in
      let info = await CastDirectory.title(id,series:series)
      self?.imdb = info
      if let info { self?.append(info.cast) }
    }
    Task { [weak self] in
      let ids = await VerifiedCredits.linked(id)
      self?.append(ids.cast)
      if let kp = ids.kinopoisk, self != nil {
        let data = await VerifiedCredits.kino(kp,series:series)
        self?.kino = data
      }
    }
    if series {
      Task { [weak self] in
        let people = await VerifiedCredits.tvCast(id)
        self?.append(people)
      }
    }
    Task { [weak self] in
      defer { self?.loading = false }
      var seen = Set<String>()
      var token:String?
      while self != nil, !Task.isCancelled,
            let page = await VerifiedCredits.page(id:id,token:token) {
        self?.append(page.cast)
        guard let next = page.next, seen.insert(next).inserted else { break }
        token = next
        do { try await Task.sleep(for:.milliseconds(280)) } catch { break }
      }
    }
  }
  private func append(_ people:[Link]) {
    guard !people.isEmpty else { return }
    let merged = FilmIndex.merge(cast,people)
    if merged != cast { cast = merged }
  }
}

// Every push in Details → More → Cast → Person must belong to NavigationPath.
// Mixing state-only destinations with a value push inserts the actor below the list.
struct CastRoute: Hashable {
  let initial:[Link]
  let directory:PublishedFacts?
  static func ==(a:Self,b:Self) -> Bool {
    a.directory === b.directory && a.initial == b.initial
  }
  func hash(into hasher:inout Hasher) {
    hasher.combine(initial)
    if let directory { hasher.combine(ObjectIdentifier(directory)) }
  }
}

struct FullCast: View {
  let initial:[Link]
  let directory:PublishedFacts?
  @State private var query = ""
  @Environment(Preferences.self) private var prefs
  var body: some View {
    let _ = prefs.language
    let people = FilmIndex.merge(initial,directory?.cast ?? [])
    let filtered = query.isEmpty ? people : people.filter { $0.name.localizedStandardContains(query) }
    List(filtered) { person in
      NavigationLink(value:person) {
        HStack(spacing:12) {
          PersonAvatar(size:48,person:person)
          Text(person.name).font(.body).fixedSize(horizontal:false,vertical:true)
        }.padding(.vertical,4)
      }
    }.listStyle(.plain)
      .searchable(text:$query,prompt:t("Ieškoti aktoriaus","Search cast"))
      .navigationTitle(t("Aktoriai","Cast"))
      .navigationBarTitleDisplayMode(.inline)
  }
}
