import AVKit
import MediaPlayer
import SwiftUI

// A system Pause is a transport decision. Waiting for data, switching the
// output route and interruptions can all temporarily stop the clock too.
enum TransportIntent {
  static func explicitlyChanged(_ note:Notification) -> Bool {
    let value = note.userInfo?[AVPlayer.rateDidChangeReasonKey]
    if let reason = value as? AVPlayer.RateDidChangeReason { return reason == .setRateCalled }
    return (value as? String) == AVPlayer.RateDidChangeReason.setRateCalled.rawValue
  }
}

@MainActor
@Observable
final class Playback: Identifiable {
  let id = UUID()
  @ObservationIgnored weak var theater: Theater?
  let player: AVPlayer
  @ObservationIgnored private var primed: Stream?
  var ticket: Ticket
  @ObservationIgnored var nextTask: Task<Void, Never>?
  var loading = true
  var position: Double = 0
  var duration: Double = 0
  var playing = false
  /// User intent: true from play until the user pauses/closes. Background,
  /// interruptions and route changes must never override it.
  var wantsPlayback = false
  @ObservationIgnored private var interruptedWhilePlaying = false
  @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
  @ObservationIgnored private var seekIntentPlaying = false
  @ObservationIgnored private var lastAdvanceAt = Date()
  @ObservationIgnored private var lastAdvancePosition = -1.0
  @ObservationIgnored private var stallRecoveries = 0
  var note: Problem?
  var facts = Facts()
  var variants = [QualityVariant]()
  var chosenQuality: Int?
  var chosenBitRate = 0
  var muted = false
  var playingServer: ViewingServer?
  var speed: Float = 1
  var caption = ""
  var native = [String]()
  var available = [Caption]()
  var chosen: String?
  var captionsOff: Bool { chosen == nil && embeddedChoice == nil }
  var cues = [Cue]()
  var relayCues = [Cue]()
  var sidecarForAirPlay = false
  var relayRetries = 0
  var relayLanguage = "lt"
  var captionTag = "und"
  var legible: AVMediaSelectionGroup?
  var audible: AVMediaSelectionGroup?
  var voices = [String]()
  var chosenVoice: Int?
  var explicitVoice: Int?
  @ObservationIgnored var voiceChange = UUID()
  var localRelay = false
  var trackLanguage: String?
  var embeddedTitle: String?
  var repairTried = false
  var indexing:Double?
  @ObservationIgnored var coverKey: String?
  var coverBytes: Data?
  var coverImage: UIImage?
  var waitingForData = false
  @ObservationIgnored var durationLoad: Task<Void,Never>?
  @ObservationIgnored var airClock: Task<Void,Never>?
  @ObservationIgnored private var timeKey: String?
  @ObservationIgnored private var seekExpiry: Task<Void,Never>?
  @ObservationIgnored private var resolvedDuration = 0.0
  @ObservationIgnored var coverArt: MPMediaItemArtwork?
  @ObservationIgnored var tagTask: Task<Void,Never>?
  @ObservationIgnored var transferCheck: Task<Void,Never>?
  @ObservationIgnored var frameTask: Task<Void,Never>?
  @ObservationIgnored var artTask: Task<Void,Never>?
  @ObservationIgnored var repairTask: Task<Void,Never>?
  @ObservationIgnored var containerServer: CaptionServer?
  @ObservationIgnored var containerStream: Stream?
  @ObservationIgnored var virtualMovie: VirtualMovie?
  var relay: CaptionServer?
  var relayPreparing = false
  @ObservationIgnored var relaySignature: String?
  var relayFailed = false
  var source: Stream?
  var external = false
  var routeName = "TV"
  var serial = UUID()
  @ObservationIgnored private var readyMarker: UUID?
  var selection = UUID()
  var selectionReady: UUID?
  var embeddedChoice: Int?
  var userSelected = false
  var lastSecond = -1
  var alternateTried = 0
  var lastKnown: Double = 0
  var seeking = false
  var closed = false
  var switching = false
  var switchTarget: ViewingServer?
  @ObservationIgnored private var switchID = UUID()
  @ObservationIgnored private var priorServer: ViewingServer?
  @ObservationIgnored private var resumeSwitch = false
  @ObservationIgnored var switchTask: Task<Void, Never>?
  @ObservationIgnored var switchPrevious: Stream?
  var restoredOnce = false
  @ObservationIgnored private var seekID = UUID()
  @ObservationIgnored var deadlineAt: Date?
  @ObservationIgnored var stallRetriedURL: URL?
  var triedURLs = Set<URL>()
  weak var library: Library?
  @ObservationIgnored var startTask: Task<Void, Never>?
  @ObservationIgnored var overall: Task<Void, Never>?
  @ObservationIgnored var watchdog: Task<Void, Never>?
  @ObservationIgnored var subtitleTask: Task<Void, Never>?
  @ObservationIgnored var relayTask: Task<Void, Never>?
  @ObservationIgnored var observer: Any?
  @ObservationIgnored var stateObserver: NSKeyValueObservation?
  @ObservationIgnored var status: NSKeyValueObservation?
  @ObservationIgnored var route: NSKeyValueObservation?
  @ObservationIgnored var tokens = [NSObjectProtocol]()

  init(ticket: Ticket) {
    self.ticket = ticket
    let candidate = ticket.trailer ? nil : ticket.source.map { ReadyVideo.preferred($0) }
    if let warmed = ReadyVideo.shared.take(candidate, for: ticket.key) {
      self.player = warmed
      self.primed = candidate
    } else {
      self.player = AVPlayer()
    }
    chosenVoice = ticket.voice
    explicitVoice = ticket.voice
    chosenQuality = ticket.quality?.height
    chosenBitRate = ticket.quality?.bandwidth ?? 0
    playingServer = ticket.server
    external = player.isExternalPlaybackActive
    routeName = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "TV"
    player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
    player.allowsExternalPlayback = true
    player.usesExternalPlaybackWhileExternalScreenIsActive = true
    player.appliesMediaSelectionCriteriaAutomatically = true
  }

  func begin(_ library: Library) {
    guard observer == nil else { return }
    self.library = library
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.playback, mode: .moviePlayback)
    try? session.setActive(true)
    output()
    observer = player.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 0.15, preferredTimescale: 600), queue: .main
    ) { [weak self] time in
      Task { @MainActor in
        guard let self, !self.closed else { return }
        // A periodic callback can have been enqueued for the previous item.
        self.tick(self.player.currentTime().seconds)
      }
    }
    stateObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) {
      [weak self] _, _ in
      Task { @MainActor in
        guard let self else { return }
        guard !self.closed else { return }
        self.waitingForData = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        self.playing = self.player.timeControlStatus == .playing
        if self.playing { self.finishStartup() }
        PlaybackSession.shared.publish(self)
      }
    }
    route = player.observe(\.isExternalPlaybackActive, options: [.initial, .new]) { [weak self] _, _ in
      Task { @MainActor in self?.routeChanged() }
    }
    let center = NotificationCenter.default
    tokens.append(
      center.addObserver(
        forName: AVAudioSession.interruptionNotification, object: session, queue: .main
      ) { [weak self] note in
        Task { @MainActor in
          guard let self, !self.closed,
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let kind = AVAudioSession.InterruptionType(rawValue: raw) else { return }
          if kind == .began {
            self.interruptedWhilePlaying = self.playing || self.player.rate > 0
            return
          }
          let shouldResume = self.interruptedWhilePlaying || self.wantsPlayback
          self.interruptedWhilePlaying = false
          guard kind == .ended, shouldResume else { return }
          try? AVAudioSession.sharedInstance().setActive(true)
          self.player.playImmediately(atRate: self.speed)
        }
      })
    tokens.append(
      center.addObserver(
        forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
      ) {
        [weak self] _ in
        Task { @MainActor in
          guard let self, !self.closed else { return }
          self.output()
          if self.wantsPlayback, self.player.timeControlStatus == .paused,
             self.player.currentItem?.status == .readyToPlay, !self.seeking {
            try? AVAudioSession.sharedInstance().setActive(true)
            self.player.playImmediately(atRate: self.speed)
          }
        }
      })
    start()
  }

  func output() {
    routeName = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "TV"
    // Keep channel negotiation and Enhance Dialogue under AVKit control.
    PlaybackSession.shared.publish(self)
  }

  /// Backgrounding must never stop playback the user started. The relay /
  /// container server lives in this process, so hold a background task and
  /// re-assert the audio session while intent is playing; renew on expiry.
  func backgroundTransition(background: Bool) {
    guard !closed else { return }
    if background {
      guard wantsPlayback || external || relay != nil else { return }
      beginBackgroundKeeper()
      try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
      try? AVAudioSession.sharedInstance().setActive(true)
      if wantsPlayback, player.timeControlStatus == .paused,
         player.currentItem?.status == .readyToPlay, !seeking {
        player.playImmediately(atRate: speed)
      }
    } else {
      endBackgroundKeeper()
      if wantsPlayback, player.timeControlStatus == .paused,
         player.currentItem?.status == .readyToPlay, !seeking {
        try? AVAudioSession.sharedInstance().setActive(true)
        player.playImmediately(atRate: speed)
      }
    }
  }

  private func beginBackgroundKeeper() {
    guard backgroundTask == .invalid else { return }
    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "RezkaLTPlayback") {
      [weak self] in
      Task { @MainActor in
        guard let self else { return }
        self.endBackgroundKeeper()
        if !self.closed, self.wantsPlayback || self.external || self.relay != nil {
          self.beginBackgroundKeeper()
        }
      }
    }
  }

  private func endBackgroundKeeper() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }

  func start(
    fallback: Bool = false, server: ViewingServer? = nil, positionOverride: Double? = nil,
    autoplay: Bool = true, forceResolve: Bool = false
  ) {
    switchTask?.cancel()
    switching = false
    switchTarget = nil
    switchPrevious = nil
    if !fallback {
      alternateTried = 0
      triedURLs = []
      stallRetriedURL = nil
      armDeadline(seconds:jobTimeout(server ?? ticket.server))
    }
    startTask?.cancel()
    watchdog?.cancel()
    loading = true
    let previous = source
    let marker = UUID()
    serial = marker
    seekID = UUID()
    seeking = false
    let job = ticket
    let wanted = server ?? job.server ?? playingServer ?? Preferences.shared.server
    let retry = fallback || previous != nil || forceResolve
    let position = positionOverride ?? (ticket.trailer ? 0 : library?.position(ticket.key) ?? 0)
    if (!retry || job.direct), let input = job.source {
      let original = ReadyVideo.preferred(input)
      if original.url != input.url { repairTried = true }
      source = original
      available = original.captions
      if original.url.isFileURL,
        ["mkv","webm","avi"].contains(original.url.pathExtension.lowercased()),
        !repairTried, CompatibleVideo.existing(original.url) == nil
      {
        lastKnown = position
        // Reuse or build the virtual MP4 index that exposes the
        // original samples to AVPlayer, without an export or a two-second probe.
        recoverLocal(airPlay: external)
        return
      }
      install(original, position: position, autoplay: autoplay)
      return
    }
    startTask = Task { [weak self] in
      do {
        let found: Stream
        if let original = job.source, !retry || original.url.isFileURL || job.trailer {
          found = original
        } else {
          if job.key.work.path.hasPrefix("local/") { throw Problem.file }
          var route = job.episode
          if route == nil && !retry {
            let record = try? await Catalog.shared.details(job.key.work)
            route = record?.episodes.first { $0.number == job.key.episode }
          }
          if route == nil && !job.key.work.series {
            route = Episode(number:0,pages:[],origin:job.key.work.shareURL)
          }
          if route == nil {
            if let fresh = try? await Catalog.shared.retryEpisode(
              job.key.work, number: job.key.episode, replacing: route)
            {
              route = fresh
            }
          }
          try Task.checkCancellation()
          guard let route, route.number == job.key.episode else { throw Problem.stream }
          if fallback {
            let excluded = triedURLs.union(previous.map { [$0.url] } ?? [])
            if let ready = await Sources.shared.alternate(route,work:job.key.work,excluding:excluded) {
              found = ready
            } else {
              found = try await Resolver.resolve(route,work:job.key.work,excluding:excluded,server:wanted)
            }
          } else {
            do {
              found = try await Sources.shared.get(
                route, work: job.key.work, server: wanted)
            } catch {
              try Task.checkCancellation()
              if [.timeout,.verification,.blocked].contains(Problem.classify(error)) { throw error }
              guard
                let updated = try? await Catalog.shared.retryEpisode(
                  job.key.work, number: job.key.episode, replacing: route)
              else { throw error }
              try Task.checkCancellation()
              found = try await Sources.shared.get(
                updated, work: job.key.work, server: wanted)
            }
          }
        }
        try Task.checkCancellation()
        guard let self, self.serial == marker else { return }
        if !fallback && !found.url.isFileURL {
          // Resolution and playback startup have separate budgets.
          self.armDeadline(seconds:28)
        }
        self.source = found
        self.available = found.captions
        self.relayFailed = false
        self.install(found, position: position, autoplay: autoplay)
      } catch {
        guard let self, self.serial == marker, !Task.isCancelled, !self.closed else { return }
        let reason = Problem.classify(error)
        // Without a first stream, Auto has already tested every native
        // provider. Repeating the same race just stalls the watch sheet.
        if self.source == nil || reason == .offline || reason == .file || !self.retryAlternate() {
          self.theater?.reject(self, reason: reason)
        }
      }
    }
  }

  private func jobTimeout(_ choice:ViewingServer?) -> Double {
    return choice == .auto ? 33 : 38
  }

  func armDeadline(seconds: Double = 24) {
    deadlineAt = Date().addingTimeInterval(seconds)
    overall?.cancel()
    overall = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
      guard let self, self.loading, !self.closed else { return }
      if self.source?.url.isFileURL == true {
        if self.repairTried { self.theater?.reject(self,reason:.codec) }
        else { self.recoverLocal() }
        return
      }
      if self.switchPrevious != nil { self.failed(); return }
      if let item = self.player.currentItem, item.status == .readyToPlay, self.readyMarker == self.serial,
         !self.seeking, self.player.timeControlStatus == .paused, item.currentTime().seconds > 0 {
        self.finishStartup()
        return
      }
      self.theater?.reject(self, reason: .timeout)
    }
  }

  var deadlineRemaining: Double {
    deadlineAt.map { $0.timeIntervalSinceNow } ?? 8
  }

  func install(_ input: Stream, position: Double, autoplay: Bool = true) {
    wantsPlayback = autoplay
    durationLoad?.cancel()
    seekExpiry?.cancel()
    // Relay/AirPlay installs for the same title must not wipe the known
    // duration: the receiver item often reports unknown duration, and
    // the timeline went empty. Remember it across installs.
    resolvedDuration = timeKey == ticket.key.id ? duration : 0
    if timeKey != ticket.key.id {
      timeKey = ticket.key.id
      duration = 0
      lastSecond = -1
      lastKnown = 0
    }
    self.position = position.isFinite ? max(0,position) : 0
    lastKnown = self.position
    let stream = input.selectingFile(ticket.quality,preference:Preferences.shared.quality)
    if stream.url != input.url, source?.url == input.url { source = stream }
    if stream.url.scheme == "https",
      let found = ViewingServer.allCases.first(where: { $0.label == stream.serverLabel })
    {
      playingServer = found
    }
    loadVariantsSoon(stream)
    let marker = UUID()
    serial = marker
    seekID = UUID()
    seeking = false
    loading = true
    status?.invalidate()
    watchdog?.cancel()
    let center = NotificationCenter.default
    while tokens.count > 2 { center.removeObserver(tokens.removeLast()) }
    if relay == nil {
      legible = nil
      audible = nil
      trackLanguage = nil
      embeddedTitle = nil
      native = []
      voices = []
    }
    let item: AVPlayerItem
    if primed == stream, let ready = player.currentItem, ready.status != .failed {
      item = ready
    } else {
      item = ReadyVideo.item(for: stream, resolution: chosenQuality ?? 0)
    }
    primed = nil
    applyResolution(to: item)
    applyQualityCap(to: item)
    applyBuffering(to: item)
    player.defaultRate = speed
    applySelectionCriteria()
    if player.currentItem !== item { player.replaceCurrentItem(with: item) }
    attachMetadata(to: item, marker: marker)
    applyAudio()
    if let voice = chosenVoice { chooseVoice(voice, rebuildRelay: false) }
    status = item.observe(\.status, options: [.new]) { [weak self] _, _ in
      Task { @MainActor in
        guard let self, marker == self.serial else { return }
        switch self.player.currentItem?.status {
        case .readyToPlay:
          self.ready(position: position, autoplay: autoplay, marker: marker)
        case .failed: self.failed()
        default: break
        }
      }
    }
    tokens.append(
      center.addObserver(
        forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
      ) {
        [weak self] _ in
        Task { @MainActor in
          guard let self, marker == self.serial else { return }
          self.save(ended: true)
          if self.ticket.trailer { self.player.pause() } else { self.advance(marker: marker) }
        }
      })
    tokens.append(
      center.addObserver(
        forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
      ) {
        [weak self] _ in
        Task { @MainActor in if self?.serial == marker { self?.failed() } }
      })
    tokens.append(
      center.addObserver(
        forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main
      ) {
        [weak self] _ in
        Task { @MainActor in if self?.serial == marker { self?.syncSelection() } }
      })
    if item.status == .readyToPlay {
      ready(position: position, autoplay: autoplay, marker: marker)
    } else if item.status == .failed {
      failed()
      return
    }
    guard marker == serial, !closed, loading else { return }
    let budget = deadlineAt.map { $0.timeIntervalSinceNow } ?? 24
    let stall = stream.url.isFileURL ? 15.0 : min(14.0, max(6.0,budget * 0.48))
    watchdog = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(stall)) } catch { return }
      guard let self, self.serial == marker, self.loading,
        self.player.timeControlStatus != .paused || self.player.currentItem?.status != .readyToPlay
      else { return }
      if let item = self.player.currentItem, item.status == .readyToPlay, !stream.url.isFileURL,
        self.deadlineAt != nil, (self.seeking || item.isPlaybackLikelyToKeepUp || !item.loadedTimeRanges.isEmpty) {
        return
      }
      if !stream.url.isFileURL, self.relay == nil, !self.ticket.trailer, self.retryAlternate() { return }
      if self.stallRetriedURL != stream.url {
        self.stallRetriedURL = stream.url
        stream.invalidateAsset()
        self.install(
          stream, position: self.lastKnown > 0 ? self.lastKnown : position, autoplay: autoplay)
      } else {
        self.failed()
      }
    }
  }

  private func ready(position: Double, autoplay: Bool, marker: UUID) {
    guard let item = player.currentItem, marker == serial, readyMarker != marker else { return }
    if !ticket.direct, !ticket.trailer, let source, !source.url.isFileURL,
      item.duration.seconds.isFinite, item.duration.seconds > 0,
      !Programme.duration(item.duration.seconds, for: ticket.key.work)
    {
      failed()
      return
    }
    let position = PlaybackPolicy.resume(position,length:item.duration.seconds)
    if position == 0 { self.position = 0; lastKnown = 0 }
    readyMarker = marker
    updateDuration(item)
    if !item.duration.seconds.isFinite || item.duration.seconds <= 0 {
      durationLoad = Task { [weak self,weak item] in
        guard let item, let time = try? await item.asset.load(.duration),
              let self, !Task.isCancelled, self.serial == marker, !self.closed,
              self.player.currentItem === item else { return }
        self.resolvedDuration = time.seconds
        self.updateDuration(item)
        PlaybackSession.shared.publish(self)
      }
    }
    switching = false
    switchTarget = nil
    switchPrevious = nil
    indexing = nil
    theater?.show(self)
    PlaybackSession.shared.start(self)
    captureLocalCover(item,marker:marker)
    applyQualityCap(to: item)
    applySubtitleStyle()
    player.defaultRate = speed
    if position.isFinite && position >= 1 { lastKnown = position }
    if external, relay == nil, !relayPreparing, !relayFailed, relayNeeded {
      prepareRelay()
    }
    if autoplay {
      if external, relay == nil, relayNeeded {
        // Never hand the TV a 127.0.0.1/file item while the LAN relay
        // is still preparing: it fails there, then the relay install
        // restarts playback — the AirPlay glitch loop. Wait for relay;
        // its install autoplays at the preserved position.
        if !relayPreparing { prepareRelay(force: true) }
        player.pause()
        return
      }
      checkTransfer()
      if position.isFinite && position >= 1 {
        seeking = true
        let operation = seekID
        resumeSeek(position, marker: marker, operation: operation, retry: true)
      } else if !external && relay == nil && source?.url.isFileURL == false {
        // Start on the first playable frame. Leave stall recovery to AVPlayer.
        player.playImmediately(atRate:speed)
      } else {
        player.play()
      }
    } else {
      loading = false
      watchdog?.cancel()
      overall?.cancel()
      deadlineAt = nil
      // Paused restore (AirPlay off / voice change) must still land on
      // the saved position, not at 0.
      if position.isFinite && position >= 1 {
        seeking = true
        let operation = seekID
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                    toleranceBefore: CMTime(seconds: 1.5, preferredTimescale: 600),
                    toleranceAfter: CMTime(seconds: 1.5, preferredTimescale: 600)) { [weak self] _ in
          Task { @MainActor in
            guard let self, self.seekID == operation else { return }
            self.seeking = false
            self.lastKnown = position
          }
        }
      }
    }
    Task { [weak self] in
      let subs = try? await item.asset.loadMediaSelectionGroup(for: .legible)
      guard let self, self.serial == marker else { return }
      let audio = try? await item.asset.loadMediaSelectionGroup(for: .audible)
      guard self.serial == marker else { return }
      if self.relay != nil {
        // Relay item has no original audio/subtitle groups; keep snapshot.
      } else if let audio, !audio.options.isEmpty {
        self.audible = audio
        self.voices = audio.options.map(\.displayName)
      } else {
        let tracks = (try? await item.asset.loadTracks(withMediaType: .audio)) ?? []
        var names = [String]()
        for track in tracks {
          let tag = try? await track.load(.extendedLanguageTag)
          let label = LanguageLabel.label(
            name: nil, tag: tag, lithuanian: Preferences.shared.language != "en")
          names.append(label ?? t("Nežinoma kalba", "Unknown language"))
          if self.trackLanguage == nil, let tag, tag != "und" { self.trackLanguage = tag }
        }
        if !names.isEmpty { self.voices = names }
      }
      if let audio, let voice = self.chosenVoice, audio.options.indices.contains(voice) {
        item.select(audio.options[voice], in: audio)
      } else if let audio {
        self.selectAudio(item, group: audio)
        if let active = item.currentMediaSelection.selectedMediaOption(in: audio) {
          self.chosenVoice = audio.options.firstIndex(of: active)
        }
      }
      if self.external { self.applyAirPlayAudio() }
      self.configureCaptions(subs)
      self.refreshPresentation()
      if let original = self.source {
        let info = await Facts.read(original)
        if self.serial == marker {
          self.facts = info
          let playable = self.legible.map { group in
            self.selectableIndices(group).contains { !self.generated(group.options[$0]) }
          } ?? false
          if !playable, !info.textRenditions.isEmpty, self.relay == nil {
            let previous = self.available
            self.available = Caption.merged(previous,info.textRenditions)
            if self.available.count > previous.count, !self.userSelected, self.captionsOff, self.cues.isEmpty,
               let index = Preferences.shared.subtitles.select(self.available.map(\.name)) {
              self.loadCaption(self.available[index])
            }
          }
          self.refreshStats()
          self.refreshPresentation()
        }
      }
    }
  }

  private func resumeSeek(_ position: Double, marker: UUID, operation: UUID, retry: Bool) {
    player.seek(
      to: CMTime(seconds: position, preferredTimescale: 600),
      toleranceBefore: CMTime(seconds: 1.5, preferredTimescale: 600),
      toleranceAfter: CMTime(seconds: 1.5, preferredTimescale: 600)
    ) { [weak self] finished in
      Task { @MainActor in
        guard let self, self.serial == marker, self.seekID == operation else { return }
        if !finished, retry {
          self.resumeSeek(position, marker: marker, operation: operation, retry: false)
          return
        }
        self.seeking = false
        self.player.defaultRate = self.speed
        self.player.play()
      }
    }
  }

  func selectAudio(_ item: AVPlayerItem, group: AVMediaSelectionGroup) {
    // A Lithuanian dub wins over the default English track.
    let lithuanian = chosenVoice == nil ? group.options.first { option in
      option.isPlayable && LanguageLabel.code(
        name: option.displayName,
        tag: option.extendedLanguageTag ?? option.locale?.identifier) == "lt"
    } : nil
    guard
      let original = lithuanian
        ?? item.currentMediaSelection.selectedMediaOption(in: group) ?? group
        .defaultOption
        ?? group.options.first,
      let tag = original.extendedLanguageTag ?? original.locale?.identifier
    else { return }
    let wanted = LanguageLabel.code(name: original.displayName, tag: tag)
    let options = group.options.filter { option in
      option.isPlayable
        && LanguageLabel.code(name: option.displayName,
                              tag: option.extendedLanguageTag ?? option.locale?.identifier) == wanted
        && option.hasMediaCharacteristic(.describesVideoForAccessibility)
          == original.hasMediaCharacteristic(.describesVideoForAccessibility)
        && option.hasMediaCharacteristic(.isAuxiliaryContent)
          == original.hasMediaCharacteristic(.isAuxiliaryContent)
    }
    func score(_ value: AVMediaSelectionOption) -> Int {
      let formats = value.mediaSubTypes.map(\.uint32Value)
      return external ? Fidelity.airPlayAudioScore(formats) : Fidelity.audioScore(formats)
    }
    let active = item.currentMediaSelection.selectedMediaOption(in: group)
    if let best = options.max(by: { score($0) < score($1) }),
      score(best) > score(original) || (lithuanian != nil && active !== best) {
      item.select(best, in: group)
      chosenVoice = group.options.firstIndex(of: best)
    }
  }

  // External playback hands decoding to the TV. A track the phone decodes
  // (E-AC-3, lossless, DTS) can be silent there, so re-pick the same
  // language in a codec AirPlay receivers accept, and re-assert the audio
  // session / mute / volume for the new route.
  func applyAirPlayAudio() {
    guard external, let item = player.currentItem else { return }
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.playback, mode: .moviePlayback)
    try? session.setActive(true)
    applyAudio()
    Task { [weak self] in
      let group = try? await item.asset.loadMediaSelectionGroup(for: .audible)
      guard let self, self.external, self.player.currentItem === item else { return }
      if let group, !group.options.isEmpty {
        self.audible = group
        self.voices = group.options.map(\.displayName)
        if let n = self.explicitVoice, group.options.indices.contains(n), group.options[n].isPlayable {
          if item.currentMediaSelection.selectedMediaOption(in:group) != group.options[n] {
            item.select(group.options[n], in:group)
          }
          self.chosenVoice = n
          self.refreshPresentation()
          return
        }
        let current = item.currentMediaSelection.selectedMediaOption(in: group)
          ?? self.chosenVoice.flatMap { group.options.indices.contains($0) ? group.options[$0] : nil }
          ?? group.defaultOption ?? group.options.first
        if let current {
          let tag = current.extendedLanguageTag ?? current.locale?.identifier
          let sameLanguage = group.options.filter { option in
            option.isPlayable
              && (option.extendedLanguageTag ?? option.locale?.identifier) == tag
              && option.hasMediaCharacteristic(.describesVideoForAccessibility)
                == current.hasMediaCharacteristic(.describesVideoForAccessibility)
              && option.hasMediaCharacteristic(.isAuxiliaryContent)
                == current.hasMediaCharacteristic(.isAuxiliaryContent)
          }
          func score(_ value: AVMediaSelectionOption) -> Int {
            Fidelity.airPlayAudioScore(value.mediaSubTypes.map(\.uint32Value))
          }
          if let best = sameLanguage.max(by: { score($0) < score($1) }) {
            if score(best) >= 4 && score(best) > score(current) && tag != nil {
              if best !== current {
                item.select(best, in: group)
                self.chosenVoice = group.options.firstIndex(of: best)
                self.refreshPresentation()
              }
              return
            }
          }
        }
      }
      // No AAC/AC-3 option: keep playing; never export whole file mid-playback.
    }
  }

  func retryAlternate() -> Bool {
    // A named server is a user choice. Only Auto may cross to another source.
    guard !ticket.direct, (ticket.server ?? Preferences.shared.server) == .auto, !ticket.trailer, source?.url.isFileURL != true,
      !ticket.key.work.path.hasPrefix("local/")
    else { return false }
    guard deadlineRemaining > 1.2 else { return false }
    if deadlineAt == nil { armDeadline() }
    guard alternateTried < ViewingServer.native.count else { return false }
    alternateTried += 1
    if let source { triedURLs.insert(source.url); source.invalidateAsset(); Task { await Sources.shared.invalidate(source) } }
    loading = true
    start(fallback: true, server: .auto, positionOverride: lastKnown > 0 ? lastKnown : nil)
    return true
  }

  private func failed() {
    ImportLog.write("playback failed ext=" + (source?.url.pathExtension ?? "?")
      + " external=" + String(external) + " relay=" + String(relay != nil)
      + " repairTried=" + String(repairTried) + " pos=" + String(Int(lastKnown)))
    if let previous = switchPrevious {
      if let target = switchTarget { reportSwitchIssue(target) }
      switchPrevious = nil
      switching = false
      switchTarget = nil
      ticket.server = priorServer ?? ViewingServer.allCases.first { $0.label == previous.serverLabel }
      Preferences.shared.server = ticket.server ?? .auto
      relayTask?.cancel()
      relay?.close()
      relay = nil
      relayPreparing = false
      relayFailed = false
      source = previous
      available = previous.captions
      armDeadline()
      install(previous, position: lastKnown, autoplay: resumeSwitch)
      return
    }
    save()
    player.pause()
    status?.invalidate()
    watchdog?.cancel()
    if let source { source.invalidateAsset(); Task { await Sources.shared.invalidate(source) } }
    if source?.url.isFileURL == true,
       ["mkv","webm","avi"].contains(source?.url.pathExtension.lowercased() ?? ""),
       !repairTried {
      relay?.close(); relay = nil; relayPreparing = false
      recoverLocal(airPlay: external)
    } else if relay != nil {
      if external && relayRetries < 2 {
        relayRetries += 1
        relayFailed = false
        loading = true
        prepareRelay(force: true)
        return
      }
      relayFailed = true
      restoredOnce = true
      let hadCues = !cues.isEmpty
      restoreOriginal()
      if hadCues && !external { note = .captions }
    } else if source?.url.isFileURL == true {
      if ["mkv","webm","avi"].contains(source?.url.pathExtension.lowercased() ?? ""),
        !repairTried
      {
        recoverLocal(airPlay: external)
      } else if external && virtualMovie == nil && !localRelay && !restoredOnce && source?.url.pathExtension != "movpkg" {
        localRelay = true
        restoredOnce = true
        loading = true
        armDeadline(seconds:35)
        prepareRelay(force:true)
      } else {
        recoverLocal()
      }
    } else if retryAlternate() {
      return
    } else {
      let cause = player.currentItem?.error as NSError?
      let status = player.currentItem?.errorLog()?.events.last?.errorStatusCode
      let reason: Problem
      if source?.url.isFileURL == true { reason = .file }
      else if let code = status, [401,403].contains(code) { reason = .blocked }
      else if status == 404 || status == 410 { reason = .missing }
      else if let cause, cause.domain == NSURLErrorDomain { reason = Problem.classify(cause) }
      else { reason = .stream }
      theater?.reject(self, reason: reason)
    }
  }

  // Every audio language, listed normally even when there is only one
  // (AVKit's own menu shows nothing for a single Lithuanian track).
  var voiceLabels: [String] {
    if let audible, !audible.options.isEmpty {
      let names = audible.options.map { option -> String in
        let language = LanguageLabel.label(name: option.displayName,
                            tag: option.extendedLanguageTag ?? option.locale?.identifier,
                            lithuanian: Preferences.shared.language != "en")
          ?? t("Nežinoma kalba", "Unknown language")
        let codec = option.mediaSubTypes.compactMap { code -> String? in
          let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code.uint32Value >> $0) }
          switch String(decoding: bytes, as: UTF8.self) {
          case "aac ", "aach": return "AAC"
          case "ac-3": return "AC-3"
          case "ec-3": return "E-AC-3"
          case "lpcm": return "PCM"
          case "alac": return "ALAC"
          case "flac": return "FLAC"
          case ".mp3": return "MP3"
          default: return nil
          }
        }.first
        let title = option.displayName.trimmingCharacters(in: .whitespaces)
        var parts = [language]
        if !title.isEmpty, title.lowercased() != language.lowercased(),
           !title.lowercased().contains("unknown") {
          parts.append(title)
        }
        if let codec { parts.append(codec) }
        return parts.joined(separator: " · ")
      }
      return names.enumerated().map { n, name in
        let same = names.filter { $0 == name }.count
        return same > 1 ? name + " · " + String(n + 1) : name
      }
    }
    if !voices.isEmpty {
      return voices.map {
        LanguageLabel.label(name: $0, tag: nil,
                            lithuanian: Preferences.shared.language != "en") ?? $0
      }
    }
    if let label = spokenLanguage(trackLanguage) { return [label] }
    return []
  }

  var audioLabel: String {
    // Only a language we actually detected: the track NAME wins over its
    // tag (a Lithuanian dub is often tagged "en"), and nothing is shown
    // before playback instead of a guessed "Anglų".
    if let audible, let active = player.currentItem?.currentMediaSelection.selectedMediaOption(in: audible) {
      if let value = LanguageLabel.label(
        name: active.displayName,
        tag: active.extendedLanguageTag ?? active.locale?.identifier,
        lithuanian: Preferences.shared.language != "en") { return value }
      return ""
    }
    return spokenLanguage(trackLanguage) ?? ""
  }

  var subtitleLabel: String {
    if let embeddedChoice, native.indices.contains(embeddedChoice) { return native[embeddedChoice] }
    if let chosen { return chosen }
    let all = native + available.map(\.name)
    return all.isEmpty ? t("Nėra", "None") : t("Išjungti", "Off")
  }

  var qualityLabel: String {
    if let quality = facts.quality { return quality }
    let size = player.currentItem?.presentationSize ?? .zero
    return Fidelity.pixels(width: Double(size.width), height: Double(size.height))
      ?? t("Nenustatyta", "Unknown")
  }

  func switchServer(_ server: ViewingServer) {
    guard !ticket.direct else { return }
    guard !ticket.trailer, source?.url.isFileURL != true, !loading,
      !ticket.key.work.path.hasPrefix("local/"), let current = source else { return }
    switchTask?.cancel()
    let change = UUID()
    switchID = change
    switchTarget = nil
    switching = false
    if current.serverLabel == server.label || server == .auto {
      Preferences.shared.server = server
      ticket.server = server
      return
    }
    switching = true
    switchTarget = server
    let itemID = serial
    switchTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.switchID == change, self.serial == itemID {
          self.switching = false
          self.switchTarget = nil
        }
      }
      do {
        let found = try await Deadline.run(jobTimeout(server)) { try await self.resolveSwitch(server) }
        try Task.checkCancellation()
        guard self.serial == itemID, self.switchID == change, !self.closed,
              found.serverLabel == server.label else { return }
        let now = self.player.currentTime().seconds
        let at = self.seeking ? self.position : (now.isFinite ? now : self.lastKnown)
        self.resumeSwitch = self.player.timeControlStatus != .paused
        self.priorServer = self.ticket.server ?? Preferences.shared.server
        self.switchPrevious = current
        self.ticket.server = server
        Preferences.shared.server = server
        self.save()
        self.relayTask?.cancel()
        self.relay?.close()
        self.relay = nil
        self.relayPreparing = false
        self.relayFailed = false
        self.relayRetries = 0
        self.alternateTried = 0
        self.triedURLs = []
        self.stallRetriedURL = nil
        self.source = found
        self.available = found.captions
        self.chosenVoice = nil
        self.explicitVoice = nil
        self.voices = []
        self.audible = nil
        self.variants = []
        self.ticket.quality = nil
        self.chooseQuality(nil)
        self.lastKnown = at
        self.armDeadline()
        self.install(found, position: at, autoplay: self.resumeSwitch)
      } catch {
        if !Task.isCancelled, self.serial == itemID, self.switchID == change, !self.closed {
          self.reportSwitchIssue(server)
        }
      }
    }
  }

  var switchIssue: String?

  func reportSwitchIssue(_ server: ViewingServer) {
    let message = server.label + t(" nepasiekiamas. Paliktas ankstesnis srautas.", " unavailable. Kept the current stream.")
    switchIssue = message
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      if self?.switchIssue == message { self?.switchIssue = nil }
    }
  }

  private func resolveSwitch(_ server: ViewingServer) async throws -> Stream {
    let job = ticket
    var route = job.episode
    if route == nil {
      let record = try? await Catalog.shared.details(job.key.work)
      route = record?.episodes.first { $0.number == job.key.episode }
    }
    if let route, route.number == job.key.episode,
      let stream = try? await Sources.shared.get(route, work: job.key.work, server: server)
    {
      return stream
    }
    try Task.checkCancellation()
    let fresh = try await Catalog.shared.retryEpisode(job.key.work, number: job.key.episode, replacing: route)
    guard fresh.number == job.key.episode else { throw Problem.stream }
    return try await Sources.shared.get(fresh, work: job.key.work, server: server)
  }

  func chooseVoice(_ index: Int, rebuildRelay: Bool = true) {
    guard let item = player.currentItem else { return }
    let marker = UUID()
    voiceChange = marker
    explicitVoice = index
    chosenVoice = index
    Task { [weak self] in
      let group = try? await item.asset.loadMediaSelectionGroup(for: .audible)
      guard let self, self.voiceChange == marker, self.player.currentItem === item else { return }
      if let group, group.options.indices.contains(index), group.options[index].isPlayable {
        self.audible = group
        self.voices = group.options.map { $0.displayName }
        item.select(group.options[index], in: group)
        self.refreshPresentation()
        // The TV may already hold a relay/virtual header with the old
        // track enabled; rebuild it so the choice is audible there too.
        if rebuildRelay, self.external, self.relay != nil || self.virtualMovie != nil {
          self.prepareRelay(force: true)
        }
        return
      }
      // No selectable group on this item (relay snapshot / raw tracks):
      // rebuild through the relay instead of silently doing nothing.
      if rebuildRelay, self.external, self.relayNeeded {
        self.prepareRelay(force: true)
      } else if rebuildRelay, let source = self.source {
        self.install(source, position: self.lastKnown, autoplay: self.wantsPlayback)
      }
      self.refreshPresentation()
    }
  }

  /// Remote/Now Playing play is explicit intent: resume even when the
  /// player is waitingToPlay (not .paused), where toggle() via the
  /// session handler used to no-op and playback never resumed.
  func resume() {
    wantsPlayback = true
    if seeking { seekIntentPlaying = true; return }
    if let item = player.currentItem, item.duration.seconds.isFinite,
      item.duration.seconds - player.currentTime().seconds <= 0.3
    { player.seek(to: .zero) }
    player.playImmediately(atRate: speed)
    PlaybackSession.shared.publish(self)
  }

  func toggle() {
    if seeking {
      seekIntentPlaying.toggle()
      wantsPlayback = seekIntentPlaying
      if !seekIntentPlaying { player.pause() }
      PlaybackSession.shared.publish(self)
      return
    }
    if player.timeControlStatus == .paused || !wantsPlayback {
      wantsPlayback = true
      if let item = player.currentItem, item.duration.seconds.isFinite,
        item.duration.seconds - player.currentTime().seconds <= 0.3
      { player.seek(to: .zero) }
      player.playImmediately(atRate: speed)
    } else {
      wantsPlayback = false
      player.pause()
      save()
    }
  }

  func skip(_ seconds: Double) {
    let actual = player.currentTime().seconds
    let base = seeking || !actual.isFinite ? position : actual
    let target = max(0, base + seconds)
    seek(to: target, toleranceSeconds: 0.25)
  }

  func seek(to seconds: Double, toleranceSeconds: Double = 1.5) {
    performSeek(to: seconds, toleranceSeconds: toleranceSeconds, retry: true)
  }

  private func performSeek(to seconds: Double, toleranceSeconds: Double, retry: Bool) {
    guard seconds.isFinite, !closed, player.currentItem?.status == .readyToPlay else { return }
    let target = duration > 0 ? min(max(seconds, 0), max(duration - 0.5, 0)) : max(seconds, 0)
    position = target
    lastKnown = target
    if retry {
      seekIntentPlaying = wantsPlayback || player.timeControlStatus != .paused
    }
    seeking = true
    let marker = serial
    let operation = UUID()
    seekID = operation
    seekExpiry?.cancel()
    seekExpiry = Task { [weak self] in
      do { try await Task.sleep(for:.seconds(9)) } catch { return }
      guard let self, self.seekID == operation, self.serial == marker, !self.closed, self.seeking else { return }
      if retry {
        self.performSeek(to: target, toleranceSeconds: toleranceSeconds, retry: false)
        return
      }
      // Receiver never acknowledged the seek: rebuild the item at the
      // target instead of silently reverting to the film start.
      self.seeking = false
      if self.external, self.relayNeeded {
        self.prepareRelay(force: true)
      } else if let source = self.source {
        self.install(source, position: target, autoplay: self.seekIntentPlaying)
      }
      PlaybackSession.shared.publish(self)
    }
    let tolerance = external
      ? CMTime(seconds: max(toleranceSeconds, 1), preferredTimescale: 600)
      : source?.url.isFileURL == true && relay == nil
        ? CMTime.zero : CMTime(seconds: toleranceSeconds, preferredTimescale: 600)
    player.seek(
      to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance,
      toleranceAfter: tolerance
    ) { [weak self] finished in
      Task { @MainActor in
        guard let self, self.seekID == operation, self.serial == marker, !self.closed else { return }
        if !finished, retry {
          self.performSeek(to: target, toleranceSeconds: toleranceSeconds, retry: false)
          return
        }
        if retry, self.external {
          let now = self.player.currentTime().seconds
          if now.isFinite, abs(now - target) > 2.5 {
            self.performSeek(to: target, toleranceSeconds: toleranceSeconds, retry: false)
            return
          }
        }
        self.seekExpiry?.cancel()
        self.seeking = false
        if self.seekIntentPlaying {
          self.wantsPlayback = true
          self.player.playImmediately(atRate: self.speed)
        }
        self.tick(self.player.currentTime().seconds)
        PlaybackSession.shared.publish(self)
        self.save()
      }
    }
  }

  func close() {
    wantsPlayback = false
    endBackgroundKeeper()
    closed = true
    save()
    theater?.close(self)
  }

  private func loadVariantsSoon(_ stream: Stream) {
    guard stream.hls else { variants = []; return }
    Task { [weak self] in
      guard let (master, base) = try? await Net.text(stream.url,ref:stream.referer,seconds:3.5) else { return }
      guard let self, self.source?.url == stream.url || self.source == nil else { return }
      self.variants = Facts.variants(master, at: base)
      if self.ticket.quality == nil, !self.ticket.trailer,
         let choice = QualityPolicy.pick(Preferences.shared.quality,in:self.variants) {
        self.chooseQuality(choice)
      }
    }
  }

  func chooseQuality(_ variant: QualityVariant?) {
    chosenQuality = variant?.height
    chosenBitRate = variant?.bandwidth ?? 0
    if let item = player.currentItem { applyQualityCap(to: item) }
  }

  func applyQualityCap(to item: AVPlayerItem) {
    guard let height = chosenQuality, height > 0 else {
      item.preferredMaximumResolution = .zero
      item.preferredMaximumResolutionForExpensiveNetworks = .zero
      item.preferredPeakBitRate = 0
      item.preferredPeakBitRateForExpensiveNetworks = 0
      return
    }
    let cap = CGSize(width: 7680, height: CGFloat(height))
    item.preferredMaximumResolution = cap
    item.preferredMaximumResolutionForExpensiveNetworks = cap
    let rate = chosenBitRate > 0 ? Double(chosenBitRate) * 1.05 : 0
    item.preferredPeakBitRate = rate
    item.preferredPeakBitRateForExpensiveNetworks = rate
  }

  func loadVariants() {
    guard let stream = source, stream.hls, variants.isEmpty else { return }
    Task { [weak self] in
      guard let (master, base) = try? await Net.text(stream.url,ref:stream.referer,seconds:3.5) else { return }
      guard let self, self.source?.url == stream.url else { return }
      self.variants = Facts.variants(master, at: base)
    }
  }

  func setSpeed(_ value: Float) {
    speed = value
    player.defaultRate = value
    if player.timeControlStatus != .paused { player.rate = value }
    PlaybackSession.shared.publish(self)
  }

  func applyBuffering(to item: AVPlayerItem? = nil) {
    let remote = external || relay != nil
    let localIndex = virtualMovie != nil && !remote
    player.automaticallyWaitsToMinimizeStalling = !localIndex
    (item ?? player.currentItem)?.preferredForwardBufferDuration = localIndex ? 2 : (remote ? 30 : 0)
  }

  func setMuted(_ value: Bool) {
    muted = value
    applyAudio()
  }

  func applyAudio() {
    applyBuffering()
    player.isMuted = muted || Preferences.shared.volume <= 0.001
    player.volume = Float(Preferences.shared.volume)
    player.currentItem?.audioTimePitchAlgorithm =
      Preferences.shared.preservePitch ? .spectral : .varispeed
  }

  func finishStartup() {
    guard loading && player.currentItem?.status == .readyToPlay else { return }
    loading = false
    watchdog?.cancel()
    overall?.cancel()
    deadlineAt = nil
    stallRetriedURL = nil
  }

  private func invalidDuration(_ seconds: Double) -> Bool {
    guard !ticket.direct, !ticket.trailer, let source, !source.url.isFileURL,
      seconds.isFinite, seconds > 0 else { return false }
    return !Programme.duration(seconds, for: ticket.key.work)
  }

  private func updateDuration(_ item: AVPlayerItem) {
    let remembered = resolvedDuration > 0 ? resolvedDuration : (virtualMovie?.duration ?? 0)
    let time = TransportTime(time: position, duration: item.duration.seconds, remembered: remembered)
    if let length = time.length, !invalidDuration(length), length != duration { duration = length }
  }

  func watchExternalClock() {
    airClock?.cancel()
    guard external, !closed else { return }
    // Read the same AVPlayer clock when AirPlay suppresses periodic callbacks.
    // No synthetic elapsed time or second playback session.
    airClock = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for:.milliseconds(600)) } catch { return }
        guard let self, self.external, !self.closed else { return }
        self.tick(self.player.currentTime().seconds)
      }
    }
  }

  func tick(_ seconds: Double) {
    guard seconds.isFinite, seconds >= 0 else { return }
    // During AirPlay the receiver item may never report readyToPlay on
    // the phone and periodic callbacks are suppressed; the external
    // clock must still move position/duration/timeline.
    guard player.currentItem?.status == .readyToPlay || external else { return }
    guard !closed, readyMarker == serial || external else { return }
    if invalidDuration(player.currentItem?.duration.seconds ?? 0) {
      readyMarker = nil
      failed()
      return
    }
    if !seeking && abs(position - seconds) > 0.2 { position = seconds }
    if !seeking && seconds > 0 { lastKnown = seconds }
    if seconds > lastAdvancePosition + 0.2 {
      lastAdvancePosition = seconds
      lastAdvanceAt = Date()
      stallRecoveries = 0
    } else if wantsPlayback, !seeking, !loading, readyMarker == serial,
              Date().timeIntervalSince(lastAdvanceAt) > 9,
              duration <= 0 || seconds < duration - 2 {
      // Whole-playback stall watchdog (background relay drain, receiver
      // freeze): reload at the saved position, then rebuild the relay.
      lastAdvanceAt = Date()
      stallRecoveries += 1
      if stallRecoveries == 1, external, relayNeeded {
        prepareRelay(force: true)
      } else if stallRecoveries <= 2, let source {
        install(source, position: lastKnown, autoplay: true)
      } else {
        note = .stream
      }
    }
    if let item = player.currentItem { updateDuration(item) }
    if player.timeControlStatus == .playing && seconds > 0 { finishStartup() }
    let line = cues.isEmpty || relay != nil ? "" : TimedText.showing(cues, at: seconds)
    if caption != line { caption = line }
    if relay != nil && player.timeControlStatus == .playing { relayRetries = 0 }
    if Int(seconds) != lastSecond {
      lastSecond = Int(seconds)
      if lastSecond % 15 == 0 { PlaybackSession.shared.publish(self) }
      if lastSecond % 5 == 0 {
        save()
        refreshStats()
      }
    }
  }

  func refreshStats() {
    guard let item = player.currentItem else { return }
    let size = item.presentationSize
    if let display = Fidelity.pixels(width: Double(size.width), height: Double(size.height)) {
      if facts.quality != display { facts.quality = display }
    }
  }

  func save(ended: Bool = false) {
    guard Preferences.shared.history, !ticket.direct, !ticket.trailer else { return }
    let item = player.currentItem
    let itemTime = item?.currentTime().seconds ?? 0
    let seconds = ended ? itemTime
      : TransportTime.savedTime(item:itemTime, last:lastKnown, seeking:seeking)
    let length = item?.duration.seconds ?? 0
    let total = length.isFinite && length > 0 ? length : duration
    guard !invalidDuration(total) else { return }
    // Closing AirPlay / relaunching must resume here: a save at 0 during
    // relay teardown used to erase the stored position entirely.
    if ended || seconds >= 2 {
      library?.data.update(ticket.key, time: seconds, length: total, ended: ended)
    }
  }

  func stop() {
    guard observer != nil || theater != nil else { return }
    durationLoad?.cancel()
    seekExpiry?.cancel()
    airClock?.cancel()
    seekID = UUID()
    serial = UUID()
    theater = nil
    wantsPlayback = false
    endBackgroundKeeper()
    closed = true
    transferCheck?.cancel()
    tagTask?.cancel()
    frameTask?.cancel()
    artTask?.cancel()
    repairTask?.cancel()
    PlaybackSession.shared.stop(self)
    save()
    seeking = false
    player.pause()
    startTask?.cancel()
    switchTask?.cancel()
    nextTask?.cancel()
    overall?.cancel()
    deadlineAt = nil
    watchdog?.cancel()
    subtitleTask?.cancel()
    relayTask?.cancel()
    if let observer {
      player.removeTimeObserver(observer)
      self.observer = nil
    }
    stateObserver?.invalidate()
    route?.invalidate()
    status?.invalidate()
    for token in tokens { NotificationCenter.default.removeObserver(token) }
    tokens.removeAll()
    player.replaceCurrentItem(with: nil)
    relay?.close()
    relay = nil
    containerServer?.close()
    containerServer = nil
    containerStream = nil
    virtualMovie = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}
