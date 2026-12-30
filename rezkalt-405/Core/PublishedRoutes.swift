import Foundation

// Read only explicitly labelled episode links. A tab's number alone is
// insufficient on a page containing several seasons or a title-wide trailer.
enum PublishedRoutes {
  struct Entry {
    var season:Int?
    var number:Int
    var tag:String
    var attrs:String
    var markup:String
    var explicitSeason:Bool
  }

  private static func integer(_ tag:String, _ names:[String]) -> Int? {
    for name in names {
      let raw = tag.attr(name) ?? tag.take(#"(?:^|\s)"# + name + #"\s*=\s*(\d+)(?:\s|/|$)"#)
      if let raw { return Int(raw) ?? -1 }
    }
    return nil
  }

  static func entries(_ body:String) -> [Entry] {
    guard body.range(of:"data-",options:.caseInsensitive) != nil else { return [] }
    var ancestors:[(name:String,season:Int?,episode:Int?)] = []
    var result = [Entry]()
    let markup = Programme.content(in:body)
    let pattern = #"<(/?)(video|source|track|iframe|option|li|a|button|div|ul|ol|section|article|select|optgroup|span|i|table|tbody|tr|td)\b([^>]*)>"#
    for row in markup.rows(pattern) {
      let name = row[2].lowercased()
      if row[1] == "/" {
        if let position = ancestors.lastIndex(where:{ $0.name == name }) {
          ancestors.removeSubrange(position...)
        }
        continue
      }
      let attrs = row[3]
      let inherited = ancestors.last
      let seasonValue = integer(attrs,["data-season","data-sezonas","data-season-number","data-season-num","data-season-no"])
      let season = seasonValue ?? inherited?.season
      let ep = integer(attrs,["data-episode","data-ep","data-serija","data-episode-number","data-episode-num","data-episode-no"])
      let number = ep ?? (seasonValue == nil ? inherited?.episode : nil)
      if ["div","section","ul","ol","select","article","optgroup","video","li","a","button","span","table","tbody","tr","td"].contains(name),
         !attrs.hasSuffix("/"), ancestors.count < 96 {
        ancestors.append((name,season,number))
      }
      guard let number, (1...9999).contains(number), Programme.playerTag(attrs),
            ep != nil || ["video","source","iframe","track"].contains(name) || attrs.attr("data-file") != nil || attrs.attr("data-hls") != nil else { continue }
      let media = ["video","iframe","source","track"].contains(name) ? row[0] : ""
      result.append(Entry(season:season,number:number,tag:name,attrs:attrs,markup:media,explicitSeason:season != nil))
    }
    return result
  }

  static func matches(_ rows:[Entry],season:Int?,episode:Int?) -> [Entry] {
    let scoped = rows.contains { $0.explicitSeason }
    return rows.filter { row in
      if let episode, row.number != episode { return false }
      if let season, scoped || row.explicitSeason { return row.season == season }
      return true
    }
  }

  static func sources(_ rows:[Entry], at page:URL, season:Int, episode:Int, requireSeason:Bool = false)
    -> (streams:[Stream],frames:[URL],captions:[Caption]) {
    let hits = matches(rows,season:season,episode:episode).filter { !requireSeason || $0.explicitSeason }
    var markup = hits.map(\.markup).joined(separator:"\n")
    for row in hits where row.markup.isEmpty {
      guard let url = link(row,at:page) else { continue }
      let address = url.absoluteString.replacingOccurrences(of:"\"",with:"%22")
      if row.attrs.attr("data-hls") != nil || Media.isPlaylist(row.attrs.attr("data-type") ?? row.attrs.attr("type")) {
        markup += "<source src=\"\(address)\" type=\"application/vnd.apple.mpegurl\">"
      } else if Media.isVideoFile(row.attrs.attr("data-type") ?? row.attrs.attr("type")) {
        markup += "<source src=\"\(address)\" type=\"video/mp4\">"
      } else if Media.accepts(url) {
        markup += "<source src=\"\(address)\">"
      } else {
        markup += "<iframe src=\"\(address)\"></iframe>"
      }
    }
    return Media.sources(markup,from:page)
  }

  static func link(_ entry:Entry,at page:URL) -> URL? {
    let attrs = entry.attrs
    let fields = ["data-hls","data-src","data-file","data-video","data-url","data-lazy-src","data-stream","data-iframe","src","href","value"]
    for field in fields {
      guard let raw = attrs.attr(field), !raw.hasPrefix("#"), Int(raw) == nil,
            let url = HTML.link(raw,at:page), url != page, Programme.allowed(url) else { continue }
      if field == "href" || field == "value" {
        guard Media.accepts(url) || url.path.hasSuffix("/p2.php") || url.path.contains("/embed/") else { continue }
      }
      return url
    }
    return nil
  }

  static func sameTarget(_ page:URL, _ final:URL) -> Bool {
    func host(_ url:URL) -> String {
      let h = url.host?.lowercased() ?? ""
      return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
    guard Programme.allowed(final), host(final) == host(page), page.port == final.port,
          page.path.split(separator:"/") == final.path.split(separator:"/") else { return false }
    let params = URLComponents(url:final,resolvingAgainstBaseURL:false)?.queryItems ?? []
    for field in URLComponents(url:page,resolvingAgainstBaseURL:false)?.queryItems ?? []
    where ["s","e","season","episode","ep","id"].contains(field.name.lowercased()) {
      guard params.filter({ $0.name == field.name }) == [field] else { return false }
    }
    return true
  }
}
