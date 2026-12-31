import Foundation

extension Stream {
    var rank: Int {
        let path = url.lastPathComponent.lowercased()
        if hls && (path.contains("master") || path.contains("multivariant")) { return 10000 }
        if let n = url.path.take(#"(?:^|[^0-9])(4320|2160|1440|1080|720|576|480|360|240)p?(?:[^0-9]|$)"#) {
            return Int(n) ?? 0
        }
        return hls ? 2000 : 0
    }
}

enum Media {
    static func accepts(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, let host = url.host?.lowercased() else {
            return false
        }
        guard
            !["youtube.com", "youtu.be", "youtube-nocookie.com"].contains(where: {
                host == $0 || host.hasSuffix("." + $0)
            })
        else { return false }
        return ["mp4", "m4v", "m3u8", "mov"].contains(url.pathExtension.lowercased())
    }

    static func isPlaylist(_ raw:String?) -> Bool {
      let mime = raw?.split(separator:";").first?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() ?? ""
      return ["hls","m3u8","application/mpegurl","application/vnd.apple.mpegurl","application/x-mpegurl","audio/mpegurl","audio/x-mpegurl"].contains(mime)
    }

    static func isVideoFile(_ raw:String?) -> Bool {
      let mime = raw?.split(separator:";").first?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() ?? ""
      return ["mp4","m4v","mov","video/mp4","video/quicktime","video/x-m4v"].contains(mime)
    }

    static func sources(_ markup: String, from page: URL) -> (streams: [Stream], frames: [URL], captions: [Caption]) {
    guard Programme.allowed(page) else { return ([], [], []) }
    let doc = Programme.content(in: markup.replacingOccurrences(of: "\\/", with: "/")
      .replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\'", with: "'")
      .replacingOccurrences(of: "\\u0026", with: "&").replacingOccurrences(of: "\\u002F", with: "/"))
    var unique = Set<URL>()
    var subs = [Caption]()
    var streams = [URL]()
    var playlists = Set<URL>()
    func collect(_ raw: String?, mime:String? = nil) {
      guard let url = HTML.link(raw, at: page), Programme.allowed(url) else { return }
      let sidecar = ["srt","vtt"].contains(url.pathExtension.lowercased())
      guard sidecar || accepts(url) || isPlaylist(mime) || isVideoFile(mime) else { return }
      guard unique.insert(url).inserted else {
        if isPlaylist(mime), streams.contains(url) { playlists.insert(url) }
        return
      }
      if ["srt", "vtt"].contains(url.pathExtension.lowercased()) {
        subs.append(Caption(name: url.lastPathComponent, url: url))
      } else if isPlaylist(mime) {
        playlists.insert(url)
        streams.append(url)
      } else if accepts(url) || isVideoFile(mime) {
        streams.append(url)
      }
    }
    // Caption playlists must never compete with the feature video.
    for array in doc.rows(#"\b(?:tracks|subtitles|captions)["']?\s*[:=]\s*\[([^\]]+)\]"#) {
      for object in array[1].rows(#"\{([^{}]+)\}"#) {
        let data = object[1]
        guard let path = data.take(#"\b(?:url|src|file)["']?\s*:\s*["']([^"']+)["']"#),
              let url = HTML.link(path,at:page), Programme.allowed(url), unique.insert(url).inserted else { continue }
        let kind = data.take(#"\bkind["']?\s*:\s*["']([^"']+)["']"#)?.lowercased()
        if let kind, !["subtitles","captions","subtitle","caption"].contains(kind) { continue }
        let name = data.take(#"\b(?:label|name|srclang|language|lang)["']?\s*:\s*["']([^"']+)["']"#)
        guard kind != nil || name != nil || ["srt","vtt"].contains(url.pathExtension.lowercased()) else { continue }
        subs.append(Caption(name:name ?? url.lastPathComponent,url:url))
      }
    }
    // Some HTML players publish a language dictionary instead of an array.
    // Read text sidecars only, never reclassify other named URLs as captions.
    for map in doc.rows(#"\b(?:subtitles|captions)["']?\s*:\s*\{([^{}]{1,16000})\}"#) {
      for pair in map[1].rows(#"["']([\p{L} _()-]{2,40})["']\s*:\s*["']([^"'<> ]+\.(?:srt|vtt|m3u8)(?:[?#][^"'<> ]*)?)["']"#) {
        guard let url = HTML.link(pair[2],at:page), Programme.allowed(url), unique.insert(url).inserted else { continue }
        subs.append(Caption(name:pair[1],url:url))
      }
    }
    for row in doc.rows(#"<(track|video|source)\b([^>]+)>"#) {
      let tag = row[2]
      guard Programme.playerTag(tag) else { continue }
      let raw = tag.attr("data-src") ?? tag.attr("src") ?? tag.attr("data-file") ?? tag.attr("data-hls")
      if row[1].lowercased() == "track" {
        if let url = HTML.link(raw, at: page), Programme.allowed(url), unique.insert(url).inserted {
          guard ["subtitles","captions"].contains(tag.attr("kind")?.lowercased() ?? "subtitles") else { continue }
          subs.append(Caption(name: tag.attr("label") ?? tag.attr("srclang") ?? url.lastPathComponent, url: url))
        }
      } else {
        let type = tag.attr("type") ?? tag.attr("data-type") ?? tag.attr("data-mime")
        for field in ["src","data-src","data-file","data-lazy-src","data-stream","data-video"] {
          if let value = tag.attr(field), !value.isEmpty { collect(value,mime:type) }
        }
        if let hls = tag.attr("data-hls") { collect(hls,mime:"application/vnd.apple.mpegurl") }
      }
    }
    for row in doc.rows(#"<link\b([^>]+)>"#) {
      let attrs = row[1]
      guard Programme.playerTag(attrs), attrs.attr("as")?.lowercased() == "video",
            attrs.attr("rel")?.lowercased() == "preload" else { continue }
      collect(attrs.attr("href"),mime:attrs.attr("type"))
    }
    for row in doc.rows(#"<meta\b([^>]+)>"#) {
      let attrs = row[1]
      guard let key = attrs.attr("property") ?? attrs.attr("itemprop"),
            ["og:video","og:video:url","og:video:secure_url","contenturl"].contains(key.lowercased())
      else { continue }
      collect(attrs.attr("content"))
    }
    // A VideoObject may advertise an extensionless HTTPS contentUrl with
    // an explicit MIME type. An embedUrl, page URL or poster is not a stream.
    for row in doc.rows(#"<script\b[^>]*application/ld\+json[^>]*>(.*?)</script>"#) {
      guard let root = try? JSONSerialization.jsonObject(with:Data(row[1].utf8)) as? [String:Any] else { continue }
      let video = (root["video"] as? [String:Any]) ?? root
      guard (video["@type"] as? String)?.lowercased() == "videoobject",
            let path = video["contentUrl"] as? String,
            !Programme.auxiliaryLabel(video["name"] as? String ?? "") else { continue }
      collect(path,mime:video["encodingFormat"] as? String)
    }
    for array in doc.rows(#"\bsources["']?\s*[:=]\s*\[([^\]]+)\]"#) {
      for object in array[1].rows(#"\{([^{}]+)\}"#) {
        let data = object[1]
        guard let mime = data.take(#"\b(?:type|mimeType)["']?\s*:\s*["']([^"']+)["']"#),
              isPlaylist(mime) || isVideoFile(mime),
              let path = data.take(#"\b(?:file|url|src)["']?\s*:\s*["']([^"']+)["']"#) else { continue }
        collect(path,mime:mime)
      }
    }
    let fields = doc.rows(
      #"(?:\b(?:file|src|source|url|hls|videoUrl|playlist|manifest|contentUrl)["']?\s*:\s*|\b(?:file|hls|videoUrl|source|playlist)\s*=\s*|\b(?:sources|playlist|file)["']?\s*[:=]\s*\[\s*)["']([^"'<> ]+\.(?:srt|vtt|mp4|m4v|mov|m3u8)(?:[?#][^"'<> ]*)?)["']"#
    )
    for field in fields { collect(field[1]) }
    for array in doc.rows(#"\b(?:sources|playlist|file)["']?\s*[:=]\s*\[([^\]]+)\]"#) {
      for field in array[1].rows(#"(?:^|,)\s*['"]([^"'<> ]+)['"]"#) { collect(field[1]) }
    }
    var players = [URL]()
    var frames = [URL]()
    for row in doc.rows(#"<iframe\b([^>]+)>"#) {
      let tag = row[1]
      guard Programme.playerTag(tag),
        let url = HTML.link(tag.attr("data-src") ?? tag.attr("data-lazy-src") ?? tag.attr("data-iframe") ?? tag.attr("src"), at: page),
        url != page, Programme.allowed(url), !unique.contains(url) else { continue }
      if accepts(url) { collect(url.absoluteString); continue }
      unique.insert(url)
      let identified = tag.take(#"(player|video|embed|allowfullscreen|p2\.php)"#) != nil
      if identified { players.append(url) } else { frames.append(url) }
    }
    for index in subs.indices { subs[index].referer = page }
    let groups = Stream.fileGroups(doc,at:page,allowed:Set(streams).subtracting(playlists))
    let selected = streams.map { url in
      Stream(url:url,referer:page,captions:subs,playlist:playlists.contains(url),siblingFiles:groups[url] ?? [])
    }
    return (selected, players + frames, subs)
    }
}

struct Cue: Equatable, Sendable {
    let start: Double
    let end: Double
    let text: String
}

enum TimedText {
    static func time(_ text: String) -> Double? {
        let parts = text.replacingOccurrences(of: ",", with: ".").components(separatedBy: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var time: Double = 0
        for (i, p) in parts.enumerated() {
            guard let n = Double(p), n >= 0, n.isFinite, i == 0 || n < 60 else { return nil }
            time = time * 60 + n
        }
        return time < 604800 ? time : nil
    }

    static func decode(_ data: Data) throws -> [Cue] {
        guard data.count <= 4_000_000 else { throw Problem.captions }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? ""
        let normalized = text.replacingOccurrences(of: "\u{feff}", with: "").replacingOccurrences(
            of: "\r\n", with: "\n"
        ).replacingOccurrences(of: "\r", with: "\n")
        var result = [Cue]()
        for block in normalized.components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n")
            guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let pair = lines[i].components(separatedBy: "-->")
            guard pair.count == 2, let from = time(pair[0].trimmingCharacters(in: .whitespaces)),
                let part = pair[1].split(whereSeparator: \.isWhitespace).first, let to = time(String(part)), to > from
            else { continue }
            let words = lines.dropFirst(i + 1).map(\.plain).filter { !$0.isEmpty }.joined(separator: "\n")
            if !words.isEmpty { result.append(Cue(start: from, end: to, text: words)) }
        }
        guard !result.isEmpty else { throw Problem.captions }
        return result.sorted { $0.start < $1.start }
    }

    static func showing(_ cues: [Cue], at t: Double) -> String {
        var lo = 0
        var hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= t { lo = mid + 1 } else { hi = mid }
        }
        return cues[max(0, lo - 4)..<lo].filter { $0.end > t }.map(\.text).joined(separator: "\n")
    }

    static func stamp(_ t: Double) -> String {
        let ms = Int((t * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }

    static func webVTT(_ cues: [Cue], style:Int? = nil) -> String {
        let css = style.map { choice -> String in
            let size = choice == 1 ? "font-size: 135%; " : ""
            let background = choice >= 2 ? "transparent" : "rgba(0,0,0,0.75)"
            let shadow = choice == 2 ? "0 0 3px black, 1px 1px 2px black, -1px -1px 2px black" : "0 1px 2px black"
            return "STYLE\n::cue { " + size + "color: white; font-family: sans-serif; font-weight: bold; background-color: " + background + "; text-shadow: " + shadow + "; }\n\n"
        } ?? ""
        return "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n\n" + css
            + cues.map {
                let text = $0.text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(
                    of: "<", with: "&lt;")
                return "\(stamp($0.start)) --> \(stamp($0.end))\n\(text)\n\n"
            }.joined()
    }
}

enum SubtitleMode: String, CaseIterable, Codable {
    case off, lt, en, auto, transcribed

    func select(_ names: [String]) -> Int? {
        if self == .off || self == .transcribed { return nil }
        if self == .auto { return names.indices.first }
        let options = self == .lt ? ["lt", "lit", "lietuvi", "lithuanian"] : ["en", "eng", "angl", "english"]
        return names.firstIndex { name in
            let words = name.lowercased().split { !$0.isLetter }.map { String($0) }
            return words.contains { w in options.contains { term in w == term || term.count > 3 && w.hasPrefix(term) } }
        }
    }
}

enum TitleMatch {
    static func score(_ candidate: String, _ names: [String]) -> Double {
        let theirs = Set(candidate.split(separator: "-").map { String($0) })
        guard theirs.count > 1 else { return 0 }
        var best = 0.0
        for name in names {
            let ours = Set(name.split(separator: "-").map { String($0) })
            guard ours.count > 1 else { continue }
            let overlap = ours.intersection(theirs).count
            guard overlap > 1 else { continue }
            let value = Double(overlap) / Double(min(ours.count, theirs.count))
            if value > best { best = value }
        }
        return best >= 0.6 ? best : 0
    }
}

enum Filmux {
    static let home = URL(string: "https://filmux.to")!
    static let ccHosts = ["https://filmux.cc", "https://visifilmai.net", "https://103.155.93.198"].compactMap { URL(string:$0) }
    static func sameSite(_ final: URL, _ base: URL) -> Bool {
      guard final.scheme == "https", final.user == nil, final.password == nil, final.port == nil,
            let host = final.host?.lowercased(), let original = base.host?.lowercased() else { return false }
      if host == original { return true }
      return ccHosts.contains(where: { $0.host == original }) && ccHosts.contains(where: { $0.host == host })
    }
    static let ziuri = URL(string: "https://45.12.2.7")!
    static let filmaiTO = URL(string: "https://45.134.173.63")!

    static func queries(for work:Work) -> [String] {
        let names = work.providerTitles
        let numbered = work.series ? names.map { "\($0) \(work.seasonNumber ?? 1) sezonas" } : []
        let plain = work.title.contains(" / ") ? [] : [work.title]
        var seen = Set<String>()
        return Array((numbered + plain + names).filter {
            !$0.isEmpty && seen.insert(SeasonTitle.key($0)).inserted
        }.prefix(6))
    }

    static func searchURL(_ name: String, at home: URL = home) -> URL? {
        let query = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        var parts = URLComponents(url: home, resolvingAgainstBaseURL: false)!
        parts.path = "/"
        parts.queryItems = [
            URLQueryItem(name: "do", value: "search"),
            URLQueryItem(name: "subaction", value: "search"),
            URLQueryItem(name: "story", value: query),
        ]
        return parts.url
    }

    static func match(_ html: String, work: Work, at home: URL = home) -> URL? {
        let names = Visi.titles(work)
            .map { SeasonTitle.key(SeasonTitle.parse($0).title) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return nil }
        var matches = Set<URL>()
        var undated = Set<URL>()
        var conflicts = Set<URL>()
        var candidateYears = Set<String>()
        for row in html.rows(#"<a\b([^>]*)>(.*?)</a>"#) {
            guard let href = row[1].attr("href"),
                let url = HTML.link(href, at: home),
                url.host == home.host,
                url.path.range(of: #"^/\d+-[a-z0-9-]+\.html$"#, options: .regularExpression) != nil
            else { continue }
            let label = row[2].plain
            let slug = url.path.dropFirst().dropLast(5).split(separator: "-", maxSplits: 1)
                .last.map { String($0) } ?? ""
            let bareLabel = label.replacingOccurrences(
                of: #"\s*\((?:19|20)\d{2}\)\s*$"#, with: "", options: .regularExpression)
            let slugWords = slug.replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(
                    of: #"\b(online|\d+ sezonas|(?:19|20)\d{2})\b"#, with: "",
                    options: .regularExpression)
            let keys = [
                SeasonTitle.key(SeasonTitle.parse(bareLabel).title),
                SeasonTitle.key(slugWords),
            ]
            let year = label.take(#"\(((?:19|20)\d{2})\)"#)
                ?? row[1].attr("title")?.take(#"\(((?:19|20)\d{2})\)"#)
                ?? row[2].take(#"data-text="((?:19|20)\d{2})""#)
                ?? slug.take(#"\b((?:19|20)\d{2})\b"#)
            let typeLabel = bareLabel + " " + slug.replacingOccurrences(of:"-",with:" ")
            let series = typeLabel.take(#"(?i)\b(sezon|season|s\d{1,2}\b)"#) != nil
            // No season marker means unknown type, not "film": a show page
            // for season 1 often has no marker at all.
            guard series == work.series || work.series, keys.contains(where:names.contains) else { continue }
            if series, let season = typeLabel.lowercased().take(#"(\d{1,3})\s*(?:sezon|season)"#).flatMap(Int.init),
               season != (work.seasonNumber ?? 1) { continue }
            if series && (work.seasonNumber ?? 1) > 1 {
                guard let season = typeLabel.lowercased().take(#"(\d{1,3})\s*(?:sezon|season)"#).flatMap(Int.init),
                      season == work.seasonNumber else { continue }
            }
            if series, (work.seasonNumber ?? 1) > 1 {
                // A season page often uses the air year, not the show's premiere.
                // Keep it only as a unique fallback to an exact year.
                if year == work.displayYear { matches.insert(url) } else { undated.insert(url) }
            } else if let wanted = work.displayYear {
                if year == wanted { matches.insert(url) }
                if year == nil { undated.insert(url) }
                else if year != wanted { conflicts.insert(url) }
            } else {
                matches.insert(url)
                if let year { candidateYears.insert(year) }
            }
        }
        // Same title, different years, and we do not know our year:
        // that is a remake ambiguity, not a duplicate upload.
        if work.displayYear == nil, candidateYears.count > 1 { return nil }
        let choices = (matches.isEmpty ? undated : matches).subtracting(conflicts)
        return choices.sorted { $0.absoluteString < $1.absoluteString }.first
    }

    static func players(_ html: String, at page: URL) -> [URL] {
        var seen = Set<URL>()
        var result = [URL]()
        func add(_ raw: String?) {
            guard let url = HTML.link(raw, at: page), Programme.allowed(url),
                url.host?.hasSuffix("youtube.com") != true,
                url.host?.hasSuffix("youtu.be") != true,
                seen.insert(url).inserted
            else { return }
            result.append(url)
        }
        for row in html.rows(#"<(a|button|div|li|span)\b([^>]*)>(.*?)</\1>"#) {
            let label = row[3].plain
            guard label.range(
                of: #"^\d+\s*Grotuvas$"#, options: [.regularExpression, .caseInsensitive]) != nil
                || row[2].range(
                    of: #"grotuvas|player|embed"#, options: [.regularExpression, .caseInsensitive])
                    != nil && label.lowercased().contains("grotuvas")
            else { continue }
            add(row[2].attr("href") ?? row[2].attr("data-src") ?? row[2].attr("data-url")
                ?? row[2].attr("data-player") ?? row[2].attr("data-embed"))
            for hit in row[2].rows(#"['"](https?://[^'"]+)['"]"#) { add(hit[1]) }
            for hit in row[2].rows(#"['"](/[^'"]+)['"]"#) { add(hit[1]) }
        }
        // A button is often inside a wrapping div. Matching the entire outer
        // element loses the nested button and its own media attributes.
        for row in Programme.content(in:html).rows(#"<(?:button|li|span|div|a)\b([^>]+)>"#) {
            let attrs = row[1]
            guard Programme.playerTag(attrs) else { continue }
            let raw = attrs.attr("data-player") ?? attrs.attr("data-embed")
            if let raw, raw.hasPrefix("/") || raw.hasPrefix("https://") { add(raw) }
            let identifier = [attrs.attr("id"),attrs.attr("class"),attrs.attr("data-role")].compactMap{$0}.joined(separator:" ")
            if identifier.take(#"(grotuvas|player|embed)"#) != nil {
               add(attrs.attr("data-video") ?? attrs.attr("data-url") ?? attrs.attr("data-src"))
            }
        }
        for row in html.rows(#"<iframe\b([^>]+)>"#) {
            guard Programme.playerTag(row[1]) else { continue }
            add(row[1].attr("data-src") ?? row[1].attr("data-lazy-src") ?? row[1].attr("src"))
        }
        return result
    }
}
