import MediaPlayer
import AVKit
import SwiftUI
import UIKit

/// Lock-protected snapshot for the mkv/avi scene: the GCD diagnostics
/// timer reads this (plus the server/loader logs) without touching the
/// main actor or the cooperative pool, so a starved main actor still
/// leaves a per-second heartbeat in the stage file.
private final class SceneDiagBox: @unchecked Sendable {
  private let lock = NSLock()
  private var snapshot = "none"
  private var ticks = 0
  func update(_ text: String) { lock.lock(); snapshot = text; lock.unlock() }
  func current() -> String { lock.lock(); defer { lock.unlock() }; return snapshot }
  func heartbeat() -> String {
    lock.lock(); ticks += 1; let tick = ticks; let snap = snapshot; lock.unlock()
    return "gcd=\(tick) snapshot=[\(snap)]"
  }
}

private final class ScenePollState: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  private var done = false
  var ticks: Int { lock.lock(); defer { lock.unlock() }; return count }
  func tick() -> Int { lock.lock(); count += 1; defer { lock.unlock() }; return count }
  func finish() -> Bool {
    lock.lock(); defer { lock.unlock() }
    if done { return false }
    done = true; return true
  }
}

enum SceneInput {
  static let route = ProcessInfo.processInfo.environment["RZ_SCENE"] ?? "home"
  static var headless: Bool { ["mkv","avi"].contains(route) }
  static let names = [
    "Paskutinė banga", "Baltos naktys", "Už horizonto", "Tylos kaina", "Kelionė", "Kalnų vėjas",
    "Atviras langas",
  ]
  static let drama = Link(path: "/zanrai/dramos", name: "Dramos")
  static let movie = Work(
    path: "/serialai/paskutine-banga-2-sezonas-online", title: names[0] + " 2 Sezonas",
    year: "2025", score: "8,3", genres: [drama])
  static let waiting = Work(
    path: "/filmas/ilgas-online", title: "Žmonės, kuriuos sutinkame atostogaudami")
  static func fetch(_ url: URL) async throws -> (String, URL) {
    if url.path.contains("ilgas-online") {
      try await Task.sleep(for: .seconds(12))
    } else if route == "early" && url.path.hasPrefix("/serialai/") {
      try await Task.sleep(for: .milliseconds(700))
    }
    return fixture(url)
  }
  static let clip = Bundle.main.url(forResource: "sample", withExtension: "mp4")

  static func fixture(_ address: URL) -> (String, URL) {
    if address.host == "www.visifilmai.lt" {
      return ("""
        <h1>Paskutinė banga (2025) Serialas</h1>
        <h2>Apie serialą</h2><p>Po ilgos kelionės seserys grįžta prie jūros. Krante jos aptinka seną žvejų namelį ir seniai nematytą šeimos fotografiją.</p>
        <h2>Vaidina</h2>
        """, address)
    }
    if address.path.hasPrefix("/serialai/") {
      return (
        """
        <h1>Paskutinė banga</h1>
        <a href="/serialai/paskutine-banga-1-sezonas-online/">1 Sezonas</a>
        <div class="original-title">The Last Wave</div>
        <div class="genres"><a href="/zanrai/dramos/">Dramos</a><a href="/zanrai/nuotykiai/">Nuotykiai</a></div>
        <div class="duration">49 min.</div>
        <div itemprop="description">Po ilgos kelionės laivu seserys grįžta prie jūros. Krante jos aptinka seną žvejų namelį ir seniai nematytą šeimos fotografiją. Tačiau likus vos kelioms valandoms iki audros jos turi nuspręsti, ar dar kartą išplaukti į atvirą jūrą.</div>
        <a href="/aktoriai/one/">Austė Gintarė isGabija</a><a href="/aktoriai/one-alt/">Austė Gintarė isSelf</a><a href="/aktoriai/two/">Saulius Ąžuolas isMatas</a><a href="/aktoriai/three/">Ieva Ugnė</a>
        <script>var data='1=a|x;2=b|x;3=c|x;4=d|x;5=e|x;6=f|x;7=g|x;8=h|x;9=i|x;';</script>
        """, address
      )
    }
    let html = names.enumerated().map { pair in
      let path =
        pair.offset == 0
        ? movie.path
        : (pair.offset == 2 ? "/serialai/uz-horizonto-1-sezonas-online/" : "/filmas/\(pair.offset)")
      let title =
        pair.element + (pair.offset == 0 ? " 2 Sezonas" : (pair.offset == 2 ? " 1 Sezonas" : ""))
      let style = pair.offset < 2 ? "featured" : ""
      return """
        <article class="\(style)"><a href="\(path)">\(title)</a><span>2025</span><span>IMDb: 8.3</span><a href="/zanrai/dramos/">Dramos</a></article>
        """
    }.joined()
    return (html, address)
  }

  @MainActor static var tab: SectionID {
    switch route {
    case "profile", "profile-en", "options", "appearance", "preferences", "behavior":
      return .settings
    case "files", "import", "imported", "badfile": return .files
    case "saved": return .bookmarks
    case "search": return .search
    default: return .home
    }
  }

  @MainActor static func setup(_ library: Library, _ theater: Theater, _ prefs: Preferences) {
    if route == "player" { UserDefaults.standard.set(false,forKey:"nativePlayerControls") }
    UserDefaults.standard.set(route == "grid", forKey: "catalogOnly")
    prefs.server = .auto
    prefs.language =
      ["profile-en", "options", "appearance", "preferences", "behavior"].contains(route)
      ? "en" : "lt"
    prefs.mode =
      ["light", "files", "profile-en", "catalog", "loading", "expanded"].contains(route)
      ? "light" : "dark"
    library.data = CollectionData()
    library.data.toggle(movie)
    library.data.update(
      PlayKey(work: movie, episode: 3), time: ["warm","early"].contains(route) ? 3 : 324, length: 2700)
    prefs.landscape = ["player", "trailer", "paused"].contains(route)
    if ["mkv","avi"].contains(route) {
      // Detached: index() is synchronous and AVPlayer decode must not
      // compete with Home feed/artwork work on the main actor, which
      // starved this scene past the harness wait on slow CI.
      Task.detached(priority:.userInitiated) {
        let dest = URL.documentsDirectory.appendingPathComponent(route+".txt")
        // Stage notes go to a separate file: the harness polls route.txt
        // for completion, so a stage note there made it terminate the app
        // (next scene launch) mid-AVPlayer-check on slow CI.
        let stageDest = URL.documentsDirectory.appendingPathComponent(route+"-stage.txt")
        var stage = "start"
        func note(_ text:String) {
          if text.hasPrefix("stage ") { stage = text; try? text.write(to:stageDest,atomically:true,encoding:.utf8) }
          else { try? text.write(to:dest,atomically:true,encoding:.utf8) }
        }
        // Watchdog on GCD, not the cooperative pool: if the scene task
        // starves/blocks anywhere below, this still writes a FAIL with
        // the last stage instead of expiring the 240s harness poll.
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+180) {
          guard !FileManager.default.fileExists(atPath:dest.path) else { return }
          let last = (try? String(contentsOf:stageDest,encoding:.utf8)) ?? "stage unknown"
          try? "FAIL \(route) watchdog at \(last)".write(to:dest,atomically:true,encoding:.utf8)
        }
        guard let file = Bundle.main.url(forResource:"index",withExtension:route) else {note("FAIL no fixture");return}
        do {
          let indexed = try MatroskaRemux.index(file)
          let server = try CaptionServer(source:Stream(url:file),cues:[],duration:0,virtual:indexed)
          defer { server.close() }
          note("stage indexed")
          let original = try await Deadline.run(5) { try await server.open(localOnly:true) }
          var parts = URLComponents(url:original,resolvingAgainstBaseURL:false)!
          parts.host = "127.0.0.1"
          guard let url = parts.url else { note("FAIL loopback");return }
          var req = URLRequest(url:url,timeoutInterval:4)
          req.setValue("bytes=17-649",forHTTPHeaderField:"Range")
          let (body,response) = try await Deadline.run(6) { try await URLSession.shared.data(for:req) }
          guard let http = response as? HTTPURLResponse, http.statusCode == 206,
            http.mimeType == "video/mp4", body == indexed.read(offset:17,count:633) else { note("FAIL \(route) HTTP range");return }
          note("stage range ok")
          note("stage asset load")
          // Local playback from the materialized temp file (HTTP
          // localhost and resource loader both served all bytes yet
          // AVPlayerItem stayed unknown, run 12); HTTP range above
          // still asserts the AirPlay relay path.
          let fileURL = try await Deadline.run(60) { try await VirtualMovieFile.materialize(indexed) }
          let fileSize = (try? fileURL.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? -1
          guard fileURL.isFileURL, fileSize == indexed.count else { note("FAIL \(route) materialize size=\(fileSize) count=\(indexed.count)"); return }
          let asset = AVURLAsset(url: fileURL)
          let duration = try await Deadline.run(15) { try await asset.load(.duration).seconds }
          let audio = try await Deadline.run(15) { try await asset.loadTracks(withMediaType:.audio) }
          let video = try await Deadline.run(15) { try await asset.loadTracks(withMediaType:.video) }
          guard duration > 5.8, duration < 6.2, !audio.isEmpty, !video.isEmpty else {note("FAIL \(route) tracks \(duration)");return}
          note("stage tracks ok")
          // Load the audible group before play so the default audio
          // option can be selected explicitly: run 14 was playable
          // but stuck in AVPlayerWaitingWhileEvaluatingBufferingRate
          // with bufferEmpty, i.e. buffering evaluation never
          // completed — an unselected alternate audio group is one
          // candidate, so do not leave selection to criteria.
          let audible = try? await Deadline.run(15) { try await asset.loadMediaSelectionGroup(for:.audible) }
          // AVPlayer is not thread-safe: create/play/poll on the main
          // actor like the real player, not this detached task.
          note("stage player create")
          // Mirror the app local-index player (Playback.applyBuffering
          // + playImmediately): audio session .playback active before
          // play, automaticallyWaitsToMinimizeStalling=false, small
          // preferredForwardBufferDuration, explicit default audio.
          // Run 14 used default waiting + play() and never left
          // buffering evaluation in the simulator.
          let player = await MainActor.run { () -> AVPlayer in
            try? AVAudioSession.sharedInstance().setCategory(.playback,mode:.moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            let item = AVPlayerItem(asset:asset)
            item.preferredForwardBufferDuration = 2
            if let audible, let option = audible.defaultOption ?? audible.options.first {
              item.select(option,in:audible)
            }
            let player = AVPlayer(playerItem:item)
            player.automaticallyWaitsToMinimizeStalling = false
            player.appliesMediaSelectionCriteriaAutomatically = false
            player.isMuted = true
            // Attach a layer like the real player: a bare AVPlayer
            // stayed status=unknown, time 0, for 180s in runs 10-13
            // (HTTP, loader and file:// alike), while UI-attached
            // players in other scenes advance.
            if let window = UIApplication.shared.connectedScenes
              .compactMap({ $0 as? UIWindowScene }).first?.windows.first {
              let layer = AVPlayerLayer(player:player)
              layer.frame = window.bounds
              window.layer.addSublayer(layer)
            }
            player.playImmediately(atRate:1)
            return player
          }
          defer { Task { @MainActor in player.pause() } }
          func diag() -> String {
            let item = player.currentItem
            let ranges = (item?.loadedTimeRanges ?? []).map { "\($0.timeRangeValue.start.seconds)+\($0.timeRangeValue.duration.seconds)" }.joined(separator:",")
            let selected = audible.flatMap { item?.currentMediaSelection.selectedMediaOption(in:$0)?.displayName } ?? "none"
            return "status=\(item?.status.rawValue ?? -1) error=\(String(describing:item?.error)) rate=\(player.rate) time=\(player.currentTime().seconds) likely=\(item?.isPlaybackLikelyToKeepUp ?? false) bufferEmpty=\(item?.isPlaybackBufferEmpty ?? true) ranges=[\(ranges)] playable=\(asset.isPlayable) readable=\(asset.isReadable) tcs=\(player.timeControlStatus.rawValue) wait=\(String(describing:player.reasonForWaitingToPlay)) tracks=[v\(video.count)/\(video.filter(\.isEnabled).count) a\(audio.count)/\(audio.filter(\.isEnabled).count)] audible=[\(audible?.options.count ?? -1) default=\(audible?.defaultOption?.displayName ?? "none") selected=\(selected)] errlog=\(item?.errorLog()?.events.map { "\($0.errorStatusCode):\($0.errorComment ?? "")" }.joined(separator:",") ?? "none") server=[\(server.diagnosticLog)] file=[\(fileURL.lastPathComponent) size=\(fileSize)]"
          }
          note("stage autoplay wait")
          // Diagnostics heartbeat on a dedicated GCD queue, not the
          // main actor and not the cooperative pool: run 9 left only
          // the plain stage line, i.e. the detached task's sleep/diag
          // never ran again after tracks. This timer keeps writing
          // every second even if both pools starve; the snapshot is
          // refreshed by the main-queue poll below, so a stale
          // snapshot next to a growing gcd counter proves main-actor
          // starvation, while a fresh snapshot with rate/time stuck
          // proves a player/loader stall.
          let diagBox = SceneDiagBox()
          // Never diag() here: this detached task touching AVPlayer
          // off-main can block on the player's internal lock and then
          // starve the main-queue poll (run 15: mainTicks=1, tcs=2,
          // time=0). First snapshot comes from the poll on main.
          diagBox.update("awaiting first main poll")
          let diagTimer = DispatchSource.makeTimerSource(
            queue: DispatchQueue(label:"rezka.scene.diag", qos:.utility))
          diagTimer.schedule(deadline:.now()+1, repeating:1)
          diagTimer.setEventHandler { [diagBox, server, fileURL, fileSize, stageDest] in
            let text = "stage autoplay wait \(diagBox.heartbeat()) server=[\(server.diagnosticLog)] file=[\(fileURL.lastPathComponent) size=\(fileSize)]"
            try? text.write(to:stageDest, atomically:true, encoding:.utf8)
          }
          diagTimer.resume()
          defer { diagTimer.cancel() }
          // Poll on the main queue (the player's own queue), not from
          // this detached task: AVPlayer is not thread-safe, and
          // currentTime()/loadedTimeRanges from the cooperative pool
          // can block on the player's internal lock. The continuation
          // resumes exactly once, on main.
          // GCD deadline resumes the poll even if the main queue
          // never fires its timer (run 13: watchdog at 180s, not
          // the 10s poll bound — main ticks are in the snapshot
          // now, so starvation vs player stall is distinguishable).
          let advanced = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let state = ScenePollState()
            let timer = DispatchSource.makeTimerSource(queue:.main)
            timer.schedule(deadline:.now()+0.1, repeating:0.1)
            timer.setEventHandler {
              let ticks = state.tick()
              diagBox.update("mainTicks=\(ticks) " + diag())
              let time = player.currentTime().seconds
              if time > 0.1 || ticks >= 150 {
                if state.finish() { timer.cancel(); cont.resume(returning: time > 0.1) }
              }
            }
            timer.resume()
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+20) {
              // Do not touch the player here: run 14's deadline called
              // diag()/currentTime() off-main and apparently blocked,
              // so the poll never resumed and only the 180s watchdog
              // fired. Resume from cached state only; the snapshot
              // (with mainTicks, or its absence) is the evidence.
              if state.finish() {
                timer.cancel()
                diagBox.update("mainTicks=\(state.ticks) gcdDeadline " + diagBox.current())
                cont.resume(returning: false)
              }
            }
          }
          guard advanced else {
            // Snapshot, not a fresh diag(): if the main queue is
            // starved, touching the player from here can block and
            // only the watchdog would report. Snapshot carries
            // mainTicks when the poll ran at all.
            note("FAIL \(route) autoplay \(diagBox.current())");return
          }
          if route == "mkv" {
            note("stage selection")
            guard audio.count == 2, let current = player.currentItem,
                  let tracks = try await Deadline.run(15) { try await asset.loadMediaSelectionGroup(for:.audible) },
                  tracks.options.count == 2 else { note("FAIL MKV alternate group, audio=\(audio.count)"); return }
            for option in tracks.options + [tracks.options[0]] {
              await MainActor.run { current.select(option,in:tracks) }
              try await Task.sleep(for:.milliseconds(240))
              guard await MainActor.run(body:{ current.currentMediaSelection.selectedMediaOption(in:tracks) == option }) else { note("FAIL MKV audio switch");return }
            }
          }
          note("stage playing")
          note("stage seek")
          let seek = await Deadline.value(15) { await MainActor.run { await player.seek(to:CMTime(seconds:3,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero) } } ?? false
          try await Task.sleep(for:.milliseconds(500))
          let seekTime = await MainActor.run { player.currentTime().seconds }
          guard seek, seekTime > 3.05 else { note("FAIL \(route) seek");return }
          note("stage frame")
          let still = try await Deadline.run(15) { try await AVAssetImageGenerator(asset:asset).image(at:CMTime(seconds:2,preferredTimescale:600)) }
          guard still.image.width == 192 else { note("FAIL \(route) frame");return }
          note("PASS \(route) 206 seek, \(audio.count) audio tracks, AVPlayer advanced and decoded frame" + (route == "mkv" ? ", switched EN/LT/EN" : ""))
        } catch { note("FAIL \(route) at \(stage): \(error.localizedDescription)") }
      }
      return
    }
    if route == "compatible", let clip {
      Task {
        let out = URL.documentsDirectory.appendingPathComponent("compatible.txt")
        do {
          let output = try await CompatibleVideo.export(clip)
          let valid = try await LocalVideoImport.probe(output)
          let original = FileManager.default.fileExists(atPath:clip.path)
          let result = valid && original && output != clip ? "PASS exported MP4 and original preserved" : "FAIL export"
          try result.write(to:out,atomically:true,encoding:.utf8)
        } catch { try? ("FAIL export " + error.localizedDescription).write(to:out,atomically:true,encoding:.utf8) }
      }
    }
    if route == "seven" {
      let work = Work(path:"/filmas/seven-775",title:"A Trip to the Moon",year:"1902",
                      listingURL:URL(string:"https://7movies.la/movie/775"))
      Task { @MainActor in
        try? await Task.sleep(for:.milliseconds(550))
        theater.open(Ticket(key:PlayKey(work:work,episode:0),episode:Episode(number:0,pages:[]),source:nil,server:.sevenMovies),library:library)
        let dest = URL.documentsDirectory.appendingPathComponent("seven.txt")
        for _ in 0..<140 {
          try? await Task.sleep(for:.milliseconds(100))
          if let active = theater.active, active.player.currentTime().seconds > 0.1 {
            try? "PASS 7Movies catalogue to native AVPlayer via test provider".write(to:dest,atomically:true,encoding:.utf8)
            return
          }
        }
        try? "FAIL 7Movies native route".write(to:dest,atomically:true,encoding:.utf8)
      }
    }
    if route == "live" {
      Task {
        let linked = await FilmIndex.fetch("tt0298148",series:false)
        async let lookup = FilmIndex.fetch("tt14129116",series:false)
        let cast = await CastDirectory.resolve(linked?.cast ?? [])
        let role = cast.first(where: { $0.path.hasPrefix("person/nm") }) ?? cast.first
        let pages = Task { () -> Shelf? in
          guard let role else { return nil }
          await PeopleCache.shared.note(role)
          return try? await People.credits(role.path)
        }
        let pictures = await withTaskGroup(of:Int.self) { g -> Int in
          for p in cast.prefix(3) {
            g.addTask {
              guard let image = await PersonAvatar.resolvedPhoto(p), image.size.width > 0 else { return 0 }
              return 1
            }
          }
          var decoded = 0
          for await n in g { decoded += n }
          return decoded
        }
        let work = await pages.value
        let target = await lookup
        let talent = FilmIndex.alias("Talentas žudyti",year:"2026")
        let log = [
          "IMDb Shrek 2 rating=\(linked?.score != nil) cast=\(cast.count) portraitsDecoded=\(pictures) credits=\(work?.items.count ?? 0)",
          "Talentas rating=\(target?.score != nil) cast=\(target?.cast.count ?? 0) 7Movies id=\(talent?.databaseID ?? "?")"
        ]
        try? log.joined(separator:"\n").write(to:URL.documentsDirectory.appendingPathComponent("metadata.txt"),atomically:true,encoding:.utf8)
      }
      Task { @MainActor in
        let p = AVPlayer(url: URL(string:"https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_4x3/bipbop_4x3_variant.m3u8")!)
        p.isMuted = true
        p.play()
        let shelf = try? await IndependentCatalog.page(path:"/",term:"",index:1,genre:nil)
        var record: Record?
        if let movie = shelf?.items.first(where:{ !$0.series }), let url = movie.listingURL {
          record = try? await IndependentCatalog.record(movie,url)
        }
        let count = shelf?.items.count ?? 0
        let report = URL.documentsDirectory.appendingPathComponent("live.txt")
        func write(_ status: String) {
          let output = "LIVE catalog=\(count) details=\(record != nil) Apple_HLS_advanced=\(p.currentTime().seconds > 0.1) provider=\(status)\n"
          try? output.write(to:report,atomically:true,encoding:.utf8)
        }
        write("pending")
        Task {
          let sample = "Shrek 2"
          let aliases = await TitleLookup.shared.names("Шрек 2")
          let names = await People.suggest("Nolan")
          let reference = await TitleLookup.shared.names(sample)
          var log = ["translations=" + aliases.names.joined(separator:"|"),"people=" + String(names.count)]
          log.append("exact title ID=" + String(reference.databaseID == "809"))
          if let item = SevenMovies.seed(reference) {
            let hits = await SevenMovies.listed(item)
            log.append("7Movies search rows=" + String(hits.count))
          }
          await withTaskGroup(of:String.self) { group in
            for host in IndependentCatalog.hosts + LookMovie.hosts {
              group.addTask {
                let base = host.host ?? "?"
                let look = LookMovie.hosts.contains(host)
                let address = look ? LookMovie.searchURL(sample,at:host)! : Filmux.searchURL("Šrekas 2",at:host)!
                do {
                  let (html,final) = try await Net.text(address,seconds:6)
                  let hits = look ? LookMovie.parse(html,at:final) : IndependentCatalog.parse(html,at:final).items
                  return base + " search rows=" + String(hits.count)
                } catch { return base + " search=" + Problem.classify(error).rawValue }
              }
            }
            for server in [ViewingServer.movy,.huraWatch,.lookMovie] {
              group.addTask {
                var stage = "search"
                do {
                  let found = server == .lookMovie ? try await LookMovie.search(sample) : try await ScreenPage.search(sample,on:server)
                  stage = "match"
                  guard let hit = found.first(where: { $0.showName == sample && $0.displayYear == "2004" }),
                        let url = hit.listingURL else { throw Problem.missing }
                  stage = "details"
                  let row:Record
                  if server == .lookMovie { row = try await LookMovie.details(hit,url) }
                  else { row = try await ScreenPage.details(hit,url,on:server) }
                  stage = "video"
                  guard let episode = row.episodes.first else { throw Problem.stream }
                  let result = try await Resolver.resolve(episode,work:row.work,server:server,solo:true)
                  let player = AVPlayer(playerItem:AVPlayerItem(asset:result.asset()))
                  player.isMuted = true
                  player.play()
                  defer { Task { @MainActor in player.pause() } }
                  for _ in 0..<70 {
                    try await Task.sleep(for:.milliseconds(100))
                    if player.currentTime().seconds > 0.15 { return server.label + " movie advanced" }
                  }
                  return server.label + " video stalled"
                } catch { return server.label + " " + stage + "=" + Problem.classify(error).rawValue }
              }
            }
            for await status in group { log.append(status) }
          }
          try? log.joined(separator:"\n").write(to:URL.documentsDirectory.appendingPathComponent("routes.txt"),atomically:true,encoding:.utf8)
        }
        var state = "unavailable"
        var candidates = [Stream]()
        var results = [String]()
        if let record, let ep = record.episodes.first {
          var sourceWork = record.work
          if sourceWork.originalName == nil {
            let extra = await MovieExtras().lookup(record.work)
            sourceWork.originalName = extra?.original
          }
          let work = sourceWork
          results.append("year=" + (work.displayYear ?? "unknown") + " original=" + String(work.originalName != nil))
          await withTaskGroup(of: (String,Stream?).self) { group in
            for server in ViewingServer.native {
              group.addTask {
                do {
                  let found = try await Resolver.resolve(ep,work:work,server:server,solo:true)
                  return (server.label,found)
                } catch {
                  return (server.label + "/" + Problem.classify(error).rawValue,nil)
                }
              }
            }
            for await (name,stream) in group {
              if let stream { candidates.append(stream) }
              results.append(name + (stream == nil ? "=unavailable" : "=resolved"))
              write(results.joined(separator:" "))
            }
          }
        }
        for stream in candidates {
          state = "stalled"
          let candidate = AVPlayer(playerItem: AVPlayerItem(asset: stream.asset()))
          candidate.isMuted = true
          candidate.play()
          state = "resolved"
          for _ in 0..<70 {
            try? await Task.sleep(for:.milliseconds(100))
            if candidate.currentTime().seconds > 0.15 { state = "advanced"; break }
          }
          candidate.pause()
          results.append(stream.serverLabel + ":" + state)
          write(results.joined(separator:" "))
        }
        write(results.isEmpty ? state : results.joined(separator:" "))
        p.pause()
      }
    }
    if route == "programme" {
      Task { @MainActor in
        let testMovie = Work(path: "/filmas/testas/", title: "Testas", runtime: 6)
        func report(_ message: String) {
          try? message.write(to: URL.documentsDirectory.appendingPathComponent("programme.txt"), atomically: true, encoding: .utf8)
        }
        let markup = """
        <video class="advert" src="https://fixtures.invalid/banner.mp4"></video>
        <script>setup({sources:[
          {file:"https://fixtures.invalid/a-2160p.mp4"},
          {file:"https://fixtures.invalid/b-1440p.mp4"},
          {file:"https://fixtures.invalid/c-1080p.mp4"},
          {file:"https://fixtures.invalid/d-720p.mp4"},
          {file:"https://fixtures.invalid/e-480p.mp4"}]});</script>
        """
        let sources = Media.sources(markup, from: CatalogRoute.home).streams
        guard sources.count == 5, let first = sources.first, await Resolver.ready(first) else {
          report("FAIL short test media unavailable")
          return
        }
        guard await Resolver.first([first], work: testMovie, excluding: []) == nil else {
          report("FAIL 12 second playable clip won")
          return
        }
        guard let chosen = await Resolver.first(sources, work: testMovie, excluding: []),
              chosen.url.lastPathComponent == "e-480p.mp4" else {
          report("FAIL did not choose fifth full-length candidate")
          return
        }
        let key = PlayKey(work: testMovie, episode: 0)
        theater.open(Ticket(key: key, episode: nil, source: chosen), library: library)
        for _ in 0..<120 {
          try? await Task.sleep(for: .milliseconds(50))
          guard let active = theater.active, active.playing, let current = active.player.currentItem,
            active.source?.url == chosen.url, current.duration.seconds >= 330,
            active.player.currentTime().seconds > 0.1 else { continue }
          report("PASS AVPlayer rejects 4 playable 12s clips, selects fifth full video, playback advanced, length " + String(Int(current.duration.seconds)) + "s")
          return
        }
        report("FAIL full-length video did not start")
      }
    }
    if let clip, ["player", "trailer", "paused", "cancel"].contains(route) {
      let key = PlayKey(work: movie, episode: 1)
      theater.open(
        Ticket(key: key, episode: nil, source: Stream(url: clip), trailer: route == "trailer"),
        library: library)
      if route == "cancel" { theater.cancel(key) }
      if route == "paused" {
        Task {
          for _ in 0..<18 {
            try? await Task.sleep(for: .milliseconds(100))
            if let active = theater.active, active.playing {
              try? await Task.sleep(for: .milliseconds(320))
              active.player.pause()
              break
            }
          }
        }
      }
    }
  }
}

struct SampleHome: View {
  @State private var path: [Work] =
    ["details", "light", "early", "warm", "picker", "quality"].contains(SceneInput.route)
    ? [SceneInput.movie] : (SceneInput.route == "loading" ? [SceneInput.waiting] : [])

  var body: some View {
    NavigationStack(path: $path) {
      sample.navigationDestination(for: Work.self) { work in Details(work: work) }
        .navigationDestination(for: Link.self) { link in PersonScreen(link: link) }
        .navigationDestination(for: Record.self) { ExtendedInfo(record: $0) }
        .navigationDestination(for: CategoryRoute.self) {
          CatalogGrid(kind: $0.kind, genre: $0.genre)
        }
    }
  }

  @ViewBuilder private var sample: some View {
    switch SceneInput.route {
    case "mkv", "avi":
      // Headless index/loader/player check: do not load Home (feed,
      // artwork, pool) in parallel — that work starved the main
      // actor and the cooperative pool on slow CI and the scene
      // never got past autoplay wait. Assertions unchanged.
      Color.black
    case "header":
      TrailerScreen(work:SceneInput.movie,record:nil,preview:SceneInput.clip.map { Stream(url:$0) })
    case "covers":
      CollectionsScreen(feed:Feed())
    case "catalog":
      CatalogGrid(kind: .shows, genre: SceneInput.drama)
    case "catalogDark":
      CatalogGrid(kind: .films, genre: SceneInput.drama)
    case "expanded":
      if let record = HTML.detail(
        SceneInput.fixture(SceneInput.movie.shareURL).0, work: SceneInput.movie,
        base: SceneInput.movie.shareURL)
      {
        ExtendedInfo(record: record)
      }
    default: Home()
    }
  }
}

struct SampleProfile: View {
  let intake: ImportCenter
  var body: some View {
    switch SceneInput.route {
    case "options": SettingsScreen()
    case "appearance": AppearanceSettings()
    case "preferences": PlayerSettings()
    case "behavior": BehaviorSettings()
    case "files", "import", "imported", "badfile": FilesScreen(intake: intake, active: true)
    default: Profile()
    }
  }
}

extension SceneInput {
  @MainActor static func checkOpen(_ theater: Theater, intake: ImportCenter, open: (URL) -> Void) async {
    func result(_ text: String) {
      try? text.write(to: URL.documentsDirectory.appendingPathComponent("external.txt"), atomically: true, encoding: .utf8)
    }
    guard let clip = Bundle.main.url(forResource: "feature", withExtension: "mp4") else { return }
    let input = URL.temporaryDirectory.appendingPathComponent("Atidarytas įrašas.mp4")
    try? FileManager.default.removeItem(at: input)
    do { try FileManager.default.copyItem(at: clip, to: input) } catch { result("FAIL fixture"); return }
    try? await Task.sleep(for: .milliseconds(300))
    open(input)
    Task { @MainActor in
      for _ in 0..<120 {
        try? await Task.sleep(for: .milliseconds(50))
        guard let job = theater.active, job.playing, job.player.currentTime().seconds > 0.1 else { continue }
        guard MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork != nil else { continue }
        let title = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String
        guard title == "Atidarytas įrašas", job.player.audiovisualBackgroundPlaybackPolicy == .continuesIfPossible,
          AVAudioSession.sharedInstance().category == .playback,
          job.source?.url.isFileURL == true, job.source?.url != input else {
            result("FAIL Open Now Playing title or background policy: " + (title ?? "nil"))
            return
        }
        guard let art = job.player.currentItem?.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork,
              art.image(at:CGSize(width:220,height:220)) != nil,
              let file = Transfers.shared.files.first(where: { $0.id == job.ticket.key.id }), let fileURL = file.url,
              let saved = await ImportCovers.shared.prepare(file.key.work,file:fileURL),
              FileManager.default.isReadableFile(atPath:saved.path) else { continue }
        let sidecar = URL.temporaryDirectory.appendingPathComponent("subtitle.srt")
        try? "1\n00:00:00,000 --> 00:01:00,000\nBandymas\n".write(to:sidecar,atomically:true,encoding:.utf8)
        job.loadCaption(Caption(name:"Test",url:sidecar))
        for _ in 0..<20 {
          try? await Task.sleep(for:.milliseconds(50))
          if job.caption == "Bandymas" { break }
        }
        guard job.caption == "Bandymas" else { result("FAIL SRT load or clock"); return }
        job.off(persist:false)
        guard job.caption.isEmpty && job.captionsOff else { result("FAIL caption off"); return }
        let remote = PlaybackSession.shared
        remote.handle(.pause, owner: job.id)
        remote.handle(.position(28), owner: job.id)
        for _ in 0..<30 {
          if !job.seeking { break }
          try? await Task.sleep(for: .milliseconds(40))
        }
        guard job.player.rate == 0, abs(job.player.currentTime().seconds - 28) < 0.6 else { result("FAIL Now Playing pause/seek"); return }
        remote.handle(.skip(-10), owner: job.id)
        for _ in 0..<30 {
          if !job.seeking { break }
          try? await Task.sleep(for: .milliseconds(40))
        }
        guard abs(job.player.currentTime().seconds - 18) < 0.6 else { result("FAIL Now Playing skip"); return }
        remote.handle(.play, owner: job.id)
        for _ in 0..<25 {
          try? await Task.sleep(for: .milliseconds(60))
          if job.playing && job.player.currentTime().seconds > 18.1 {
            result("PASS external Open from home, local AVPlayer, SRT on/off, saved cover, item and Now Playing artwork, title, background policy, pause, seek, skip and play")
            return
          }
        }
        result("FAIL Now Playing resume")
        return
      }
      result("FAIL external Open timed out " + (intake.notice ?? "no import"))
    }
  }
}
