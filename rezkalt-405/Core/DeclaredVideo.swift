import Foundation

extension Filmux {
  // A result without a year can actually point to a later remake. Check the
  // work's own heading before following its players. Ignore related cards,
  // upload timestamps, season broadcasts and numbers in the title.
  static func movieYear(in html: String) -> String? {
    let year = #"\(((?:18[89]|19\d|20\d)\d)\)"#
    if let value = html.take(#"<h1\b[^>]*>(.*?)</h1>"#)?.plain.take(year) { return value }
    for row in html.rows(#"<meta\b([^>]+)>"#) where row[1].attr("property") == "og:title" {
      if let value = row[1].attr("content")?.plain.take(year) { return value }
    }
    if let value = html.take(#"<title\b[^>]*>(.*?)</title>"#)?.plain.take(year) { return value }
    for row in html.rows(#"<script\b[^>]*application/ld\+json[^>]*>(.*?)</script>"#) {
      guard let obj = try? JSONSerialization.jsonObject(with: Data(row[1].utf8)) as? [String:Any],
            obj["@type"] as? String == "Movie", let date = obj["datePublished"] as? String else { continue }
      if let value = date.take(#"^((?:19|20)\d{2})(?:-|$)"#) { return value }
    }
    return nil
  }
  static func compatible(_ work:Work, page:String) -> Bool {
    guard !work.series, let requested = work.displayYear, let actual = movieYear(in:page) else { return true }
    return requested == actual
  }
}

extension SevenMovies {
  // VidRift only offers an iframe. Its embed URL isn't a media endpoint.
  // Read only explicitly advertised native media on the canonical title page.
  static func published(_ html:String, listing:URL, route:VidRiftRoute, work:Work) -> [Stream] {
    guard valid(listing), listing.lastPathComponent == route.number,
          listing.path.hasPrefix("/tv/") == work.series,
          (route.episode > 0) == work.series, Filmux.compatible(work,page:html) else { return [] }
    let body = Programme.content(in:html)
    var streams = [Stream]()
    for row in body.rows(#"<video\b([^>]*)>(.*?)</video\s*>"#) {
      guard Programme.playerTag(row[1]) else { continue }
      if work.series {
        guard row[1].attr("data-season").flatMap(Int.init) == route.season,
              row[1].attr("data-episode").flatMap(Int.init) == route.episode else { continue }
      }
      streams += Media.sources(row[0],from:listing).streams
    }
    if work.series {
      let scoped = PublishedRoutes.sources(PublishedRoutes.entries(body),at:listing,season:route.season,
                                           episode:route.episode,requireSeason:true)
      let known = Set(streams.map(\.url))
      streams += scoped.streams.filter { !known.contains($0.url) }
    }
    if !work.series {
      let head = body.take(#"<head\b[^>]*>(.*?)</head>"#) ?? ""
      let tags = head.rows(#"<(?:meta|link)\b[^>]+>"#).map { $0[0] }.joined(separator:"\n")
      streams += Media.sources(tags,from:listing).streams
      let blocks = body.rows(#"<script\b[^>]*application/ld\+json[^>]*>.*?</script>"#)
      for block in blocks { streams += Media.sources(block[0],from:listing).streams }
    }
    return streams.filter {
      $0.url.host != "embed.vidrift.net" && $0.url.host != "embed.vidrift.in" && $0.url != listing
    }
  }
}

extension Stream {
  // Never combine mirrors, episodes or different video elements into a single
  // quality list. A playlist is handled by AVPlayer's adaptive track selection.
  static func fileGroups(_ markup:String, at page:URL, allowed:Set<URL>) -> [URL:[URL]] {
    guard allowed.count > 1 else { return [:] }
    var groups = [URL:[URL]]()
    var repeated = Set<URL>()
    for row in markup.rows(#"<video\b([^>]*)>(.*?)</video\s*>"#) {
      guard Programme.playerTag(row[1]) else { continue }
      var files = [URL]()
      for tag in row[2].rows(#"<source\b([^>]+)>"#) {
        let attr = tag[1]
        guard Programme.playerTag(attr),
              let url = HTML.link(attr.attr("data-src") ?? attr.attr("src"),at:page),
              allowed.contains(url), !files.contains(url),
              !Media.isPlaylist(attr.attr("type")), url.pathExtension.lowercased() != "m3u8",
              Media.isVideoFile(attr.attr("type")) || Media.accepts(url) else { continue }
        files.append(url)
      }
      guard (2...8).contains(files.count) else { continue }
      for url in files {
        if let old = groups[url], old != files { repeated.insert(url) }
        groups[url] = files
      }
    }
    return groups.filter { $0.value.allSatisfy { !repeated.contains($0) } }
  }

  func selectingFile(_ selected:QualityVariant?, preference:Int) -> Stream {
    guard !hls, !url.isFileURL, !fileVariants.isEmpty else { return self }
    let chosen = selected ?? QualityPolicy.pick(preference,in:fileVariants)
    guard let chosen, fileVariants.contains(chosen), chosen.url != url else { return self }
    var copy = self
    copy.url = chosen.url
    return copy
  }
}
