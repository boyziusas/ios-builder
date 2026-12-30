import Foundation

extension Resolver {
  static func look(_ episode:Episode, work:Work, excluding:Set<URL>) async throws -> Stream {
    try await Deadline.firstValid(LookMovie.hosts) { home -> Stream in
      let known = ([work.listingURL].compactMap{$0} + (work.otherListings ?? [])).first {
        LookMovie.origin($0) == home && LookMovie.valid($0)
      }
      let detail:URL
      if let known { detail = known }
      else {
        detail = try await work.findListing { try await LookMovie.search($0,at:home) }
      }
      guard LookMovie.valid(detail), detail.path.hasPrefix("/shows/") == work.series else { throw Problem.missing }
      let (html,final) = try await Net.text(detail,ref:home,seconds:12)
      guard LookMovie.valid(final), PublishedRoutes.sameTarget(detail,final), !ProviderPage.challenge(html) else { throw Problem.page }
      let label = ViewingServer.lookMovie.label
      var steps = [String]()
      let season = work.seasonNumber ?? 1
      let declared = work.series
        ? PublishedRoutes.sources(PublishedRoutes.entries(html),at:final,season:season,episode:episode.number,requireSeason:true)
        : Media.sources(html,from:final)
      if work.series {
        guard LookMovie.episodeNumbers(html,season:season).contains(episode.number) else { throw Problem.missing }
        steps = ["[data-season='\(season)'][data-episode='\(episode.number)'],[data-season='\(season)'] [data-episode='\(episode.number)']"]
      }
      try Task.checkCancellation()
      let controls = steps
      let frames = Array(declared.frames.prefix(3))
      var result = try await Deadline.firstValid([final] + frames) { address -> Stream in
        if address == final {
          if var candidate = await first(declared.streams,work:work,excluding:excluding) {
            candidate.server = label
            return candidate
          }
          return try await WebProbe().read(final,ref:home,work:work,excluding:excluding,clicks:controls,server:label)
        }
        // Some players publish normal video sources in a separate frame.
        return try await follow(address,ref:final,depth:1,work:work,excluding:excluding,server:label)
      }
      result.captions = Caption.merged(result.captions,declared.captions)
      return result
    }
  }

  static func interactive(_ server:ViewingServer, _ episode:Episode, work:Work, excluding:Set<URL>) async throws -> Stream {
    let movy = server == .movy
    if !movy {
      let known = work.address(at:PushCatalog.home).flatMap { PushCatalog.valid($0) ? $0 : nil }
      let page:URL
      if let known { page = known }
      else {
        page = try await work.findListing { try await Hura.search($0) }
      }
      guard let target = PushCatalog.watch(page,series:work.series,season:work.seasonNumber ?? 1,episode:episode.number)
      else { throw Problem.missing }
      return try await playbackPage(target,episode:episode,ref:PushCatalog.home,work:work,excluding:excluding,server:server)
    }
    let home = Movy.home
    let links = [work.listingURL].compactMap{$0} + (work.otherListings ?? [])
    let known = links.first { Movy.valid($0) && $0.path.hasPrefix("/tv/") == work.series }
    let identity = SevenMovies.linkedID(work)
    let url:URL
    if let known { url = known }
    else if let other = identity?.link(server) { url = other }
    else {
      url = try await work.findListing { try await Movy.search($0) }
    }
    try Task.checkCancellation()
    let season = work.seasonNumber ?? 1
    guard let link = Movy.playURL(url,series:work.series,season:season,episode:episode.number) else { throw Problem.missing }
    return try await playbackPage(link,episode:episode,ref:home,work:work,excluding:excluding,server:server)
  }
}

extension Resolver {
  // A page is an identifier, never an AVPlayer item. Accept only published
  // media for the selected title and episode that passes the native probe.
  static func published(_ server: ViewingServer, _ episode: Episode, work: Work, excluding: Set<URL>) async throws -> Stream {
    let identity = try await SevenMovies.destination(PlayKey(work:work,episode:episode.number))
    if server == .sevenMovies {
      guard let page = ScreenIdentity(identity.number,series:work.series)?.link(.sevenMovies) else { throw Problem.missing }
      let (html,final) = try await Net.text(page,ref:SevenMovies.home,seconds:7)
      guard PublishedRoutes.sameTarget(page,final), !ProviderPage.challenge(html) else { throw Problem.blocked }
      guard Filmux.compatible(work,page:html) else { throw Problem.missing }
      let files = SevenMovies.published(html,listing:final,route:identity,work:work)
      // A frame must actually be published on this listing and identify
      // the same work and episode. Never hand a player webpage to AVPlayer.
      let frames = Media.sources(html,from:final).frames.filter {
        $0.host == identity.url.host && $0.path == identity.url.path && $0.port == nil
      }
      return try await Deadline.firstValid([final] + Array(frames.prefix(2))) { address -> Stream in
        if address != final {
          return try await follow(address,ref:final,depth:1,work:work,excluding:excluding,server:server.label)
        }
        guard var item = await first(files,work:work,excluding:excluding) else { throw Problem.stream }
        item.server = server.label
        return item
      }
    }
    guard server == .cineLite, let page = identity.address(for:.cineLite),
          let site = URL(string:"https://cinelite.st/") else { throw Problem.missing }
    return try await playbackPage(page,episode:episode,ref:site,work:work,excluding:excluding,server:server)
  }

  private static func playbackPage(_ page:URL,episode:Episode,ref site:URL,work:Work,excluding:Set<URL>,server:ViewingServer) async throws -> Stream {
    let (html, final) = try await Net.text(page,ref:site,seconds:7)
    guard PublishedRoutes.sameTarget(page,final),
          !ProviderPage.challenge(html) else { throw Problem.blocked }
    let rows = work.series ? PublishedRoutes.entries(html) : []
    let containsVariants = rows.contains { !$0.markup.isEmpty || PublishedRoutes.link($0,at:final) != nil }
    let media = containsVariants
      ? PublishedRoutes.sources(rows,at:final,season:work.seasonNumber ?? 1,episode:episode.number)
      : Media.sources(html,from:final)
    #if os(macOS)
    if let label = Net.testServer {
      print("CHECK \(label) declared=\(media.streams.count) tracks=\(media.captions.count) frames=\(media.frames.count)")
    }
    #endif
    let frames = media.frames.filter { $0 != final && $0 != site && !excluding.contains($0) }
    // A selector with bare episode numbers need not contain the player. On a
    // canonical episode-specific URL allow its video when that number is listed.
    let sameEpisode = PublishedRoutes.matches(rows,season:work.seasonNumber ?? 1,episode:episode.number)
    if work.series && !rows.isEmpty && sameEpisode.isEmpty { throw Problem.missing }
    let options = Array(frames.prefix(5)) + [final]
    var video = try await Deadline.firstValid(options) { address -> Stream in
      if address != final {
        return try await follow(address,ref:final,depth:1,work:work,excluding:excluding,server:server.label)
      }
      if var item = await first(media.streams,work:work,excluding:excluding) {
        item.server = server.label
        return item
      }
      try Task.checkCancellation()
      guard !containsVariants else { throw Problem.stream }
      return try await WebProbe().read(final,ref:site,work:work,excluding:excluding,server:server.label)
    }
    video.captions = Caption.merged(video.captions,media.captions)
    return video
  }
}
