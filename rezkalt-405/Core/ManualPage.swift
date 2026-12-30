import Foundation

// Used only for a deliberate tap after native playback fails. Never pass a
// provider's website to AVPlayer, or select a different provider implicitly.
enum ManualPage {
  static func url(_ server:ViewingServer,work:Work,episode:Int) -> URL? {
    let title = work.englishName ?? work.originalName ?? work.showName
    let season = work.seasonNumber ?? 1
    let number = work.series ? episode : 0
    switch server {
    case .auto, .sevenMovies, .cineLite: return nil
    case .huraWatch:
      if let listing = work.address(at:PushCatalog.home),
         let page = PushCatalog.watch(listing,series:work.series,season:season,episode:number) { return page }
      return PushCatalog.searchURL(title)
    case .movy:
      guard let url = SevenMovies.linkedID(work)?.link(.movy) else { return nil }
      return Movy.playURL(url,series:work.series,season:season,episode:number)
    case .lookMovie:
      let links = [work.listingURL].compactMap { $0 } + (work.otherListings ?? [])
      if let page = links.first(where: {
        LookMovie.valid($0) && $0.query == nil && $0.fragment == nil &&
        $0.path.hasPrefix("/shows/") == work.series
      }) { return page }
      return LookMovie.searchURL(title)
    case .filmuxCC, .filmux, .ziuri, .filmaiTO:
      let base = server == .filmuxCC ? Filmux.ccHosts[0] : server == .filmux ? Filmux.home : (server == .ziuri ? Filmux.ziuri : Filmux.filmaiTO)
      if let page = work.address(at:base), page.query == nil, page.fragment == nil,
         page.path.take(#"^/(\d+-[\p{L}\d_-]+\.html)$"#) != nil { return page }
      return Filmux.searchURL(work.lithuanianName ?? work.showName,at:base)
    }
  }
}
