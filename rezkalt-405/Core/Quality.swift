import Foundation

struct QualityVariant: Hashable, Sendable, Identifiable {
    let height: Int
    let url: URL
    var bandwidth = 0
    var ultra = false
    var id: Int { ultra ? QualityPolicy.ultra : height }
    var label: String { QualityPolicy.name(id) }

    static func parse(_ master:String, at base:URL) -> [Self] {
      var rows = [Int:[Self]]()
      var height: Int?
      var rate = 0
      for raw in master.components(separatedBy:.newlines) {
        let line = raw.trimmingCharacters(in:.whitespaces)
        if line.hasPrefix("#EXT-X-STREAM-INF:") {
          height = line.take(#"RESOLUTION=\d+x(\d+)"#).flatMap(Int.init)
          rate = line.take(#"(?:[:,])\s*BANDWIDTH=(\d+)"#).flatMap(Int.init) ?? 0
        } else if let value = height, !line.isEmpty, !line.hasPrefix("#") {
          height = nil
          guard (100...8640).contains(value), let url = HTML.link(line,at:base),
                Programme.allowed(url) else { continue }
          rows[value, default:[]].append(Self(height:value,url:url,bandwidth:rate))
        }
      }
      var result = [Self]()
      for key in rows.keys.sorted() {
        let values = rows[key]!.sorted { $0.bandwidth < $1.bandwidth }
        guard let low = values.first, var high = values.last else { continue }
        // Only offer Ultra when the manifest actually advertises a second,
        // substantially higher bitrate for a distinct Full HD rendition.
        if key == 1080, low.bandwidth > 0, high.url != low.url,
           Double(high.bandwidth) >= 1.25 * Double(low.bandwidth) {
          result.append(low)
          high.ultra = true
        }
        result.append(high)
      }
      return result
    }
}

enum Fidelity {
    static func audioScore(_ formats: [UInt32]) -> Int {
        let priority = ["lpcm": 5, "alac": 5, "flac": 5, "ec-3": 4, "ac-3": 3, "aac ": 2, "aach": 2]
        return formats.map { code in
            let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
            return priority[String(decoding: bytes, as: UTF8.self)] ?? 0
        }.max() ?? 0
    }

    // AirPlay receivers (smart TVs) reliably decode AAC, usually AC-3;
    // E-AC-3 / lossless / DTS often arrive as silent video. Rank for the TV,
    // not for local fidelity, whenever playback is external.
    static func airPlayAudioScore(_ formats: [UInt32]) -> Int {
        let priority = ["aac ": 5, "aach": 5, "ac-3": 4, "ec-3": 2]
        return formats.map { code in
            let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
            return priority[String(decoding: bytes, as: UTF8.self)] ?? 0
        }.max() ?? 0
    }

    static func pixels(width: Double, height: Double) -> String? {
        guard width > 0, height > 0, width.isFinite, height.isFinite, width < 100000, height < 100000 else {
            return nil
        }
        return "\(Int(width.rounded())) × \(Int(height.rounded()))"
    }
}

enum VTTPlaylist {
    static func build(source: URL, master: String, cues: [Cue], duration: Double, language: String = "lt", style:Int = 0) throws -> [String: String] {
        guard source.scheme == "https", master.contains("#EXTM3U"), !cues.isEmpty,
            duration.isFinite, (0.01...86400).contains(duration)
        else { throw Problem.captions }
        let group = "rzimport"
        let tag =
            "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"\(group)\",NAME=\"RezkaLT\",LANGUAGE=\"\(language)\",AUTOSELECT=YES,DEFAULT=YES,FORCED=NO,CHARACTERISTICS=\"public.accessibility.transcribes-spoken-dialog\",URI=\"captions.m3u8\""
        var main = ["#EXTM3U", "#EXT-X-VERSION:6", "#EXT-X-INDEPENDENT-SEGMENTS", tag]
        if master.contains("#EXT-X-STREAM-INF:") {
            for part in master.components(separatedBy: .newlines) {
                var line = part.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line == "#EXTM3U" || line.hasPrefix("#EXT-X-VERSION")
                    || line.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES")
                    || line.hasPrefix("#EXT-X-MEDIA:TYPE=CLOSED-CAPTIONS")
                {
                    continue
                }
                if line.hasPrefix("#EXT-X-STREAM-INF:") {
                    line = line.replacingOccurrences(of: #",SUBTITLES="[^"]*""#, with: "", options: .regularExpression)
                    line = line.replacingOccurrences(of: #",CLOSED-CAPTIONS="[^"]*""#, with: ",CLOSED-CAPTIONS=NONE", options: .regularExpression)
                    line += ",SUBTITLES=\"\(group)\""
                } else if !line.hasPrefix("#") {
                    guard let resolved = HTML.link(line, at: source) else { throw Problem.captions }
                    line = resolved.absoluteString
                } else if let relative = line.take(#"URI="([^"]+)""#), let full = HTML.link(relative, at: source) {
                    line = line.replacingOccurrences(of: "URI=\"\(relative)\"", with: "URI=\"\(full.absoluteString)\"")
                }
                main.append(line)
            }
        } else {
            main += ["#EXT-X-STREAM-INF:BANDWIDTH=80000000,CLOSED-CAPTIONS=NONE,SUBTITLES=\"\(group)\"", source.absoluteString]
        }
        let step = 10.0
        var subs = [
            "#EXTM3U", "#EXT-X-VERSION:6", "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-TARGETDURATION:10",
            "#EXT-X-MEDIA-SEQUENCE:0",
        ]
        var files = ["main.m3u8": main.joined(separator: "\n") + "\n"]
        var position = 0
        for index in 0..<Int(ceil(duration / step)) {
            let from = Double(index) * step
            let to = min(duration, from + step)
            let name = "part\(index).vtt"
            while position < cues.count && cues[position].end <= from { position += 1 }
            let slice = cues[position...].prefix { $0.start < to }.filter { $0.end > from }
            files[name] = TimedText.webVTT(slice,style:style)
            subs += ["#EXTINF:\(to - from),", name]
        }
        files["captions.m3u8"] = (subs + ["#EXT-X-ENDLIST", ""]).joined(separator: "\n")
        return files
    }
}

enum RelayPlaylist {
    static func token(_ url: URL) -> String {
        let body = Data(url.absoluteString.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let ext = url.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        return ext.isEmpty ? body : body + "." + ext
    }

    static func untoken(_ value: String) -> URL? {
        let stripped = value.split(separator: ".", maxSplits: 1).first.map(String.init) ?? value
        var text = stripped.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text),
            let raw = String(data: data, encoding: .utf8),
            let url = URL(string: raw), url.scheme == "https", url.host != nil,
            url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    static func rewrite(_ master: String, base: URL, prefix: String, captions: Bool, language: String = "lt") -> String {
        let group = "rzimport"
        var lines = ["#EXTM3U", "#EXT-X-VERSION:6", "#EXT-X-INDEPENDENT-SEGMENTS"]
        if captions {
            lines.append(
                "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"\(group)\",NAME=\"RezkaLT\",LANGUAGE=\"\(language)\",AUTOSELECT=YES,DEFAULT=YES,FORCED=NO,CHARACTERISTICS=\"public.accessibility.transcribes-spoken-dialog\",URI=\"captions.m3u8\"")
        }
        let variant = master.contains("#EXT-X-STREAM-INF:")
        if !variant {
            var info = "#EXT-X-STREAM-INF:BANDWIDTH=80000000"
            if captions { info += ",CLOSED-CAPTIONS=NONE,SUBTITLES=\"\(group)\"" }
            lines += [info, prefix + token(base)]
            return lines.joined(separator: "\n") + "\n"
        }
        for part in master.components(separatedBy: .newlines) {
            var line = part.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line == "#EXTM3U" || line.hasPrefix("#EXT-X-VERSION") {
                continue
            }
            if captions && line.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES") { continue }
            if captions && line.hasPrefix("#EXT-X-MEDIA:TYPE=CLOSED-CAPTIONS") { continue }
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                if captions {
                    line = line.replacingOccurrences(
                        of: #",SUBTITLES="[^"]*""#, with: "", options: .regularExpression)
                    line = line.replacingOccurrences(
                        of: #",CLOSED-CAPTIONS="[^"]*""#, with: ",CLOSED-CAPTIONS=NONE",
                        options: .regularExpression)
                    line += ",SUBTITLES=\"\(group)\""
                }
            } else if !line.hasPrefix("#") {
                guard let resolved = HTML.link(line, at: base) else { continue }
                line = prefix + token(resolved)
            } else if let relative = line.take(#"URI="([^"]+)""#),
                let full = HTML.link(relative, at: base)
            {
                line = line.replacingOccurrences(
                    of: "URI=\"\(relative)\"", with: "URI=\"\(prefix + token(full))\"")
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func media(_ playlist: String, base: URL, prefix: String) -> String {
        var lines = [String]()
        for part in playlist.components(separatedBy: .newlines) {
            var line = part.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if !line.hasPrefix("#") {
                guard let resolved = HTML.link(line, at: base) else { continue }
                line = prefix + token(resolved)
            } else if let relative = line.take(#"URI="([^"]+)""#),
                let full = HTML.link(relative, at: base)
            {
                line = line.replacingOccurrences(
                    of: "URI=\"\(relative)\"", with: "URI=\"\(prefix + token(full))\"")
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
