import SwiftUI
import AVKit
import WebKit
import Observation
import MediaPlayer

struct TrailerScreen: View {
  let work: Work
  let record: Record?
  let preview: Stream?
  @Environment(\.dismiss) private var dismiss
  @State private var ids = [String]()
  @State private var rejected = Set<String>()
  @State private var phase = 0
  @State private var cycle = 0
  @State private var previewFailed = false
  @State private var scrub: Double?
  @State private var trailer = TrailerPlayer()
  @State private var linkID: String?
  @State private var extra: Extras?
  @State private var fetched: Record?
  @State private var embedID: String?
  @State private var winner = 0
  @State private var searching = false
  @State private var searched = false
  @State private var gathered = false
  @State private var nativeTried = Set<String>()
  @State private var searchWork: Work?
  @State private var embedManual: String?
  @State private var airPlayActive = false
  @State private var nativeForced = false
  private var details: Record? { record ?? fetched }
  private var title: Work { details?.work ?? work }

  private var id: String? { ids.first { !rejected.contains($0) } }
  private var query: URL {
    var parts = URLComponents(string: "https://www.youtube.com/results")!
    let name = SeasonTitle.parse(extra?.original ?? title.originalName ?? title.showName).title
    let query = [name, title.year ?? "", "official trailer"].joined(separator: " ")
    parts.queryItems = [URLQueryItem(name: "search_query", value: query)]
    return parts.url!
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Button { dismiss() } label: {
          Image(systemName: "xmark")
            .font(.system(size: 21, weight: .medium))
            .frame(width: 44, height: 44).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: .circle)
        .accessibilityLabel(t("Uždaryti", "Close"))
        Text(work.showName).font(.subheadline.weight(.semibold))
          .lineLimit(1).minimumScaleFactor(0.82)
          .frame(maxWidth: .infinity, alignment: .center)
        RoutePickerView()
          .frame(width: 44, height: 44)
          .glassEffect(.regular, in: .circle)
          .accessibilityLabel("AirPlay")
      }.padding(.horizontal, 16).padding(.vertical, 6)
      ZStack {
        Color.black
        if winner != 1, let video = embedID {
          EmbeddedTrailer(videoID: video) { event in
            guard embedID == video else { return }
            if event == "failed" {
              rejected.insert(video)
              embedID = id
              if embedID == nil, searched, trailer.player == nil, winner == 0 {
                phase = 5
              }
            } else if event == "playing", winner == 0 {
              if airPlayActive {
                // The YouTube embed can only send audio to AirPlay; the
                // native player is the only path that sends video too.
                forceNativeTrailer()
              } else {
                winner = 2
                trailer.stop()
              }
            } else if event == "manual" {
              embedManual = video
            }
          }.id(video).task(id: video) {
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            if winner == 0, embedID == video, embedManual != video {
              rejected.insert(video)
              embedID = id
              if embedID == nil, searched {
                phase = 5
              }
            }
          }
        }
        if let player = trailer.player, winner != 2 {
          NativeTrailerView(player: player)
            .opacity(winner == 1 ? 1 : 0)
            .allowsHitTesting(winner == 1)
            .task(id: ObjectIdentifier(player)) {
              for _ in 0..<48 {
                if player.currentItem?.status == .failed {
                  nativeFailed()
                  return
                }
                if player.currentItem?.status == .readyToPlay && (player.timeControlStatus == .playing || player.currentTime().seconds > 0) {
                  if winner == 0 {
                    winner = 1
                    embedID = nil
                    player.isMuted = false
                  }
                  return
                }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
              }
              if winner == 0, !Task.isCancelled { nativeFailed() }
            }
        }
        if searching, winner == 0 {
          VStack {
            Spacer()
            HStack(spacing: 8) {
              ProgressView().controlSize(.small).tint(.white)
              Text(t("Ieškoma treilerio…", "Finding trailer…"))
            }.font(.footnote).foregroundStyle(.white)
              .padding(.horizontal, 12).padding(.vertical, 7)
              .glassEffect(.regular.tint(.black.opacity(0.32)), in: .capsule)
              .padding(.bottom, 12)
          }.allowsHitTesting(false)
        } else if phase >= 5, winner == 0, embedID == nil, trailer.player == nil {
          VStack(spacing: 14) {
            Text(t("Traileris nerastas", "Trailer not found"))
              .font(.subheadline).multilineTextAlignment(.center)
            Button(t("Bandyti dar kartą", "Try again")) {
              ids = []
              rejected = []
              embedID = nil
              embedManual = nil
              winner = 0
              searched = false
              gathered = false
              nativeTried = []
              previewFailed = true
              searching = false
              phase = 0
              trailer.stop()
              cycle += 1
            }.buttonStyle(.glass)
          }.padding()
        } else if winner == 0, embedID == nil, trailer.player == nil {
          ProgressView(t("Ieškoma treilerio…", "Finding trailer…")).tint(.white)
        }
      }
      if airPlayActive, winner == 1 {
        HStack(spacing: 8) {
          Image(systemName: "airplay.video")
          Text("AirPlay · " + (AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "TV"))
        }.font(.footnote.weight(.medium)).foregroundStyle(.white)
          .padding(.horizontal, 14).padding(.vertical, 8)
          .glassEffect(.regular.tint(.black.opacity(0.32)), in: .capsule)
          .padding(.bottom, 10)
      }
    }
    .background(Color.black, ignoresSafeAreaEdges: .all).preferredColorScheme(.dark)
    .task(id: MovieExtras.key(title)) {
      guard preview == nil || previewFailed else { return }
      let updates = await TrailerCache.shared.updates(title)
      for await latest in updates {
        guard !Task.isCancelled, winner == 0 else { break }
        append(latest)
        linkID = id ?? linkID
      }
    }
    .task(id: cycle) {
      guard winner != 1, !Task.isCancelled else { return }
      if cycle > 0, !gathered {
        await TrailerCache.shared.clear(searchWork ?? title)
        guard !Task.isCancelled else { return }
      }
      if let preview, !previewFailed, cycle == 0 {
        trailer.load(preview, work: title)
        return
      }
      phase = 0
      var known = details?.youtubeIDs ?? []
      if !gathered {
        let facts = await Catalog.shared.tileFacts(for: title)
        if let youtube = facts.youtube { known.append(youtube) }
        append(known)
        linkID = id ?? linkID
        if known.isEmpty, record == nil,
          let fetchedRecord = try? await Deadline.run(2.5) { [work] in
            try await Catalog.shared.details(work)
          }
        {
          fetched = fetchedRecord
          known = fetchedRecord.youtubeIDs ?? []
        }
        append(known)
        linkID = id ?? linkID
      }
      let firstCandidates = ids.filter { !rejected.contains($0) && !nativeTried.contains($0) }
      async let firstRace = Self.raceResolve(firstCandidates)
      var workForSearch = title
      var imdb = details?.imdbID
      if !gathered {
        async let lookup = Deadline.value(1.6) { [title, cycle] in
          await MovieExtras.shared.lookup(title, force: cycle > 0)
        }
        let facts = await Catalog.shared.tileFacts(for: title)
        if let youtube = facts.youtube { append([youtube]) }
        if (workForSearch.originalName ?? "").isEmpty { workForSearch.originalName = facts.original }
        if imdb == nil { imdb = facts.imdb }
        let found: Extras? = (await lookup) ?? nil
        if !Task.isCancelled { extra = found }
        if let found {
          append(found.ids)
          if (workForSearch.originalName ?? "").isEmpty { workForSearch.originalName = found.original }
          if imdb == nil { imdb = found.imdb }
        }
        gathered = true
        searchWork = workForSearch
        linkID = id ?? linkID
      } else if let saved = searchWork {
        workForSearch = saved
      }
      nativeTried.formUnion(firstCandidates)
      if let stream = await firstRace, !Task.isCancelled {
        if winner != 2 { trailer.load(stream, muted: embedID != nil && !airPlayActive, work: title) }
        return
      }
      guard !Task.isCancelled, winner != 2 else { return }
      let moreCandidates = ids.filter { !rejected.contains($0) && !nativeTried.contains($0) }
      if !moreCandidates.isEmpty {
        nativeTried.formUnion(moreCandidates)
        if let stream = await Self.raceResolve(moreCandidates), !Task.isCancelled {
          if winner != 2 { trailer.load(stream, muted: embedID != nil && !airPlayActive, work: title) }
          return
        }
        guard !Task.isCancelled, winner != 2 else { return }
      }
      if !searched {
        searching = true
        let activeSearch = await TrailerCache.shared.isSearching(workForSearch)
        let found = await Deadline.value(activeSearch ? 12 : 10) { [workForSearch, imdb] in
          await TrailerCache.shared.ids(workForSearch, known: [], imdb: imdb, force: true)
        } ?? []
        searching = false
        guard !Task.isCancelled, winner != 2 else { return }
        searched = true
        append(found)
        if airPlayActive {
          // Route was already AirPlay before ids existed; embed must not win.
          embedID = nil
          forceNativeTrailer()
        }
        linkID = id ?? linkID
        let candidates = ids.filter { !rejected.contains($0) && !nativeTried.contains($0) }
        if !candidates.isEmpty {
          nativeTried.formUnion(candidates)
          if let stream = await Self.raceResolve(candidates), !Task.isCancelled {
            if winner != 2 { trailer.load(stream, muted: embedID != nil && !airPlayActive, work: title) }
            return
          }
        }
      }
      guard !Task.isCancelled, winner == 0 else { return }
      if embedID == nil, trailer.player == nil {
        if !airPlayActive, let fallback = id {
          embedID = fallback
        } else {
          phase = 5
        }
      }
    }
    .onDisappear { trailer.stop() }
    .onAppear { updateAirPlayRoute() }
    .onReceive(
      NotificationCenter.default.publisher(
        for: AVAudioSession.routeChangeNotification)
    ) { _ in updateAirPlayRoute() }
  }

  private func updateAirPlayRoute() {
    let active = AVAudioSession.sharedInstance().currentRoute.outputs
      .contains { $0.portType == .airPlay }
    airPlayActive = active
    if active { forceNativeTrailer() }
  }

  private func forceNativeTrailer() {
    embedID = nil
    embedManual = nil
    trailer.unmute()
    if trailer.player != nil {
      if winner == 2 { winner = 0 }
      return
    }
    if winner == 2 { winner = 0 }
    guard !nativeForced else { return }
    nativeForced = true
    let candidates = ids.filter { !rejected.contains($0) }
    guard !candidates.isEmpty else { nativeForced = false; return }
    Task {
      if let stream = await Self.raceResolve(candidates) {
        trailer.load(stream, muted: false, work: title)
      } else {
        nativeForced = false
      }
    }
  }

  private var lowerBar: some View {
    HStack(spacing: 12) {
      Button { trailer.toggle() } label: {
        Image(systemName: trailer.playing ? "pause.fill" : "play.fill")
          .font(.body.weight(.semibold))
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }.buttonStyle(.plain)
        .accessibilityLabel(trailer.playing ? t("Pauzė", "Pause") : t("Groti", "Play"))
      Slider(
        value: Binding(
          get: { min(scrub ?? trailer.position, max(trailer.duration, 0.1)) },
          set: { scrub = $0 }),
        in: 0...max(trailer.duration, 0.1),
        onEditingChanged: { editing in
          if !editing, let scrub {
            trailer.seek(to: scrub)
            self.scrub = nil
          }
        }
      ).tint(.white)
      Text(Self.clock(scrub ?? trailer.position) + " / " + Self.clock(trailer.duration))
        .font(.caption.monospacedDigit()).lineLimit(1).fixedSize()
    }.padding(.horizontal, 14).padding(.vertical, 6)
      .glassEffect(.regular.tint(.black.opacity(0.32)), in: .capsule)
      .foregroundStyle(.white)
  }

  private static func clock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let total = Int(seconds)
    return String(format: "%d:%02d", total / 60, total % 60)
  }

  private func nativeFailed() {
    scrub = nil
    trailer.stop()
    if winner == 2 { return }
    winner = 0
    if preview != nil, !previewFailed, ids.isEmpty {
      previewFailed = true
      cycle += 1
    } else if !searched {
      cycle += 1
    } else if embedID == nil {
      if !airPlayActive, let fallback = id {
        embedID = fallback
      } else {
        phase = 5
      }
    }
  }

  private static func raceResolve(_ candidates: [String]) async -> Stream? {
    guard !candidates.isEmpty else { return nil }
    let raced = try? await Deadline.run(9) {
      await withTaskGroup(of: Stream?.self, returning: Stream?.self) { group in
        for candidate in candidates.prefix(6) {
          group.addTask { await TrailerStream.resolve(candidate) }
        }
        var split: Stream?
        for await stream in group {
          if let stream {
            if stream.audioURL == nil {
              group.cancelAll()
              return stream
            }
            if split == nil { split = stream }
          }
        }
        return split
      }
    }
    return raced ?? nil
  }
  private func append(_ items: [String]) {
    for value in items where TrailerIDs.valid(value) && !ids.contains(value) {
      ids.append(value)
    }
  }
}

@MainActor
@Observable
final class TrailerPlayer {
  var player: AVPlayer?
  var position: Double = 0
  var duration: Double = 0
  var playing = false
  @ObservationIgnored private var observer: Any?
  @ObservationIgnored private var stateObserver: NSKeyValueObservation?
  @ObservationIgnored private var stream: Stream?
  @ObservationIgnored private var relay: CaptionServer?
  @ObservationIgnored private var route: NSKeyValueObservation?
  @ObservationIgnored private var relayTask: Task<Void, Never>?
  @ObservationIgnored private var lastKnown: Double = 0
  @ObservationIgnored private var work: Work?
  @ObservationIgnored private var artwork: MPMediaItemArtwork?

  func load(_ stream: Stream, muted: Bool = false, work: Work? = nil) {
    stop()
    self.work = work
    publishNowPlaying()
    loadArtwork()
    self.stream = stream
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.playback, mode: .moviePlayback)
    try? session.setActive(true)
    let player = AVPlayer()
    player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
    if let audioURL = stream.audioURL {
      Task { [weak self] in
        let video = stream.asset()
        let audio = Stream(url: audioURL, referer: stream.referer).asset()
        let composition = AVMutableComposition()
        if let videoTrack = try? await video.loadTracks(withMediaType: .video).first,
          let audioTrack = try? await audio.loadTracks(withMediaType: .audio).first,
          let duration = try? await video.load(.duration),
          let v = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
          let a = composition.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
          (try? v.insertTimeRange(
            CMTimeRange(start: .zero, duration: duration), of: videoTrack, at: .zero)) != nil,
          (try? a.insertTimeRange(
            CMTimeRange(start: .zero, duration: duration), of: audioTrack, at: .zero)) != nil
        {
          v.preferredTransform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
          guard let self, self.player === player else { return }
          if player.isExternalPlaybackActive {
            // A composition cannot AirPlay video; let the relay path win.
            self.routeChanged()
            return
          }
          player.replaceCurrentItem(with: AVPlayerItem(asset: composition))
          player.playImmediately(atRate: 1)
          return
        }
        guard let self, self.player === player else { return }
        player.replaceCurrentItem(with: AVPlayerItem(asset: stream.asset()))
        player.playImmediately(atRate: 1)
      }
    } else {
      player.replaceCurrentItem(with: AVPlayerItem(asset: stream.asset()))
    }
    player.isMuted = muted
    player.allowsExternalPlayback = true
    player.usesExternalPlaybackWhileExternalScreenIsActive = true
    self.player = player
    observer = player.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
    ) { [weak self] time in
      Task { @MainActor in
        guard let self, self.player === player else { return }
        if time.seconds.isFinite { self.position = time.seconds }
        let length = player.currentItem?.duration.seconds ?? 0
        if length.isFinite, length > 0 { self.duration = length }
        self.publishNowPlaying()
      }
    }
    stateObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) {
      [weak self] _, _ in
      Task { @MainActor in
        guard let self, self.player === player else { return }
        self.playing = player.timeControlStatus == .playing
      }
    }
    route = player.observe(\.isExternalPlaybackActive, options: [.initial, .new]) {
      [weak self] _, _ in
      Task { @MainActor in self?.routeChanged() }
    }
    player.playImmediately(atRate: 1)
  }

  private func currentPosition() -> Double {
    let now = player?.currentTime().seconds ?? 0
    if now.isFinite && now > 1 { lastKnown = now }
    return lastKnown
  }

  private func install(_ item: AVPlayerItem, at seconds: Double) {
    guard let player else { return }
    player.replaceCurrentItem(with: item)
    publishNowPlaying()
    if seconds >= 1 {
      player.seek(
        to: CMTime(seconds: seconds, preferredTimescale: 600),
        toleranceBefore: CMTime(seconds: 1.5, preferredTimescale: 600),
        toleranceAfter: CMTime(seconds: 1.5, preferredTimescale: 600)
      ) { [weak player] _ in
        Task { @MainActor in player?.playImmediately(atRate: 1) }
      }
    } else {
      player.playImmediately(atRate: 1)
    }
  }

  private func routeChanged() {
    guard let player, let stream else { return }
    if player.isExternalPlaybackActive {
      player.isMuted = false
      // Muxed/HLS trailers AirPlay natively. Relaying them through the
      // local proxy broke video on the TV (audio only), so only relay
      // split adaptive streams, whose composition cannot AirPlay at all.
      guard stream.audioURL != nil else { return }
      guard relay == nil, relayTask == nil else { return }
      let resume = currentPosition()
      let duration = player.currentItem?.duration.seconds ?? 0
      relayTask = Task { [weak self] in
        do {
          let server = try CaptionServer(
            source: stream, cues: [],
            duration: duration.isFinite && duration > 0 ? duration : 0,
            audio: stream.audioURL)
          let url = try await Deadline.run(3) { try await server.open() }
          try await Playback.warmRelay(url)
          try Task.checkCancellation()
          guard let self, self.player === player, player.isExternalPlaybackActive else {
            server.close()
            return
          }
          self.relay = server
          self.relayTask = nil
          let now = self.currentPosition()
          self.install(
            AVPlayerItem(asset: Stream(url: url, server: stream.server).asset()),
            at: now > 1 ? now : resume)
        } catch {
          guard let self else { return }
          self.relayTask = nil
          if self.player === player, player.isExternalPlaybackActive {
            self.install(AVPlayerItem(asset: stream.asset()), at: resume)
          }
        }
      }
    } else if let relay {
      let resume = currentPosition()
      self.relay = nil
      relay.close()
      install(AVPlayerItem(asset: stream.asset()), at: resume)
    }
  }

  func unmute() { player?.isMuted = false }

  func toggle() {
    guard let player else { return }
    if player.timeControlStatus == .paused {
      player.playImmediately(atRate: 1)
    } else {
      player.pause()
    }
  }

  func seek(to seconds: Double) {
    guard let player, seconds.isFinite else { return }
    position = max(0, seconds)
    let resume = player.timeControlStatus != .paused
    player.seek(
      to: CMTime(seconds: max(0, seconds), preferredTimescale: 600),
      toleranceBefore: CMTime(seconds: 1, preferredTimescale: 600),
      toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600)
    ) { [weak player] _ in
      Task { @MainActor in
        if resume { player?.playImmediately(atRate: 1) }
      }
    }
  }

  // Tile image everywhere: lock screen, Control Center and AirPlay
  // controls get the poster and title, never a grey square.
  private func loadArtwork() {
    guard let work else { return }
    Task { [weak self] in
      guard let image = await Images.shared.poster(for: work, large: true) else { return }
      guard let self, self.work?.id == work.id else { return }
      self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
      self.publishNowPlaying()
    }
  }

  private func publishNowPlaying() {
    guard let work else { return }
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: work.showName,
      MPMediaItemPropertyArtist: t("Treileris", "Trailer"),
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
      MPNowPlayingInfoPropertyPlaybackRate: playing ? Float(1) : Float(0),
    ]
    if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
    if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
    player?.currentItem?.nowPlayingInfo = info
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }

  func stop() {
    let releaseAudio = player != nil
    if let observer, let player { player.removeTimeObserver(observer) }
    observer = nil
    stateObserver?.invalidate()
    stateObserver = nil
    position = 0
    duration = 0
    playing = false
    relayTask?.cancel()
    relayTask = nil
    route?.invalidate()
    route = nil
    relay?.close()
    relay = nil
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    player = nil
    stream = nil
    work = nil
    artwork = nil
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    lastKnown = 0
    if releaseAudio { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
  }
}

enum TrailerStream {
  private struct Client {
    let name: String
    let version: String
    let number: String
    let agent: String
    let extra: [String: Any]
  }

  private static let clients = [
    Client(
      name: "IOS", version: "20.10.4", number: "5",
      agent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3 like Mac OS X)",
      extra: ["deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.0.0"]),
    Client(
      name: "IOS", version: "20.49.6", number: "5",
      agent: "com.google.ios.youtube/20.49.6 (iPhone16,2; U; CPU iOS 18_5 like Mac OS X)",
      extra: ["deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.5.0.0"]),
    Client(
      name: "ANDROID_VR", version: "1.65.10", number: "28",
      agent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12; Quest 3) gzip",
      extra: ["deviceModel": "Quest 3", "osName": "Android", "osVersion": "12"]),
    Client(
      name: "ANDROID", version: "20.10.38", number: "3",
      agent: "com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip",
      extra: ["androidSdkVersion": 34, "osName": "Android", "osVersion": "14"]),
  ]

  static func resolve(_ videoID: String) async -> Stream? {
    guard TrailerIDs.valid(videoID) else { return nil }
    // Prefer a muxed/HLS stream: split adaptive video+audio cannot be
    // sent to AirPlay as video. Keep an adaptive result only as fallback
    // while other clients are still answering.
    return await withTaskGroup(of: Stream?.self, returning: Stream?.self) { group in
      for client in clients {
        group.addTask { await resolve(videoID, client: client) }
      }
      var fallback: Stream?
      for await stream in group {
        if let stream {
          if stream.audioURL == nil {
            group.cancelAll()
            return stream
          }
          if fallback == nil { fallback = stream }
        }
        if Task.isCancelled { group.cancelAll(); return fallback }
      }
      return fallback
    }
  }

  private static func resolve(_ videoID: String, client: Client) async -> Stream? {
    guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
    else { return nil }
    var clientBody: [String: Any] = [
      "clientName": client.name, "clientVersion": client.version,
      "hl": "en", "gl": "US",
    ]
    for (key, value) in client.extra { clientBody[key] = value }
    let body: [String: Any] = [
      "context": ["client": clientBody],
      "videoId": videoID,
      "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]],
      "contentCheckOk": true,
      "racyCheckOk": true,
    ]
    guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3.5)
    request.httpMethod = "POST"
    request.httpBody = payload
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(client.agent, forHTTPHeaderField: "User-Agent")
    request.setValue(client.number, forHTTPHeaderField: "X-YouTube-Client-Name")
    request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
    guard let (data, response) = try? await Net.session.data(for: request),
      (try? Net.validate(response)) != nil,
      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let status = (root["playabilityStatus"] as? [String: Any])?["status"] as? String,
      status == "OK",
      let streaming = root["streamingData"] as? [String: Any]
    else { return nil }
    let watch = URL(string: "https://www.youtube.com/watch?v=" + videoID)
    if let manifest = streaming["hlsManifestUrl"] as? String,
      let manifestURL = URL(string: manifest), manifestURL.scheme == "https"
    {
      let stream = Stream(url: manifestURL, referer: watch, playlist: true, server: "YouTube")
      if await Resolver.ready(stream) { return stream }
    }
    let formats = (streaming["formats"] as? [[String: Any]]) ?? []
    let progressive = formats.compactMap { format -> (Int, URL)? in
      guard let raw = format["url"] as? String, let link = URL(string: raw),
        link.scheme == "https",
        (format["mimeType"] as? String)?.hasPrefix("video/mp4") == true,
        (format["mimeType"] as? String)?.contains("avc1") == true,
        (format["mimeType"] as? String)?.contains("mp4a") == true
      else { return nil }
      return ((format["height"] as? Int) ?? 0, link)
    }.sorted { $0.0 > $1.0 }
    for (_, link) in progressive.prefix(3) {
      let stream = Stream(url: link, referer: watch, server: "YouTube")
      if await Resolver.ready(stream) { return stream }
    }
    let adaptive = (streaming["adaptiveFormats"] as? [[String: Any]]) ?? []
    func pick(_ match: (String) -> Bool, height: Bool) -> URL? {
      adaptive.compactMap { format -> (Int, URL)? in
        guard let raw = format["url"] as? String, let link = URL(string: raw),
          link.scheme == "https",
          let mime = format["mimeType"] as? String, match(mime)
        else { return nil }
        return ((format["height"] as? Int) ?? 0, link)
      }.filter { !height || $0.0 <= 1080 }.sorted { $0.0 > $1.0 }.first?.1
    }
    if let video = pick({ $0.hasPrefix("video/mp4") && $0.contains("avc1") }, height: true),
      let audio = pick({ $0.hasPrefix("audio/mp4") }, height: false)
    {
      var stream = Stream(url: video, referer: watch, server: "YouTube")
      stream.audioURL = audio
      if await Resolver.ready(stream) { return stream }
    }
    return nil
  }
}

/// Trailers use the same AVKit player surface as the main player:
/// same controls, seek bar, AirPlay and PiP behaviour.
private struct NativeTrailerView: UIViewControllerRepresentable {
  let player: AVPlayer
  func makeUIViewController(context: Context) -> AVPlayerViewController {
    let video = AVPlayerViewController()
    video.overrideUserInterfaceStyle = .dark
    video.showsPlaybackControls = true
    video.allowsPictureInPicturePlayback = true
    video.canStartPictureInPictureAutomaticallyFromInline = true
    video.entersFullScreenWhenPlaybackBegins = false
    video.exitsFullScreenWhenPlaybackEnds = false
    video.videoGravity = .resizeAspect
    video.player = player
    return video
  }
  func updateUIViewController(_ video: AVPlayerViewController, context: Context) {
    if video.player !== player { video.player = player }
  }
}

private struct EmbeddedTrailer: UIViewRepresentable {
  let videoID: String
  let event: (String) -> Void

  final class Receiver: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    var event: (String) -> Void
    init(_ event: @escaping (String) -> Void) { self.event = event }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard message.frameInfo.isMainFrame, let value = message.body as? String else { return }
      event(value)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { event("failed") }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
      guard action.targetFrame?.isMainFrame == true else { decisionHandler(.allow); return }
      let url = action.request.url
      let inside = url?.scheme == "about" || url?.host == Bundle.main.bundleIdentifier?.lowercased()
      decisionHandler(inside ? .allow : .cancel)
      if !inside, action.navigationType == .linkActivated, let url, url.scheme == "https",
        ["www.youtube.com","m.youtube.com","youtube.com","youtu.be"].contains(url.host ?? "")
      { UIApplication.shared.open(url) }
    }
  }

  func makeCoordinator() -> Receiver { Receiver(event) }

  func makeUIView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.allowsInlineMediaPlayback = true
    config.mediaTypesRequiringUserActionForPlayback = []
    config.allowsPictureInPictureMediaPlayback = true
    config.userContentController.add(context.coordinator, name: "trailer")
    let view = WKWebView(frame: .zero, configuration: config)
    view.navigationDelegate = context.coordinator
    view.scrollView.isScrollEnabled = false
    view.isOpaque = false
    view.backgroundColor = .black
    let name = (Bundle.main.bundleIdentifier ?? "lt.matas.rezkalt").lowercased()
    guard TrailerIDs.valid(videoID), name.range(of: #"^[a-z0-9.-]+$"#, options: .regularExpression) != nil,
      let base = URL(string: "https://" + name + "/") else { return view }
    let html = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
    <meta name="referrer" content="strict-origin-when-cross-origin">
    <style>html,body,#p,iframe{width:100%;height:100%;margin:0;border:0;background:#000;display:block}</style></head>
    <body><div id="p"></div>
    <script>
    function emit(x){window.webkit.messageHandlers.trailer.postMessage(x)}
    function onYouTubeIframeAPIReady(){
      window.preview=new YT.Player('p',{width:'100%',height:'100%',videoId:'\(videoID)',
        playerVars:{autoplay:1,playsinline:1,controls:1,rel:0,origin:'https://\(name)'},
        events:{onReady:function(e){e.target.playVideo()},
          onStateChange:function(e){if(e.data===1)emit('playing')},
          onAutoplayBlocked:function(){emit('manual')},onError:function(){emit('failed')}}})
    }
    </script><script src="https://www.youtube.com/iframe_api" onerror="emit('failed')"></script></body></html>
    """
    view.loadHTMLString(html, baseURL: base)
    return view
  }
  func updateUIView(_ view: WKWebView, context: Context) { context.coordinator.event = event }
  static func dismantleUIView(_ view: WKWebView, coordinator: Receiver) {
    coordinator.event = { _ in }
    view.navigationDelegate = nil
    view.configuration.userContentController.removeScriptMessageHandler(forName: "trailer")
    view.pauseAllMediaPlayback()
    view.stopLoading()
    view.loadHTMLString("", baseURL: nil)
  }
}
