import Foundation

// Restoration can overlap UIKit's full screen dismissal and the foreground transition.
struct PiPHandoff {
  private(set) var inPicture = false
  private(set) var restoring = false
  private(set) var detachedSince: Date?

  mutating func start() {
    inPicture = true
    detachedSince = nil
  }
  mutating func beginRestore() {
    restoring = true
    detachedSince = nil
  }
  mutating func finishRestore() {
    restoring = false
    detachedSince = nil
  }
  mutating func stop() {
    inPicture = false
    detachedSince = nil
  }
  mutating func shouldClose(detached: Bool, foreground: Bool, transitioning: Bool, now: Date,
                            external: Bool = false) -> Bool {
    guard detached, foreground, !transitioning, !inPicture, !restoring, !external else {
      detachedSince = nil
      return false
    }
    guard let since = detachedSince else { detachedSince = now; return false }
    return now.timeIntervalSince(since) >= 0.6
  }
}

enum HomeRoute: Hashable { case catalog, collections }

struct CategoryRoute: Hashable {
  var kind: Kind = .all
  var genre: Link?
}

// A metadata refresh must not replace a navigation destination under the user's finger.
struct TitleRoute: Hashable {
  let work: Work
  static func == (lhs: Self, rhs: Self) -> Bool { lhs.work.id == rhs.work.id }
  func hash(into hasher: inout Hasher) { hasher.combine(work.id) }
}

enum PosterPolicy {
  static func variants(_ url: URL, hero: Bool, person: Bool) -> [URL] {
    guard !url.isFileURL else { return [url] }
    guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { return [] }
    var choices = [URL]()
    if url.host == "image.tmdb.org" {
      let sizes = person ? ["w342", "h632"] : hero ? ["original", "w1280", "w780"] : ["w500", "w342"]
      for size in sizes {
        if let sized = URL(string:url.absoluteString.replacingOccurrences(
          of:#"/t/p/(?:w[0-9]+|h[0-9]+|original)/"#,with:"/t/p/\(size)/",options:.regularExpression)) {
          choices.append(sized)
        }
      }
    }
    if hero || url.host != "image.tmdb.org" { choices.append(HTML.upgraded(url)) }
    choices.append(url)
    if !hero { choices.append(HTML.upgraded(url)) }
    var seen = Set<URL>()
    return choices.filter { seen.insert($0).inserted }
  }

  static func score(width:Int,height:Int) -> Int {
    let edge = min(width, height * 2 / 3)
    return width > height ? edge / 2 : edge
  }
  static func accepts(width: Int, height: Int, local: Bool) -> Bool {
    let edge = local ? 16 : 60
    return (edge...24000).contains(width) && (edge...24000).contains(height)
      && width * height <= 120_000_000
  }

  static func fallback(_ work: Work) -> URL? {
    guard !work.path.hasPrefix("local/"), let id = ScreenMetadata.explicitID(work) else { return nil }
    return URL(string:"https://images.metahub.space/poster/medium/"+id+"/img")
  }
}

// Only actions that actually change the selected video may restart a quality lookup.
struct ProbeKey: Equatable {
  let workID: String
  let episode: Int?
  let server: ViewingServer
  let local: URL?
  let retry: Int
}

enum PlaybackPolicy {
  static func resume(_ position:Double,length:Double) -> Double {
    guard position.isFinite, position >= 1 else { return 0 }
    if length.isFinite && length > 0 && position >= length - 1 { return 0 }
    return position
  }
  static func published(_ episode:Episode, work:Work, server:ViewingServer, excluding:Set<URL>) -> [Stream] {
    guard work.series ? episode.number > 0 : episode.number == 0 else { return [] }
    let origin = episode.origin ?? work.listingURL
    var seen = excluding
    return episode.pages.compactMap { url -> Stream? in
      guard Media.accepts(url), Programme.allowed(url), seen.insert(url).inserted else { return nil }
      var stream = Stream(url:url,referer:origin)
      if stream.serverLabel == "Auto", origin == work.listingURL, origin != nil,
         let label = work.source, ViewingServer.native.contains(where:{$0.label == label}) {
        stream.server = label
      }
      guard server == .auto || stream.serverLabel == server.label else { return nil }
      return stream
    }
  }
}

enum FeaturePolicy {
  static func wide(width:Int, height:Int) -> Bool {
    width >= 960 && height >= 450 && Double(width) / Double(max(1,height)) >= 1.35
  }
  static func background(_ work:Work) -> URL? {
    guard let id = ScreenMetadata.explicitID(work) else { return nil }
    return URL(string:"https://images.metahub.space/background/large/" + id + "/img")
  }
}
