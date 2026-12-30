import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Native HLS subtitles stay on the original master playlist. Only separate,
// finite, unencrypted WebVTT playlists are loaded here.
enum CaptionPlaylist {
  struct Part: Sendable { let url:URL; let offset:Double }

  // HLS subtitle URIs are relative to the final URL after redirects.
  // AVFoundation's native group always wins if it has selectable tracks.
  static func renditions(_ master:String, at base:URL, ref:URL?) -> [Caption] {
    guard master.hasPrefix("#EXTM3U") else { return [] }
    let used = Set(master.components(separatedBy:.newlines).compactMap { raw -> String? in
      guard raw.hasPrefix("#EXT-X-STREAM-INF:") else { return nil }
      return raw.take(#"(?:[:,])\s*SUBTITLES="([^"]+)""#)
    })
    var seen = Set<URL>()
    var captions = [Caption]()
    for row in master.components(separatedBy:.newlines) where row.hasPrefix("#EXT-X-MEDIA:") {
      guard row.take(#"(?:[:,])\s*TYPE=([A-Z-]+)"#) == "SUBTITLES",
            let group = row.take(#"(?:[:,])\s*GROUP-ID="([^"]+)""#),used.contains(group),
            row.take(#"(?:[:,])\s*FORCED=([A-Z]+)"#) != "YES",
            let path = row.take(#"(?:[:,])\s*URI="([^"]+)""#),
            let url = HTML.link(path,at:base), Programme.allowed(url),seen.insert(url).inserted else { continue }
      let name = row.take(#"(?:[:,])\s*NAME="([^"]+)""#) ?? row.take(#"(?:[:,])\s*LANGUAGE="([^"]+)""#) ?? url.lastPathComponent
      captions.append(Caption(name:name,url:url,referer:ref ?? base))
    }
    return captions
  }

  static func parts(_ text:String,base:URL) throws -> [Part] {
    guard text.hasPrefix("#EXTM3U"), text.contains("#EXT-X-ENDLIST"),
          !text.contains("#EXT-X-KEY"), !text.contains("#EXT-X-BYTERANGE"), !text.contains("#EXT-X-STREAM-INF")
    else { throw Problem.captions }
    var entries = [Part]()
    var duration:Double?
    var offset = 0.0
    for raw in text.components(separatedBy:.newlines) {
      let line = raw.trimmingCharacters(in:.whitespaces)
      if line.hasPrefix("#EXTINF:") {
        duration = line.take(#"^#EXTINF:([0-9.]+)"#).flatMap(Double.init)
      } else if !line.isEmpty && !line.hasPrefix("#") {
        guard let seconds = duration, seconds.isFinite, seconds > 0, offset + seconds <= 86400,
              let url = HTML.link(line,at:base), Programme.allowed(url),
              entries.count < 1500 else { throw Problem.captions }
        entries.append(Part(url:url,offset:offset))
        duration = nil
        offset += seconds
      }
    }
    guard !entries.isEmpty else { throw Problem.captions }
    return entries
  }

  static func timestamp(_ text:String) -> Double? {
    guard let line = text.take(#"(X-TIMESTAMP-MAP=[^\r\n]+)"#),
          let local = line.take(#"LOCAL:([0-9:.]+)"#).flatMap(TimedText.time),
          let pts = line.take(#"MPEGTS:(\d+)"#).flatMap(Double.init) else { return nil }
    return pts / 90000 - local
  }

  static func fetch(_ text:String,base:URL,ref:URL?) async throws -> [Cue] {
    let list = try parts(text,base:base)
    var result = [Cue]()
    var total = 0
    var initial:Double?
    for start in stride(from:0,to:list.count,by:6) {
      try Task.checkCancellation()
      let batch = try await withThrowingTaskGroup(of:(Int,Data).self) { tasks in
        for index in start..<min(start+6,list.count) {
          tasks.addTask {
            let (body,response) = try await Net.session.data(for:Net.request(list[index].url,ref:ref ?? base,seconds:6))
            let final = try Net.validate(response)
            guard Programme.allowed(final), body.count < 4_000_000 else { throw Problem.captions }
            return (index,body)
          }
        }
        var rows = [(Int,Data)]()
        for try await part in tasks { rows.append(part) }
        return rows.sorted { $0.0 < $1.0 }
      }
      for (index,data) in batch {
        total += data.count
        guard total <= 8_000_000 else { throw Problem.captions }
        let block = String(decoding:data,as:UTF8.self)
        guard block.prefix(16).contains("WEBVTT") else { throw Problem.captions }
        let clock = timestamp(block)
        if index == 0 { initial = clock }
        guard block.contains("-->") else { continue }
        let cues = try TimedText.decode(data)
        let shift = clock.flatMap { value in initial.map { value - $0 } } ?? 0
        for cue in cues {
          let item = Cue(start:max(0,cue.start+shift),end:cue.end+shift,text:cue.text)
          if item.end > item.start, !result.suffix(8).contains(item) { result.append(item) }
        }
      }
    }
    guard !result.isEmpty else { throw Problem.captions }
    return result.sorted { $0.start < $1.start }
  }
}
