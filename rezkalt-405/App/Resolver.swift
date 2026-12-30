import AVFoundation
import Foundation
import Security
import WebKit

private final class WarmAsset: NSObject {
  static let store: NSCache<NSString, WarmAsset> = {
    let cache = NSCache<NSString, WarmAsset>()
    cache.countLimit = 8
    return cache
  }()
  let asset: AVURLAsset
  let time = Date()
  init(_ asset: AVURLAsset) { self.asset = asset }
}

extension Stream {
  private var assetKey: NSString {
    (url.absoluteString + "\n" + (referer?.absoluteString ?? "")) as NSString
  }

  func keep(_ asset: AVURLAsset) {
    guard !url.isFileURL, !Task.isCancelled else { return }
    WarmAsset.store.setObject(WarmAsset(asset), forKey: assetKey)
  }

  func invalidateAsset() { WarmAsset.store.removeObject(forKey: assetKey) }

  func request() -> URLRequest { Net.request(url, ref: referer, seconds: 60) }

  func asset() -> AVURLAsset {
    if url.isFileURL || server == "Direct media" { return AVURLAsset(url: url) }
    if let hit = WarmAsset.store.object(forKey: assetKey), Date().timeIntervalSince(hit.time) < 60 {
      return hit.asset
    }
    var values: [String: Any] = [AVURLAssetHTTPUserAgentKey: Net.agent]
    if let cookies = HTTPCookieStorage.shared.cookies(for: url) {
      values[AVURLAssetHTTPCookiesKey] = cookies
    }
    if let referer { values["AVURLAssetHTTPHeaderFieldsKey"] = ["Referer": referer.absoluteString] }
    return AVURLAsset(url: url, options: values)
  }
}

struct Facts: Equatable, Sendable {
  var quality: String?
  var minutes: Int?
  var voices = [String]()
  var captions = [String]()
  var variants = [QualityVariant]()
  var textRenditions = [Caption]()

  static func read(_ source: Stream) async -> Self {
    async let master = masterText(source)
    var facts = await Deadline.value(3.2, { await gather(source) }) ?? Self()
    if facts.captions.isEmpty { facts.captions = source.captions.map(\.name) }
    if let (text,base) = await master {
      facts.variants = variants(text,at:base)
      facts.textRenditions = CaptionPlaylist.renditions(text,at:base,ref:source.referer)
      if facts.captions.isEmpty { facts.captions = facts.textRenditions.map(\.name) }
    }
    if !source.hls && !source.fileVariants.isEmpty { facts.variants = source.fileVariants }
    if facts.variants.isEmpty {
      let measured = facts.quality.flatMap { Int($0.dropLast()) }
      if let value = measured ?? (source.hls ? nil : source.rank), (100...8640).contains(value) {
        facts.variants = [QualityVariant(height:value,url:source.url)]
      }
    }
    return facts
  }

  // Measure files instead of trusting labels such as "HD". Keep a different
  // resolution only if its duration matches the selected programme.
  static func verifiedFiles(_ input:Stream) async -> Stream {
    guard !input.hls, input.siblingFiles.contains(input.url), input.siblingFiles.count > 1 else { return input }
    let measurements = await withTaskGroup(of:(URL,Int,Double)?.self,returning:[(URL,Int,Double)].self) { group in
      for url in input.siblingFiles {
        group.addTask {
          let stream = Stream(url:url,referer:input.referer)
          return try? await Deadline.run(3.2) { () async throws -> (URL,Int,Double) in
            let asset = stream.asset()
            async let video = videoHeight(asset)
            async let duration = asset.load(.duration)
            guard try await asset.load(.isPlayable), let height = await video,
                  (100...8640).contains(height) else { throw Problem.stream }
            let length = try await duration
            guard length.seconds.isFinite, length.seconds > 0 else { throw Problem.stream }
            try Task.checkCancellation()
            stream.keep(asset)
            return (url,height,length.seconds)
          }
        }
      }
      var measured = [(URL,Int,Double)]()
      for await item in group { if let item { measured.append(item) } }
      return measured
    }
    guard let original = measurements.first(where: { $0.0 == input.url }) else { return input }
    var chosen = [original.1: QualityVariant(height:original.1,url:original.0)]
    for (url,height,length) in measurements where abs(length-original.2) < max(2,original.2*0.002) && chosen[height] == nil {
      chosen[height] = QualityVariant(height:height,url:url)
    }
    var output = input
    output.fileVariants = chosen.values.sorted { $0.height < $1.height }
    return output
  }

  private static func gather(_ source: Stream) async -> Self {
    let asset = source.asset()
    async let duration = asset.load(.duration)
    async let videoSize = videoHeight(asset)
    async let audible = asset.loadMediaSelectionGroup(for: .audible)
    async let legible = asset.loadMediaSelectionGroup(for: .legible)
    var facts = Self()
    if let time = try? await duration, time.seconds.isFinite, (30...86400).contains(time.seconds) {
      facts.minutes = Int((time.seconds / 60).rounded())
    }
    if let height = await videoSize { facts.quality = "\(height)p" }
    if let group = try? await audible {
      facts.voices = group.options.enumerated().map { index,option in
        if let label = LanguageLabel.label(
          name: option.displayName, tag: option.extendedLanguageTag ?? option.locale?.identifier,
          lithuanian: UserDefaults.standard.string(forKey: "language") != "en") { return label }
        if !option.displayName.lowercased().contains("unknown") { return option.displayName }
        return group.options.count == 1 ? "Auto" : "Audio " + String(index+1)
      }
    } else if let audio = try? await asset.loadTracks(withMediaType: .audio).first,
      let tag = try? await audio.load(.extendedLanguageTag), tag != "und"
    {
      facts.voices = [LanguageLabel.label(name: nil, tag: tag,
        lithuanian: UserDefaults.standard.string(forKey: "language") != "en") ?? tag]
    }
    if let group = try? await legible {
      facts.captions = group.options.map(\.displayName)
    }
    facts.captions += source.captions.map(\.name)
    return facts
  }

  private static func videoHeight(_ asset: AVURLAsset) async -> Int? {
    guard let video = try? await asset.loadTracks(withMediaType: .video).first,
      let size = try? await video.load(.naturalSize), size.height > 0
    else { return nil }
    return Int(size.height.rounded())
  }

  private static func masterText(_ source: Stream) async -> (String, URL)? {
    guard source.hls else { return nil }
    return try? await Net.text(source.url,ref:source.referer,seconds:3.5)
  }
}

extension Facts {
  static func variants(_ master: String, at base: URL) -> [QualityVariant] {
    QualityVariant.parse(master,at:base)
  }
}

private final class PageFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()
  private var response: URLResponse?
  private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
  private var task: URLSessionDataTask?
  private var session: URLSession?


  func run(_ request: URLRequest) async throws -> (Data, URLResponse) {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = true
        config.httpMaximumConnectionsPerHost = 12
        config.timeoutIntervalForResource = 15
        config.waitsForConnectivity = false
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        lock.lock()
        self.continuation = continuation
        self.session = session
        task = session.dataTask(with: request)
        let running = task
        lock.unlock()
        running?.resume()
      }
    } onCancel: {
      lock.lock()
      let running = task
      lock.unlock()
      running?.cancel()
    }
  }

  private func finish(_ result: Result<(Data, URLResponse), Error>) {
    lock.lock()
    let waiting = continuation
    continuation = nil
    let current = session
    session = nil
    task = nil
    lock.unlock()
    guard let waiting else { return }
    current?.invalidateAndCancel()
    waiting.resume(with: result)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    lock.lock()
    self.response = response
    lock.unlock()
    let mime = response.mimeType?.lowercased() ?? ""
    let media = mime.contains("mpegurl")
      || ["video/mp4", "video/quicktime", "video/x-m4v"].contains(mime)
      || (response.url.map(Media.accepts) ?? false)
    if media || response.expectedContentLength > 3_000_000 {
      completionHandler(.cancel)
      finish(.success((Data(), response)))
      return
    }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
    lock.lock()
    data.append(chunk)
    let over = data.count > 3_000_000
    lock.unlock()
    if over {
      dataTask.cancel()
      finish(.failure(Problem.page))
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    lock.lock()
    let body = data
    let head = response
    lock.unlock()
    if let error {
      finish(.failure(error))
    } else if let head {
      finish(.success((body, head)))
    } else {
      finish(.failure(Problem.page))
    }
  }


}

enum Resolver {
  @MainActor private static func checkItem(_ asset: AVURLAsset, work: Work?) async throws -> Bool {
    let candidate = AVPlayerItem(asset: asset)
    candidate.preferredForwardBufferDuration = 1.5
    let player = AVPlayer()
    player.allowsExternalPlayback = false
    player.isMuted = true
    player.replaceCurrentItem(with: candidate)
    defer { player.replaceCurrentItem(with: nil) }
    for _ in 0..<115 {
      try Task.checkCancellation()
      if candidate.status == .failed { return false }
      if candidate.status == .readyToPlay {
        let seconds = candidate.duration.seconds
        if let work, seconds.isFinite, seconds > 0, !Programme.duration(seconds, for: work) { return false }
        if candidate.presentationSize.height > 0 { return true }
        if candidate.tracks.contains(where: { $0.isEnabled && $0.assetTrack?.mediaType == .video }) { return true }
      }
      try await Task.sleep(for: .milliseconds(55))
    }
    return false
  }

  static func ready(_ stream: Stream, for work: Work? = nil) async -> Bool {
    do {
      return try await Deadline.run(10) {
        try Task.checkCancellation()
        if work != nil && !Programme.allowed(stream.url) { return false }
        let item = stream.asset()
        if stream.hls, let work {
          // Some manifests defer the asset flag until an item is attached.
          let playable = try? await Deadline.run(1.8) { try await item.load(.isPlayable) }
          if playable != true {
            guard try await checkItem(item,work:work) else { return false }
            try Task.checkCancellation()
            stream.keep(item)
            return true
          }
          // HLS can expose a video track before a playlist duration, or vice versa.
          let hasTrack = await Deadline.value(1.2) {
            ((try? await item.loadTracks(withMediaType:.video)) ?? []).isEmpty == false
          } ?? false
          if hasTrack {
            if let time = try? await Deadline.run(1.4,{ try await item.load(.duration) }),
               time.seconds.isFinite, time.seconds > 0, !Programme.duration(time.seconds,for:work) { return false }
          } else {
            guard try await checkItem(item,work:work) else { return false }
          }
        } else {
          // A cold asset can defer its track list. Confirm with a muted item
          // before letting a different provider's error end the search.
          let valid = await Deadline.value(3.2) {
            async let playable = item.load(.isPlayable)
            async let tracks = item.loadTracks(withMediaType:.video)
            let videos = (try? await tracks) ?? []
            let enabled = (try? await playable) == true
            return enabled && (!videos.isEmpty || stream.hls)
          }
          if valid != true {
            try Task.checkCancellation()
            guard try await checkItem(item,work:work) else { return false }
          }
          if let work, let duration = try? await Deadline.run(1.6,{ try await item.load(.duration) }),
             duration.seconds.isFinite, duration.seconds > 0, !Programme.duration(duration.seconds,for:work) { return false }
        }
        try Task.checkCancellation()
        stream.keep(item)
        return true
      }
    } catch { return false }
  }

  static func first(_ streams: [Stream], work: Work, excluding: Set<URL>) async -> Stream? {
    var seen = excluding
    let ranked = streams.filter {
      Programme.allowed($0.url) && seen.insert($0.url).inserted
    }.sorted { $0.rank > $1.rank }
    let limit = min(12, ranked.count)
    if limit == 0 { return nil }
    return await withTaskGroup(of: Stream?.self) { group in
      var next = 0
      while next < min(4, limit) {
        let source = ranked[next]
        group.addTask { await ready(source, for: work) ? source : nil }
        next += 1
      }
      for await result in group {
        if Task.isCancelled { group.cancelAll(); return nil }
        if let result {
          group.cancelAll()
          return result
        }
        if next < limit {
          let source = ranked[next]
          group.addTask { await ready(source, for: work) ? source : nil }
          next += 1
        }
      }
      return nil
    }
  }

  static func follow(_ address: URL, ref: URL, depth: Int, work: Work, excluding: Set<URL>, server: String = "Auto") async throws
    -> Stream
  {
    try Task.checkCancellation()
    guard Programme.allowed(address), !excluding.contains(address) else { throw Problem.stream }
    if Media.accepts(address) {
      let stream = Stream(url: address, referer: ref, server: server)
      guard await ready(stream, for: work) else { throw Problem.stream }
      return stream
    }
    let request = Net.request(address, ref: ref, seconds: 6)
    let (data, response) = try await PageFetch().run(request)
    let final = try Net.validate(response)
    guard Programme.allowed(final), !excluding.contains(final) else { throw Problem.stream }
    let mime = response.mimeType?.lowercased() ?? ""
    let playlist = mime.contains("mpegurl")
    if Media.accepts(final) || playlist || ["video/mp4","video/quicktime","video/x-m4v"].contains(mime) {
      let stream = Stream(url: final, referer: ref, playlist: playlist, server: server)
      guard await ready(stream, for: work) else { throw Problem.stream }
      return stream
    }
    guard response.expectedContentLength <= 3_000_000, data.count <= 3_000_000 else {
      throw Problem.page
    }
    try Task.checkCancellation()
    let body = String(decoding:data,as:UTF8.self)
    guard !ProviderPage.challenge(body) else { throw Problem.verification }
    let found = Media.sources(body,from:final)
    let hit = await withTaskGroup(of: Stream?.self, returning: Stream?.self) { group in
      if !found.streams.isEmpty {
        group.addTask { await first(found.streams, work: work, excluding: excluding) }
      }
      if depth < 2 {
        let frames = found.frames.filter { $0 != final && $0 != ref && !excluding.contains($0) }
        for child in frames.prefix(depth == 0 ? 3 : 2) {
          group.addTask {
            try? await follow(child, ref: final, depth: depth + 1, work: work, excluding: excluding, server: server)
          }
        }
      }
      for await result in group {
        if var result {
          group.cancelAll()
          result.captions = Caption.merged(result.captions,found.captions)
          if result.server == nil { result.server = server }
          return result
        }
      }
      return nil
    }
    guard let hit else { throw Problem.stream }
    return hit
  }

  static func resolve(
    _ episode: Episode, work: Work, excluding: Set<URL> = [],
    server: ViewingServer = .auto, solo: Bool = false
  ) async throws -> Stream {
    guard work.series ? episode.number > 0 : episode.number == 0 else { throw Problem.stream }
    let publishedFiles = PlaybackPolicy.published(episode,work:work,server:server,excluding:excluding)
    var candidates: [ViewingServer] = server == .auto ? ViewingServer.native : [server]
    if let label = work.source, let i = candidates.firstIndex(where:{ $0.label == label }) {
      let selected = candidates.remove(at:i)
      candidates.insert(selected,at:0)
    }
    let order = (publishedFiles.isEmpty ? [] : [ViewingServer.auto]) + candidates
    return try await Deadline.run(server == .auto ? 21 : 18) {
      try await Deadline.firstValid(order) { choice -> Stream in
        if choice == .auto {
          guard let result = await first(publishedFiles,work:work,excluding:excluding) else { throw Problem.stream }
          return result
        }
        let offset = order.firstIndex(of:choice) ?? 0
        if offset > 0 { try await Task.sleep(for:.milliseconds(offset * 90)) }
        let stream: Stream
        switch choice {
        case .lookMovie: stream = try await look(episode,work:work,excluding:excluding)
        case .huraWatch, .movy: stream = try await interactive(choice,episode,work:work,excluding:excluding)
        case .filmux: stream = try await dle(episode, work: work, excluding: excluding, home: Filmux.home, label: "Filmux")
        case .ziuri: stream = try await dle(episode, work: work, excluding: excluding, home: Filmux.ziuri, label: "Ziuri")
        case .filmaiTO: stream = try await dle(episode, work: work, excluding: excluding, home: Filmux.filmaiTO, label: "FilmaiTO")
        case .filmuxCC:
          stream = try await Deadline.firstValid(Filmux.ccHosts) { mirror -> Stream in
            try await dle(episode,work:work,excluding:excluding,home:mirror,label:choice.label)
          }
        case .cineLite, .sevenMovies:
          stream = try await published(choice,episode,work:work,excluding:excluding)
        case .auto: throw Problem.stream
        }
        guard !excluding.contains(stream.url), stream.serverLabel == choice.label else { throw Problem.stream }
        var result = stream
        result.siblingFiles.removeAll { excluding.contains($0) }
        return await Facts.verifiedFiles(result)
      }
    }
  }

  static func dle(_ episode: Episode, work: Work, excluding: Set<URL>, home: URL, label: String) async throws -> Stream {
    let names = Filmux.queries(for:work)
    let detail: URL?
    if let url = work.address(at:home) ?? episode.origin,
       url.host == home.host, Filmux.sameSite(url,home), url.path.hasSuffix(".html") {
      detail = url
    } else {
      detail = try await Deadline.firstValid(names) { name -> URL in
        guard let url = Filmux.searchURL(name,at:home) else { throw Problem.missing }
        let (html,final) = try await Net.text(url,seconds:5)
        guard Filmux.sameSite(final,home) else { throw Problem.page }
        guard !ProviderPage.challenge(html) else { throw Problem.verification }
        let hits = IndependentCatalog.parse(html,at:final).items.filter { row in
          !work.series || (row.seasonNumber ?? 1) == (work.seasonNumber ?? 1)
        }
        if let exact = work.providerMatch(hits) { return exact }
        guard let match = Filmux.match(html,work:work,at:final) else { throw Problem.missing }
        return match
      }
    }
    guard let detail else { throw Problem.missing }
    let (html,page) = try await Net.text(detail,seconds:9)
    guard Filmux.sameSite(page,home), page.path == detail.path else { throw Problem.page }
    guard !ProviderPage.challenge(html) else { throw Problem.verification }
    #if os(macOS)
    if let label = Net.testServer { print("CHECK \(label) release=\(Filmux.movieYear(in:html) ?? "unspecified")") }
    #endif
    guard Filmux.compatible(work,page:html) else { throw Problem.missing }
    return try await withThrowingTaskGroup(of: Result<Stream, Problem>.self) { group in
      let season = work.seasonNumber ?? 1
      let declared = work.series
        ? PublishedRoutes.sources(PublishedRoutes.entries(html),at:page,season:season,episode:episode.number)
        : Media.sources(html,from:page)
      for var stream in declared.streams.prefix(4)
      where !excluding.contains(stream.url) {
        stream.server = label
        let candidate = stream
        group.addTask {
          do {
            guard await ready(candidate, for: work) else { throw Problem.stream }
            return .success(candidate)
          } catch { return .failure(Problem.classify(error)) }
        }
      }
      let knownPages = episode.origin?.host == home.host ? episode.pages : []
      let pages = work.series
        ? (HTML.episodes(html,series:true,base:page,season:season).first { $0.number == episode.number }?.pages ?? [])
        : Filmux.players(html, at: page)
      var visited = excluding.union(declared.streams.prefix(4).map(\.url))
      visited.insert(page)
      let links = (declared.frames + knownPages + pages).filter { visited.insert($0).inserted }
      for player in links.prefix(10) {
        group.addTask {
          do {
            return .success(
              try await follow(
                player, ref: page, depth: 0, work: work, excluding: excluding,
                server: label))
          } catch { return .failure(Problem.classify(error)) }
        }
      }
      group.addTask {
        do {
          let probe = await WebProbe()
          let stream = try await probe.read(
            page, ref: home, work: work, excluding: excluding,
            clicks: work.series ? ["text:\(episode.number) Serija"] : [],
            server: label)
          return .success(stream)
        } catch { return .failure(Problem.classify(error)) }
      }
      var last = Problem.stream
      for try await outcome in group {
        switch outcome {
        case .success(var source):
          group.cancelAll()
          source.captions = Caption.merged(source.captions, declared.captions)
          return source
        case .failure(let issue):
          if issue == .verification || (issue == .blocked && last != .verification) || last == .stream { last = issue }
        }
      }
      throw last
    }
  }


}

@MainActor
final class WebProbe: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
  private let channel = AsyncStream<Stream>.makeStream()
  private var seen = [URL: [Caption]]()
  private var probeServer = "Auto"
  private var mainHost: String?
  private var readyToInspect = false

  func read(
    _ url: URL, ref: URL, work: Work, excluding: Set<URL>, clicks: [String] = [],
    server: String = "Auto"
  ) async throws -> Stream {
    try Task.checkCancellation()
    probeServer = server
    mainHost = url.host
    readyToInspect = clicks.isEmpty
    let setup = WKWebViewConfiguration()
    setup.websiteDataStore = .nonPersistent()
    #if os(iOS)
    setup.allowsInlineMediaPlayback = true
    #endif
    setup.mediaTypesRequiringUserActionForPlayback = []
    let controller = setup.userContentController
    setup.preferences.javaScriptCanOpenWindowsAutomatically = false
    controller.add(self, contentWorld: .defaultClient, name: "media")
    controller.addUserScript(
      WKUserScript(source: Self.scan, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
    if !clicks.isEmpty {
      let list = String(decoding: try JSONEncoder().encode(clicks), as: UTF8.self)
      let select = #"""
        (()=>{
          const choices=\#(list);let next=0
          let count=0
          const timer=setInterval(()=>{
            if(++count>=31){clearInterval(timer);return}
            const choice=choices[next]
              const control=choice.startsWith('text:')
                ? [...document.querySelectorAll('button,[role=tab],[data-episode],li[data-id]')]
                  .find(node=>(node.textContent||'').trim().toLowerCase()===choice.slice(5).toLowerCase())
                : document.querySelector(choice)
              if(!control||control.closest('a[href],form,[data-ad],.ad,.ads,.banner,.advertisement'))return
              if(++next===choices.length){
                clearInterval(timer)
                window.webkit.messageHandlers.media.postMessage({selected:true})
              }
              control.click()
          },230)
        })()
        """#
      controller.addUserScript(WKUserScript(
        source: select, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    }
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 375, height: 210), configuration: setup)
    view.customUserAgent = Net.agent
    view.navigationDelegate = self
    let deadline = Task {
      try await Task.sleep(for: .seconds(9))
      channel.continuation.finish()
    }
    defer {
      deadline.cancel()
      view.stopLoading()
      controller.removeScriptMessageHandler(forName: "media", contentWorld: .defaultClient)
      channel.continuation.finish()
    }
    try Task.checkCancellation()
    view.load(Net.request(url, ref: ref))
    let hits = AsyncStream<Stream>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let listener = Task {
      defer { hits.continuation.finish() }
      await withTaskGroup(of: Void.self) { checks in
        var pending = 0
        for await candidate in self.channel.stream {
          if Task.isCancelled { break }
          guard !excluding.contains(candidate.url) else { continue }
          if pending >= 3 { await checks.next(); pending -= 1 }
          if Task.isCancelled { break }
          pending += 1
          checks.addTask {
            if await Resolver.ready(candidate, for: work), !Task.isCancelled {
              hits.continuation.yield(candidate)
            }
          }
        }
      }
    }
    defer { listener.cancel() }
    for await match in hits.stream {
      try Task.checkCancellation()
      if match.captions.isEmpty { try await Task.sleep(for:.milliseconds(90)) }
      var stream = match
      stream.captions = seen[match.url] ?? match.captions
      return stream
    }
    try Task.checkCancellation()
    #if os(macOS)
    if let label = Net.testServer { print("CHECK \(label) mediaCandidates=\(seen.count)") }
    #endif
    throw problem ?? Problem.stream
  }

  private var problem:Problem?

  func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {
    guard let title = webView.title, ProviderPage.challenge("<title>"+title+"</title>") else { return }
    problem = .verification
    channel.continuation.finish()
  }

  func webView(_ webView:WKWebView, decidePolicyFor response:WKNavigationResponse,
               decisionHandler:@escaping(WKNavigationResponsePolicy)->Void) {
    if response.isForMainFrame {
      do { _ = try Net.validate(response.response) }
      catch {
        problem = Problem.classify(error)
        channel.continuation.finish()
        decisionHandler(.cancel)
        return
      }
    }
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    if (error as NSError).code == NSURLErrorCancelled { return }
    problem = Problem.classify(error)
    channel.continuation.finish()
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    let permitted =
      action.request.url.map(Programme.allowed) == true && action.targetFrame != nil
      && action.navigationType != .linkActivated
      && (action.targetFrame?.isMainFrame == false || action.request.url?.host == mainHost)
    decisionHandler(permitted ? .allow : .cancel)
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    if message.frameInfo.isMainFrame, message.frameInfo.request.url?.host == mainHost,
       (message.body as? [String:Bool])?["selected"] == true { readyToInspect = true; return }
    guard readyToInspect, let source = message.frameInfo.request.url, Programme.allowed(source),
      let values = message.body as? [String: Any], let raw = values["url"] as? String,
      let url = HTML.link(raw, at: source),
      Media.accepts(url) || Media.isPlaylist(values["type"] as? String) || Media.isVideoFile(values["type"] as? String),
      Programme.allowed(url),
      seen.count < 12 || seen[url] != nil
    else { return }
    let captions = (values["tracks"] as? [[String: String]] ?? []).compactMap { row -> Caption? in
      guard let track = HTML.link(row["src"], at: source), Programme.allowed(track) else { return nil }
      return Caption(name: row["name"] ?? track.lastPathComponent, url: track, referer:source)
    }
    if seen[url] != nil {
      seen[url] = Caption.merged(seen[url] ?? [], captions)
      return
    }
    seen[url] = captions
    channel.continuation.yield(Stream(url:url,referer:source,captions:captions,playlist:Media.isPlaylist(values["type"] as? String),server:probeServer))
  }

  static let scan = #"""
    (()=>{
      const sent=new Map(), tried=new WeakSet()
      const extra=/(?:^|[^a-z0-9])(?:ads?|advert\w*|adslot|adserver|adplayer|adcontainer|video-ads?|promo|banner|reklam\w*|preroll|postroll|midroll|vast|vpaid|ima-ad|trailer|preview|teaser|sponsored)(?:[^a-z0-9]|$)/i
      const allowed=node=>{
        for(let n=node;n&&n!==document.body;n=n.parentElement){
          if(extra.test([n.className,n.id,n.getAttribute('data-role'),n.getAttribute('title')].join(' ')))return false
          if(['width','height'].some(a=>/^(?:0|1|2)$/.test(n.getAttribute(a)||'')))return false
        }
        return true
      }
      const emit=(url,video,type="")=>{
        if(!url||(!/\.(m3u8|mp4|m4v|mov)([?#]|$)/i.test(url)&&!/mpegurl|^(?:hls|m3u8|mp4)$|^video\/(?:mp4|quicktime|x-m4v)/i.test(type))||(!sent.has(url)&&sent.size>=24))return
        let link
        try{link=new URL(url,document.baseURI)}catch{return}
        if(link.protocol!=='https:'||extra.test(link.host+link.pathname))return
        const tracks=[...video.querySelectorAll('track')].filter(t=>['subtitles','captions'].includes(t.kind)).flatMap(t=>{
          const raw=t.getAttribute('src')||t.getAttribute('data-src')||t.getAttribute('data-file')
          if(!raw)return []
          try{return [{name:t.label||t.srclang||raw.split('/').pop(),src:new URL(raw,document.baseURI).href}]}catch{return []}
        })
        const fingerprint=JSON.stringify(tracks)
        if(sent.get(url)===fingerprint)return
        sent.set(url,fingerprint)
        window.webkit.messageHandlers.media.postMessage({url:link.href,tracks,type})
      }
      const scan=()=>{
        for(const video of document.querySelectorAll('video')){
          if(!allowed(video))continue
          emit(video.currentSrc,video)
          emit(video.src||video.getAttribute('data-src'),video,video.getAttribute('type')||'')
          for(const key of ['data-hls','data-file','data-src'])emit(video.getAttribute(key),video,key==='data-hls'?'hls':video.type||'')
          for(const src of video.querySelectorAll('source'))if(allowed(src))emit(src.src||src.getAttribute('data-src')||src.getAttribute('data-file'),video,src.type)
          if(document.readyState==='loading'||tried.has(video))continue
          const player=video.closest('.video-js,.jwplayer,.plyr')
          const control=player&&player.querySelector('.vjs-big-play-button,.jw-icon-display,button[data-plyr="play"]')
          if(control&&allowed(control)&&!control.closest('a')&&!control.form){
            tried.add(video)
            control.click()
          }
        }
      }
      let pending=false
      const changed=()=>{
        if(!pending){
          pending=true
          queueMicrotask(()=>{pending=false;scan()})
        }
      }
      new MutationObserver(changed).observe(document,{childList:true,subtree:true,attributes:true,attributeFilter:['src','type','class','kind','label','srclang','data-src','data-hls','data-file']})
      addEventListener('DOMContentLoaded',changed)
      addEventListener('loadedmetadata',changed,true)
      addEventListener('durationchange',changed,true)
      addEventListener('canplay',changed,true)

    })()
    """#
}

actor Sources {
  static let shared = Sources()
  private struct Route: Hashable {
    let path: String
    let episode: Episode
    let runtime: Int?
    let original: String?
    let server: ViewingServer
  }
  private var pending = [Route: (task: Task<Stream, Error>, since: Date)]()
  private var cached = [Route: (stream: Stream, until: Date)]()

  func prefetch(_ episode: Episode, work: Work, server: ViewingServer = .auto) {
    let id = Route(path: work.id, episode: episode, runtime: work.runtime, original:work.routeKey, server: server)
    guard pending[id] == nil else { return }
    if let hit = cached[id], hit.until > Date() { return }
    cached[id] = nil
    pending[id] = (make(id, episode: episode, work: work, server: server), Date())
  }

  private func make(_ id: Route, episode: Episode, work: Work, server: ViewingServer) -> Task<Stream, Error> {
    Task { [weak self] in
      do {
        if server == .auto, let self {
          let stream = try await self.fastest(episode, work: work)
          await self.store(stream, for: id)
          return stream
        }
        let stream = try await Resolver.resolve(episode, work: work, server: server, solo: server != .auto)
        guard server == .auto || stream.serverLabel == server.label else { throw Problem.stream }
        await self?.store(stream, for: id)
        return stream
      } catch {
        await self?.forget(id)
        throw error
      }
    }
  }

  private func fastest(_ episode: Episode, work: Work) async throws -> Stream {
    let choices = ViewingServer.native
    for server in choices {
      let route = Route(path: work.id, episode: episode, runtime: work.runtime, original:work.routeKey, server: server)
      if let hit = cached[route], hit.until > Date() { return hit.stream }
    }
    return try await Resolver.resolve(episode,work:work,server:.auto)
  }

  private func forget(_ id: Route) { pending[id] = nil }

  private func store(_ stream: Stream, for id: Route) {
    if cached.count >= 80 {
      cached = cached.filter { $0.value.until > Date() }
      if let oldest = cached.min(by: { $0.value.until < $1.value.until })?.key, cached.count >= 80 {
        cached[oldest] = nil
      }
    }
    let expiry = Date().addingTimeInterval(55)
    cached[id] = (stream, expiry)
    if id.server == .auto, let actual = ViewingServer.native.first(where:{ $0.label == stream.serverLabel }) {
      let selected = Route(path:id.path,episode:id.episode,runtime:id.runtime,original:id.original,server:actual)
      cached[selected] = (stream,expiry)
    }
    pending[id] = nil
  }

  func alternate(_ episode:Episode,work:Work,excluding:Set<URL>) -> Stream? {
    for server in ViewingServer.native {
      let route = Route(path:work.id,episode:episode,runtime:work.runtime,original:work.routeKey,server:server)
      if let hit = cached[route], hit.until > Date(), !excluding.contains(hit.stream.url) { return hit.stream }
    }
    return nil
  }

  func invalidate(_ stream: Stream) {
    stream.invalidateAsset()
    cached = cached.filter {
      $0.value.stream.url != stream.url && !$0.value.stream.siblingFiles.contains(stream.url)
    }
  }

  func get(
    _ episode: Episode, work: Work, server: ViewingServer = .auto
  ) async throws -> Stream {
    return try await ServerChoice.resolve(server) { choice in
      try await self.solo(episode, work: work, server: choice)
    }
  }

  private func solo(_ episode: Episode, work: Work, server: ViewingServer) async throws -> Stream {
    try Task.checkCancellation()
    let id = Route(path: work.id, episode: episode, runtime: work.runtime, original:work.routeKey, server: server)
    if let hit = cached[id] {
      if hit.until > Date() { return hit.stream }
      cached[id] = nil
    }
    if let running = pending[id] { return try await running.task.value }
    // A user-initiated probe follows the lifetime of the sheet or playback task.
    // Prefetch jobs are shared, but abandoning a live probe must stop its network requests.
    let stream:Stream
    if server == .auto {
      stream = try await fastest(episode,work:work)
    } else {
      stream = try await Resolver.resolve(episode,work:work,server:server,solo:true)
    }
    try Task.checkCancellation()
    guard server == .auto || stream.serverLabel == server.label else { throw Problem.stream }
    store(stream,for:id)
    return stream
  }
}
