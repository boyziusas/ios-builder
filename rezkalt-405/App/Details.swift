import SwiftUI

struct Details: View {
  let work: Work
  @Environment(Library.self) private var library
  @Environment(Transfers.self) private var transfers
  @State private var picked: Work?
  @State private var alternatives = [Work]()

  var body: some View {
    let recent = library.data.recent(for: work)?.key.work
    let current = picked ?? (work.series ? recent ?? work : work)
    let history = library.data.history.map { $0.key.work }
    let stored = library.data.saved + transfers.files.map { $0.key.work }
    let options = [work] + alternatives + history + stored
    let number = library.data.history.first { $0.key.work.id == current.id }?.key.episode
    DetailPage(work: current, posterKey:work.id, pinnedPoster: Images.shared.pinned(work.id) ?? work.poster, recent: number, choices: options) { season in
      picked = season
    }.id(current.id)
      .onAppear { if picked == nil { picked = current } }
      .task(id: work.id) {
        guard work.series else { return }
        alternatives = await Catalog.shared.knownSeasons(work)
        let matches = await Catalog.shared.seasons(work)
        if !Task.isCancelled { alternatives = matches }
      }
  }
}

private enum Intent { case play, download }

private struct DetailPage: View {
  let work: Work
  let posterKey:String
  let pinnedPoster: URL?
  let recent: Int?
  let choices: [Work]
  let changeSeason: (Work) -> Void
  @Environment(Library.self) private var library
  @Environment(Preferences.self) private var prefs
  @Environment(Theater.self) private var theater
  @Environment(Transfers.self) private var transfers
  @State private var info: Record?
  @State private var selected: Int
  @State private var problem: Problem?
  @State private var facts = Facts()
  @State private var prepared: (String, Stream, Date, ViewingServer)?
  @State private var preview: Stream?
  @State private var showTrailer = false
  @State private var extra: Extras?
  @State private var publication = Publication()
  @State private var identified:MovieNames?
  @State private var movie:FilmIndex.Detail?
  @State private var directory:PublishedFacts?
  private var verifiedID:String? { lookupID ?? movie?.imdb ?? ScreenMetadata.explicitID(work) }
  private var verified:PublishedFacts? { directory?.id == verifiedID ? directory : nil }
  @State private var metadata: ScreenMetadata?
  @State private var stagedDirect: Stream?
  private var runtime: Int? { facts.minutes ?? info?.minutes ?? current.runtime ?? publication.minutes }
  private var lookupID:String? {
    work.imdbKey ?? info?.imdbID ?? metadata?.imdb ?? extra?.imdb ?? identified?.artworkID
  }
  private var lookupKey:String {
    [work.id,lookupID,info?.original,extra?.original,identified?.en,info?.work.displayYear].compactMap { $0 }.joined(separator:"|")
  }
  private var displayed: Record? {
    var result = info ?? Record(work:work,synopsis:work.summary ?? "",cast:[],episodes:[])
    if let movie {
      result.cast = FilmIndex.merge(movie.cast,result.cast)
      if (result.directors ?? []).isEmpty { result.directors = movie.directors }
      result.imdbID = movie.imdb

    }
    result.work = current
    result.minutes = runtime
    result.synopsis = StoryText.best([result.synopsis,extra?.summary,current.summary,movie?.synopsis,metadata?.summary],lithuanian:prefs.language != "en")
    return result
  }
  @State private var probeGeneration = UUID()
  @State private var attempt = 0
  @State private var busy = true
  @State private var waiting: Intent?
  @State private var compact = false
  @State private var related = [Work]()
  @State private var downloadServer: ViewingServer?
  @State private var downloadOpen = false
  @State private var scan = WatchScan()
  private var otherServer:ViewingServer? {
    guard prefs.server != .auto else { return nil }
    return scan.available.first { $0 != prefs.server }
  }
  @State private var watchOpen = false
  @State private var directOpen = false
  @State private var stageDirect = false
  @State private var qualityOpen = false
  @State private var backToServers = false
  @State private var stagedServer: ViewingServer?
  @State private var playAfterDismiss = false
  @State private var sheetVoice: Int?
  @State private var sheetQuality: QualityVariant?
  @State private var probing = false
  @State private var probeProblem: Problem?
  @State private var probeRetry = 0

  init(work: Work, posterKey:String, pinnedPoster: URL?, recent: Int?, choices: [Work], changeSeason: @escaping (Work) -> Void) {
    self.work = work
    self.posterKey = posterKey
    self.pinnedPoster = pinnedPoster
    self.recent = recent
    self.choices = choices
    self.changeSeason = changeSeason
    let cached = work.series ? nil : Catalog.shared.peek(work)
    _info = State(initialValue: cached)
    _selected = State(initialValue: cached?.selection(requested: 0, recent: recent) ?? recent ?? 0)
  }

  private var current: Work {
    var value = info?.work ?? work
    // A provider match may use another slug. Preserve history, local files and in-flight tickets.
    if value.id != work.id {
      let match = value
      value = work
      value.listingURL = work.listingURL ?? match.listingURL
      value.otherListings = match.otherListings
      value.source = match.source ?? work.source
      value.originalName = match.originalName ?? work.originalName
      value.englishName = match.englishName ?? work.englishName
      value.russianName = match.russianName ?? work.russianName
      value.imdbKey = match.imdbKey ?? work.imdbKey
      value.tmdbKey = match.tmdbKey ?? work.tmdbKey
      value.runtime = match.runtime ?? work.runtime
      value.year = work.year ?? match.year
      value.score = match.score ?? work.score
      value.country = match.country ?? work.country
      value.poster = match.poster ?? work.poster
      value.genres = match.genres.isEmpty ? work.genres : match.genres
    }
    if let link = work.listingURL, CatalogRoute.live(link) { value.listingURL = link }
    var seen = Set<URL>()
    let others = (work.otherListings ?? []) + (value.otherListings ?? []) + [info?.work.listingURL].compactMap { $0 }
    let links = others.filter { $0 != value.listingURL && CatalogRoute.live($0) && seen.insert($0).inserted }
    value.otherListings = links.isEmpty ? nil : links
    value.release = metadata?.release ?? value.release ?? work.release
    let original = Images.shared.pinned(posterKey) ?? pinnedPoster ?? work.poster
    let additional = movie?.poster ?? metadata?.poster ?? info?.background
    value.poster = original ?? value.poster ?? additional
    value.originalName = value.originalName ?? info?.original ?? extra?.original
    if let identified, identified.series == nil || identified.series == value.series {
      if let english = identified.en ?? identified.names.first(where: { $0.range(of:#"[A-Za-z]"#,options:.regularExpression) != nil && MediaName.key($0) != MediaName.key(value.showName) }) {
        value.originalName = value.originalName ?? english
        value.englishName = value.englishName ?? english
      }
      if let russian = identified.ru { value.russianName = value.russianName ?? russian }
      if let date = identified.year, !value.series, value.displayYear == nil {
        value.year = date
      }
    }
    value.lithuanianName = work.lithuanianName ?? movie?.lt ?? identified?.lt
    value.englishName = movie?.en ?? value.englishName ?? work.englishName
    value.russianName = movie?.ru ?? value.russianName ?? work.russianName
    value.imdbKey = movie?.imdb ?? lookupID ?? value.imdbKey
    value.tmdbKey = work.tmdbKey ?? value.tmdbKey ?? identified?.databaseID ?? movie?.number
    let localAge = Publication.preferred([publication.age, identified?.facts?.age])
    let actualAge = Publication.preferred([verified?.imdb?.age, movie?.age, metadata?.age])
    value.age = Publication.preferred([actualAge, localAge, value.age, verified?.kino?.age])
    value.runtime = value.runtime ?? identified?.facts?.minutes ?? movie?.minutes ?? metadata?.runtime
    let imdb = verified?.imdb ?? movie
    let publishedScore = imdb?.score ?? movie?.score ?? metadata?.score
    value.score = FilmIndex.rating(publishedScore ?? value.score ?? work.score)
    value.votes = imdb?.votes ?? movie?.votes
    value.kinoScore = verified?.kino?.score ?? value.kinoScore ?? work.kinoScore
    if value.score == nil && value.runtime == nil { value.runtime = work.runtime }
    if value.genres.isEmpty { value.genres = movie?.genres ?? work.genres }
    value.country = value.country ?? movie?.country ?? metadata?.country ?? work.country
    if value.genres.isEmpty, let genre = metadata?.genre, let link = Cinemeta.category(genre) { value.genres = [link] }
    value.genres = Link.distinctGenres(value.genres)
    return value
  }
  private var episode: Episode? {
    if let info, let chosen = info.episodes.first(where:{ $0.number == selected }),
       !work.series || selected > 0 {
      // A verified episode number is sufficient to query the other providers.
      // Metadata records contain no trusted playback addresses.
      return info.hasRoutes ? chosen : Episode(number:selected,pages:[],origin:current.listingURL)
    }
    if !work.series {
      return Episode(number:0,pages:[],origin:current.listingURL)
    }
    return nil
  }
  private var key: PlayKey { PlayKey(work: current, episode: selected) }
  private var local: Stream? {
    transfers.files.first { $0.id == key.id }?.url.map { Stream(url: $0) }
  }
  private var source: Stream? {
    guard let prepared, prepared.0 == key.id, Date().timeIntervalSince(prepared.2) < 60 else {
      return nil
    }
    guard prefs.server == prepared.3, prefs.server == .auto || prepared.1.serverLabel == prefs.server.label else { return nil }
    return prepared.1
  }
  private var probeKey: ProbeKey {
    ProbeKey(workID:work.id,episode:episode?.number,server:prefs.server,
             local:local?.url,retry:qualityOpen ? probeRetry : -1)
  }
  private var seasons: [Work] {
    if info?.imdbID != nil, let valid = info?.seasons, !valid.isEmpty { return current.seasonOptions(valid) }
    return current.seasonOptions(choices + (info?.seasons ?? []))
  }

  var body: some View {
    ScrollView(.vertical, showsIndicators: true) { detailContent }
    .ignoresSafeArea(edges: .top)
    .onScrollGeometryChange(for: Bool.self) { geometry in
      geometry.contentOffset.y > min(geometry.containerSize.width * 1.10, 510)
    } action: { _, collapsed in
      compact = collapsed
    }
    .navigationBarTitleDisplayMode(.inline)
    .navigationTitle(compact ? current.primaryName(original: prefs.originalTitles) : "")
    .toolbarColorScheme(compact ? nil : .dark, for: .navigationBar)
    .toolbarBackground(compact ? .visible : .hidden, for: .navigationBar)
    .toolbar { ToolbarItem(placement: .topBarTrailing) { TitleShare(current: current) } }
    .fullScreenCover(isPresented: $showTrailer) {
      TrailerScreen(work: current, record: info, preview: preview)
    }
    .task(id:work.id) {
      guard !work.path.hasPrefix("local/") else { return }
      let match = await TitleLookup.shared.names(work.originalName ?? work.showName, year: work.displayYear)
      if !Task.isCancelled, match.matches(work),
         work.imdbKey == nil || match.artworkID == nil || work.imdbKey == match.artworkID,
         work.tmdbKey == nil || match.databaseID == nil || work.tmdbKey == match.databaseID {
        identified = match
      }
    }
    .task(id: lookupID ?? work.id) {
      guard !work.path.hasPrefix("local/") else { return }
      let seed = current
      if let found = await TitleDirectory.shared.entry(seed), !Task.isCancelled { metadata = found }
    }
    .task(id:verifiedID) {
      guard !work.path.hasPrefix("local/") else { return }
      directory = PublishedFacts.item(verifiedID,series:work.series)
    }
    .task(id:lookupKey) {
      guard !work.path.hasPrefix("local/") else { return }
      let seed = current
      if let hit = await FilmIndex.resolve(seed,known:lookupID), !Task.isCancelled {
        movie = hit
        let people = await CastDirectory.resolve(hit.cast)
        guard !Task.isCancelled else { return }
        var enhanced = hit
        enhanced.cast = people
        movie = enhanced
        if hit.number == nil, identified?.databaseID == nil, let title = hit.en {
          let names = await TitleLookup.shared.names(title,year:seed.displayYear)
          if !Task.isCancelled, names.series == seed.series, names.artworkID == hit.imdb { identified = names }
        }
      }
    }
    .task(id: MovieExtras.key(current)) {
      let seed = current
      let cache = Publication.saved(seed)
      publication.age = publication.age ?? cache.age
      publication.minutes = publication.minutes ?? cache.minutes
      let value = await PublicationIndex.shared.lookup(seed)
      if !Task.isCancelled {
        publication.age = value.age ?? publication.age
        publication.minutes = value.minutes ?? publication.minutes
      }
    }
    .task(id: MovieExtras.key(current)) {
      let result = await MovieExtras.shared.lookup(current)
      if !Task.isCancelled, let result { extra = result }
    }
    .task(id: info?.work.id) {
      guard let info else { return }
      await TrailerCache.shared.prefetch(info.work, known: info.youtubeIDs ?? [], imdb: info.imdbID)
    }
    .task(id: work.id) {
      if let cached = await Catalog.shared.snapshot(path: "/", term: ""), !Task.isCancelled {
        related = current.related(in: cached.items)
      }
    }
    .task(id: attempt) { await load() }
    .task(id: probeKey) {
      // Warm the prepared player as soon as the episode is known so
      // Watch starts instantly; the picker still opens on tap.
      guard local != nil || qualityOpen || episode != nil else { return }
      await probe()
    }
    .task(id: info?.trailer) {
      preview = nil
      guard let url = info?.trailer else { return }
      let candidate = Stream(url: url, referer: work.shareURL)
      if await Resolver.ready(candidate), !Task.isCancelled { preview = candidate }
    }
    .onDisappear {
      scan.cancel()
      ReadyVideo.shared.discard(key)
      waiting = nil
      probeGeneration = UUID()
      probing = false
    }
    .onChange(of: theater.active?.id) { old, value in
      guard old != nil, value == nil else { return }
      if let latest = library.data.history.first, latest.key.work.id == work.id,
        info?.episodes.contains(where: { $0.number == latest.key.episode }) == true
      {
        selected = latest.key.episode
      }
    }
  }

  @ViewBuilder private var detailContent: some View {
      VStack(spacing: 0) {
        DetailHeader(work:current,posterKey:posterKey) {
          if current.series {
            EpisodeStrip(
              work: current, seasons: seasons, episodes: info?.episodes ?? [],
              selected: selected, chooseSeason: switchSeason, chooseEpisode: switchEpisode,
              reload: { attempt += 1 })
          }
          PlaybackActions(
            key: key, starting: waiting == .play,
            downloading: waiting == .download, watch: {
              if waiting == .play || theater.preparing(key) {
                waiting = nil
                theater.cancel(key)
              } else if local != nil {
                request(.play)
              } else {
                watchOpen = true
              }
            },
            download: { _ in
              if waiting == .download {
                waiting = nil
                downloadServer = nil
              } else if episode != nil || local != nil {
                downloadOpen = true
              } else {
                waiting = .download
                if !busy { attempt += 1 }
              }
            }, trailer: {
              waiting = nil
              theater.cancel(key)
              showTrailer = true
            })
            .sheet(isPresented:$watchOpen,onDismiss:presentSelection) {
              WatchServers(current:prefs.server,work:current,posterKey:posterKey,scan:scan,choose:{ next in
                stagedServer = next
                watchOpen = false
              },direct:{
                stageDirect = true
                watchOpen = false
              })
              .task(id:episode?.number) {
                guard let episode, watchOpen, local == nil else { return }
                scan.start(episode,work:current,preferred:prefs.server)
              }
            }
            .sheet(isPresented:$directOpen,onDismiss:playDirect) {
              DirectMediaSheet { stream in stagedDirect = stream }
            }
            .sheet(isPresented:$downloadOpen) {
              DownloadPicker(
                work: current, episode: episode, prepared: source,
                posterKey: posterKey, scan: scan,
                confirm: { plan, stream in
                  downloadOpen = false
                  transfers.start(key, episode: episode, source: stream,
                                  server: plan.server, plan: plan)
                })
              .task(id:episode?.number) {
                guard let episode, downloadOpen, local == nil else { return }
                scan.start(episode,work:current,preferred:prefs.server)
              }
            }
        }
        .sheet(isPresented:$qualityOpen,onDismiss:finishQuality) {
          WatchQuality(
            alternative:otherServer?.label, facts:facts, server:source?.serverLabel ?? prefs.server.label,
            automatic:prefs.server == .auto, season:current.series ? (current.seasonNumber ?? 1) : nil, number:selected,
            ready:prepared?.0 == key.id && prepared?.3 == prefs.server && !probing, issue:probeProblem ?? (!busy && episode == nil ? (problem ?? .unavailable) : nil),
            voice:$sheetVoice, work:current, posterKey:posterKey, back:{
              backToServers = true
              qualityOpen = false
            }, retry:{
              scan.cancel()
              if episode == nil { attempt += 1 }
              probing = true
              probeProblem = nil
              probeRetry += 1
            }, tryAll:{
              selectServer(otherServer ?? .auto)
              if episode == nil { attempt += 1 }
              probing = true
              probeRetry += 1
            }, choose:{ option in
              sheetQuality = option
              playAfterDismiss = true
              qualityOpen = false
            })
        }
        VStack(alignment: .leading, spacing: 11) {
          MovieFacts(work: current, minutes: runtime, loading: busy)
          status
          if let record = displayed, !record.synopsis.isEmpty {
            Synopsis(text:record.synopsis,record:record)
          }
          if current.series {
            EpisodeSchedule(work:current, selected:selected, available:info?.episodes ?? [], choose:switchEpisode)
          }
          FranchiseList(work: current)
          if !related.isEmpty {
            Recommendations(items: related, title: t("Taip pat žiūrėkite", "Watch also"))
              .frame(minHeight: 230)
          }
          DetailText(
            record: displayed ?? Record(
              work: current, synopsis: extra?.summary ?? current.summary ?? "",
              cast: [], episodes: []),
            facts: facts, directory: verified)
        }.padding(.horizontal, 16).padding(.top, 12).frame(maxWidth: 760)
      }.padding(.bottom, 24)
  }

  @ViewBuilder private var status: some View {
    if let failure = theater.failure, failure.ticket.key.id == key.id {
      Retry(issue: failure.reason) {
        theater.cancel(key)
        if failure.ticket.trailer || local != nil {
          theater.open(failure.ticket, library: library)
        } else {
          prepared = nil
          ReadyVideo.shared.discard(key)
          request(.play,force:true)
        }
      }
    } else if let problem, !busy && episode == nil && local == nil {
      Retry(issue: problem) { attempt += 1 }
    }
  }

  private func presentSelection() {
    if stageDirect {
      scan.cancel()
      stageDirect = false
      stagedServer = nil
      directOpen = true
      return
    }
    guard let choice = stagedServer else { scan.cancel(); return }
    stagedServer = nil
    if theater.failure?.ticket.key.id == key.id { theater.cancel(key) }
    selectServer(choice)
    sheetVoice = nil
    sheetQuality = nil
    probing = true
    probeProblem = nil
    probeRetry += 1
    qualityOpen = true
  }

  private func playDirect() {
    guard let stream = stagedDirect else { return }
    stagedDirect = nil
    theater.open(Ticket(key:key,episode:nil,source:stream,direct:true),library:library,force:true)
  }

  private func finishQuality() {
    probeGeneration = UUID()
    probing = false
    if backToServers {
      backToServers = false
      watchOpen = true
    } else {
      scan.cancel()
      if playAfterDismiss {
        playAfterDismiss = false
        request(.play,force:true)
      }
    }
  }

  private func selectServer(_ choice: ViewingServer) {
    guard prefs.server != choice else { return }
    if waiting == .play { waiting = nil }
    if theater.preparing(key) { theater.cancel(key) }
    prepared = nil
    ReadyVideo.shared.discard(key)
    sheetQuality = nil
    sheetVoice = nil
    probeProblem = nil
    facts = Facts()
    prefs.server = choice
  }

  private func switchSeason(_ next: Work) {
    guard next.id != work.id else { return }
    scan.cancel()
    ReadyVideo.shared.discard(key)
    theater.cancel(key)
    waiting = nil
    changeSeason(next)
  }

  private func switchEpisode(_ number: Int) {
    guard selected != number else { return }
    scan.cancel()
    ReadyVideo.shared.discard(key)
    theater.cancel(key)
    waiting = nil
    prepared = nil
    facts = Facts()
    sheetVoice = nil
    sheetQuality = nil
    probeProblem = nil
    selected = number
  }

  private func request(_ action: Intent, force: Bool = false) {
    if waiting == action && !force {
      waiting = nil
      return
    }
    if action == .play && theater.preparing(key) && !force {
      theater.cancel(key)
      return
    }
    if action == .play, let failure = theater.failure, failure.ticket.key.id == key.id,
      !failure.ticket.trailer, local == nil
    {
      theater.cancel(key)
      if prepared?.3 != prefs.server { prepared = nil }
    }
    if episode != nil || local != nil {
      waiting = nil
      perform(action, force: force)
    } else {
      waiting = action
      if !busy { attempt += 1 }
    }
  }

  private func perform(_ action: Intent, force: Bool = false) {
    guard !current.series || selected > 0 else { return }
    switch action {
    case .play:
      let voice = sheetVoice.flatMap { facts.voices.indices.contains($0) ? $0 : nil }
      theater.open(
        Ticket(
          key: key, episode: episode, source: local ?? source,
          server: local == nil ? prefs.server : nil, voice: voice, quality: sheetQuality),
        library: library, force: force)
    case .download:
      downloadServer = nil
      downloadOpen = true
    }
  }

  private func apply(_ value: Record) {
    let number = value.selection(requested: selected, recent: recent)
    if number != selected {
      prepared = nil
      facts = Facts()
    }
    selected = number
    info = value
    problem = episode != nil ? nil : .stream
    if let waiting, episode != nil || local != nil {
      self.waiting = nil
      perform(waiting)
    }
  }

  private func load() async {
    problem = nil
    busy = true
    defer {
      if !Task.isCancelled {
        busy = false
        waiting = nil
      }
    }
    if info == nil, attempt == 0, let cached = await Catalog.shared.stored(work), !Task.isCancelled
    {
      if cached.episodes.isEmpty { info = cached } else { apply(cached) }
    }
    do {
      let next = try await Catalog.shared.details(work, force: attempt > 0)
      try Task.checkCancellation()
      apply(next)
      if next.episodes.isEmpty && current.series { problem = .stream }
    } catch {
      if !Task.isCancelled {
        if info == nil && !work.series {
          apply(Record(work:work,synopsis:work.summary ?? "",cast:[],episodes:[]))
          return
        }
        if let waiting, episode != nil {
          self.waiting = nil
          perform(waiting)
        } else {
          problem = Problem.classify(error)
        }
      }
    }
  }

  private func merged(_ loaded: Facts) -> Facts {
    var result = loaded
    if result.quality == nil { result.quality = facts.quality }
    if result.voices.isEmpty { result.voices = facts.voices }
    if result.captions.isEmpty { result.captions = facts.captions }
    if result.variants.isEmpty { result.variants = facts.variants }
    return result
  }

  private func probe() async {
    guard !Task.isCancelled else { return }
    let generation = UUID()
    probeGeneration = generation
    defer { if generation == probeGeneration { probing = false } }
    probing = true
    probeProblem = nil
    let id = key.id
    if let local {
      if theater.active == nil && !theater.preparing(key) { ReadyVideo.shared.prepare(local, for: key) }
      let loaded = await Facts.read(local)
      if id == key.id && generation == probeGeneration && !Task.isCancelled {
        facts = merged(loaded)
        probing = false
      }
      return
    }
    guard let episode else {
      probing = false
      return
    }
    guard !Task.isCancelled, theater.active == nil else {
      probeProblem = .unavailable
      return
    }
    let requested = prefs.server
    prepared = nil
    facts = Facts()
    do {
      let initial = current
      let cutoff = Date().addingTimeInterval(22)
      let stream: Stream
      do {
        stream = try await scan.result(episode,work:initial,server:requested)
      } catch {
        try Task.checkCancellation()
        guard ![Problem.verification,.blocked,.offline].contains(Problem.classify(error)),
              generation == probeGeneration, requested == prefs.server,
              let updated = self.episode, updated.number == episode.number,
              updated != episode || initial.routeKey != current.routeKey else { throw error }
        let left = cutoff.timeIntervalSinceNow
        guard left > 4 else { throw error }
        let revised = current
        stream = try await Deadline.run(left) { try await Sources.shared.get(updated,work:revised,server:requested) }
      }
      guard id == key.id, requested == prefs.server, !Task.isCancelled,
        probeGeneration == generation, self.episode?.number == episode.number
      else { return }
      scan.cancel()
      prepared = (id, stream, Date(), requested)
      probing = false
      if theater.active == nil && !theater.preparing(key) { ReadyVideo.shared.prepare(stream, for: key) }
      if qualityOpen, prefs.quality != QualityPolicy.ask {
        playAfterDismiss = true
        qualityOpen = false
        return
      }
      let loaded = await Deadline.value(4) { await Facts.read(stream) }
      if id == key.id && generation == probeGeneration && !Task.isCancelled {
        facts = loaded ?? Facts()
        probing = false
      }
    } catch {
      guard id == key.id, generation == probeGeneration, !Task.isCancelled else { return }
      let issue = Problem.classify(error)
      // A manually chosen server that has no match must not dead-end the
      // user when the scan already found the title on another server.
      if requested != .auto, [.missing,.stream,.page].contains(issue),
         let fallback = scan.available.first(where: { $0 != requested }) {
        probing = true
        selectServer(fallback)
        return
      }
      probing = false
      probeProblem = issue
    }
  }
}

struct EpisodeStrip: View {
  let work: Work
  let seasons: [Work]
  let episodes: [Episode]
  let selected: Int
  let chooseSeason: (Work) -> Void
  let chooseEpisode: (Int) -> Void
  var reload: () -> Void = {}
  @State private var seasonOpen = false
  @State private var episodeOpen = false

  private func seasonLabel(_ item: Work) -> String {
    if let number = item.seasonNumber { return t("Sezonas ", "Season ") + String(number) }
    let index = seasons.firstIndex(where: { $0.id == item.id }) ?? 0
    return t("Sezonas ", "Season ") + String(index + 1)
  }
  private var seasonTitle: String {
    if let current = seasons.first(where: { $0.id == work.id }) { return seasonLabel(current) }
    if work.seasonNumber != nil { return seasonLabel(work) }
    if let known = seasons.first(where: { $0.seasonNumber != nil }) { return seasonLabel(known) }
    return t("Sezonas 1", "Season 1")
  }
  private func pill(_ title: String) -> some View {
    HStack(spacing: 6) {
      Text(title).lineLimit(1).minimumScaleFactor(0.75)
      Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold))
    }.font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 50)
      .glassEffect(.regular, in: .capsule)
      .contentShape(Capsule())
  }
  @ViewBuilder private func selector<Row: View>(
    title: String, @ViewBuilder rows: () -> Row
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title).font(.headline).padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 8)
      ScrollView(.vertical) {
        VStack(spacing: 0) { rows() }.padding(.horizontal, 8).padding(.bottom, 10)
      }.scrollBounceBehavior(.basedOnSize)
    }
    .frame(width: 280)
    .frame(maxHeight: 340)
    .glassEffect(.regular, in: .rect(cornerRadius: 24))
    .presentationCompactAdaptation(.popover)
  }
  private func row(_ title: String, checked: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: "checkmark").font(.body.weight(.semibold))
          .opacity(checked ? 1 : 0).frame(width: 20)
        Text(title).lineLimit(1)
        Spacer(minLength: 0)
      }.padding(.horizontal, 10).frame(minHeight: 48).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityAddTraits(checked ? .isSelected : [])
  }
  var body: some View {
    HStack(spacing: 8) {
      Button { seasonOpen = true } label: { pill(seasonTitle) }
        .popover(isPresented: $seasonOpen) {
          selector(title: t("Sezonai", "Seasons")) {
            if seasons.isEmpty {
              row(t("Kraunama…", "Loading…"), checked: false) {
                seasonOpen = false
                reload()
              }
            } else {
              ForEach(seasons) { item in
                row(seasonLabel(item), checked: item.id == work.id) {
                  seasonOpen = false
                  chooseSeason(item)
                }
              }
            }
          }
        }
      Button {
        if episodes.isEmpty { reload() }
        episodeOpen = true
      } label: {
        pill(t("Serija ", "Episode ") + String(max(selected, 1)))
      }
      .popover(isPresented: $episodeOpen) {
        selector(title: t("Serijos", "Episodes")) {
          if episodes.isEmpty {
            row(t("Kraunama…", "Loading…"), checked: false) {
              episodeOpen = false
              reload()
            }
          } else {
            ForEach(episodes) { ep in
              row(t("Serija ", "Episode ") + String(ep.number), checked: selected == ep.number) {
                episodeOpen = false
                chooseEpisode(ep.number)
              }
            }
          }
        }
      }
    }.buttonStyle(.plain)
  }
}
