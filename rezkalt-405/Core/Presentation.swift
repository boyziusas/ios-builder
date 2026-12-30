import Foundation

extension Work {
  var ratingFraction: Double? {
    guard let score, let value = Double(score.replacingOccurrences(of: ",", with: ".")),
      value.isFinite, value > 0, value <= 10
    else { return nil }
    return value / 10
  }

  var genreLine: String {
    genres.prefix(3).map(\.name).joined(separator: "  ·  ")
  }

  func related(in items: [Work]) -> [Work] {
    let tags = Set(genres.map(\.genreKey)).subtracting([""])
    guard !tags.isEmpty else { return [] }
    func identity(_ work: Work) -> String {
      let name = work.series ? SeasonTitle.key(work.showName) : ""
      return name.isEmpty ? work.id : "show|" + name
    }
    var seen = Set([identity(self)])
    let candidates = items.filter { candidate in
      candidate.genres.contains { tags.contains($0.genreKey) }
        && seen.insert(identity(candidate)).inserted
    }
    return Array(candidates.prefix(12))
  }
}

extension Link {
  var initials: String {
    name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first).map { String($0) }
      .joined().uppercased()
  }
}

extension Record {
  static func minutes(from raw: String?) -> Int? {
    guard let raw else { return nil }
    let minutes: Int
    if let match = raw.rows(#"^PT(?:(\d{1,3})H)?(?:(\d{1,3})M)?(?:\d{1,2}S)?$"#).first {
      minutes = (Int(match[1]) ?? 0) * 60 + (Int(match[2]) ?? 0)
    } else if let match = raw.rows(#"(?i)^\s*(\d{1,2})\s*(?:h|val\.?|:)\s*([0-5]?\d)\s*(?:m|min\.?|:\d\d)?\s*$"#).first {
      minutes = (Int(match[1]) ?? 0) * 60 + (Int(match[2]) ?? 0)
    } else if let value = raw.take(#"^\s*(\d{1,4})\s*(?:min(?:utės|učių|utes)?\.?)?\s*$"#) {
      minutes = Int(value) ?? 0
    } else {
      return nil
    }
    return (1...1440).contains(minutes) ? minutes : nil
  }
}

enum QualityPolicy {
  static let ask = -2
  static let ultra = 1081
  static let limits = [ask, 0, 360, 480, 720, 1080, ultra, 1440, 2160]
  static func valid(_ height: Int) -> Int { limits.contains(height) ? height : 0 }
  static func name(_ code:Int) -> String {
    switch code {
    case 0: return "Auto"
    case ultra: return "1080p Ultra"
    case 1440: return "2K"
    case 2160: return "4K"
    default: return "\(code)p"
    }
  }
  static func pick(_ preference:Int, in variants:[QualityVariant]) -> QualityVariant? {
    guard valid(preference) > 0 else { return nil }
    return variants.first { $0.id == preference } ?? variants.max {
      ($0.height,$0.bandwidth) < ($1.height,$1.bandwidth)
    }
  }
}

extension Work {
  // LT first, then English, then Russian: "Bunkeris / Silo / Укрытие".
  // Variants come from catalog title/original (often already slash-joined)
  // plus englishName/russianName filled by TitleLookup. Deduped by key.
  var titleVariants: [String] {
    func parts(_ value: String?) -> [String] {
      (value ?? "").split(separator: "/").map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
      }.filter { !$0.isEmpty }
    }
    func cyrillic(_ value: String) -> Bool {
      value.range(of: "[А-Яа-яЁё]", options: .regularExpression) != nil
    }
    var lt: String?, en: String?, ru: String?
    for part in parts(title) {
      if cyrillic(part) { ru = ru ?? part }
      else if lt == nil { lt = part }
      else if en == nil { en = part }
    }
    for part in parts(originalName) {
      if cyrillic(part) { ru = ru ?? part }
      else if en == nil { en = part }
    }
    if let englishName, !englishName.isEmpty { en = englishName }
    if let lithuanianName, !lithuanianName.isEmpty {
      if en == nil { en = lt }
      lt = lithuanianName
    }
    if let russianName, !russianName.isEmpty { ru = ru ?? russianName }
    var seen = Set<String>()
    return [lt, en, ru].compactMap { $0 }.filter {
      seen.insert(SeasonTitle.key($0)).inserted
    }
  }
  var visibleTitleVariants: [String] {
    titleVariants.filter { $0.range(of: "[А-Яа-яЁё]", options: .regularExpression) == nil }
  }
  func displayName(original: Bool) -> String {
    let variants = visibleTitleVariants
    return variants.isEmpty ? title : variants.joined(separator: " / ")
  }
  var displayYear: String? {
    let published = year?.take(#"((?:19|20)\d{2})"#)
    if let published, let n = Int(published), n > Calendar.current.component(.year,from:Date()) + 3,
       title.contains(published) { return release?.take(#"^((?:19|20)\d{2})-"#) }
    return published ?? release?.take(#"((?:19|20)\d{2})"#)
      ?? title.take(#"\(((?:19|20)\d{2})\)"#)
      ?? originalName?.take(#"\(((?:19|20)\d{2})\)"#)
  }
  var subline: String {
    [country.map(TileFacts.short), displayYear, genres.first?.name,
     score.flatMap { FilmIndex.rating($0) }.map { "IMDb " + $0 },
     Publication.certificate(age)].compactMap { $0 }
      .filter { !$0.isEmpty }.joined(separator:", ")
  }
  var headline: String {
    [country.map(TileFacts.short), displayYear, genres.first?.name]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
      .uppercased()
  }
}

extension Record {
  func next(after number: Int) -> Episode? {
    guard number > 0, number < Int.max, work.series else { return nil }
    return episodes.first { $0.number == number + 1 }
  }
}

extension Link {
  static let catalogGenres = [
    "Animaciniai", "Dokumentiniai", "Dramos", "Fantastiniai", "Istoriniai", "Kariniai", "Komedijos",
    "Kriminaliniai", "Mistiniai", "Moksliniai", "Nuotykiai", "Romantiniai", "Siaubo", "Trileriai",
    "Veiksmo", "Muzikiniai", "Sportas", "Vesternai",
  ].map { Link(path: "/zanrai/" + $0.lowercased(), name: $0) }
    + [Link(path: "/zanrai/seimai", name: "Šeimai")]
}
