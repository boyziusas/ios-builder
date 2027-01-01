import ImageIO
import SwiftUI

private final class ImageMemory: @unchecked Sendable {
  let cache = NSCache<NSString, UIImage>()
  let pins = NSCache<NSString,NSURL>()
  init() {
    cache.totalCostLimit = 108 * 1024 * 1024
    pins.countLimit = 1800
  }
}

actor Images {
  static let shared = Images()
  nonisolated static let diskDirectory = URL.cachesDirectory.appendingPathComponent("Images124")
  private nonisolated let memory = ImageMemory()
  private var active = [String: Task<UIImage?, Never>]()
  private var networkActive = Set<String>()
  private let session: URLSession

  init() {
    let config = URLSessionConfiguration.default
    config.urlCache = URLCache(
      memoryCapacity: 12_000_000, diskCapacity: 250_000_000,
      directory: Self.diskDirectory)
    config.requestCachePolicy = .returnCacheDataElseLoad
    config.timeoutIntervalForRequest = 5
    config.timeoutIntervalForResource = 8
    config.httpMaximumConnectionsPerHost = 6
    config.allowsCellularAccess = true
    session = URLSession(configuration: config)
  }

  nonisolated func clearMemory() {
    memory.cache.removeAllObjects()
    memory.pins.removeAllObjects()
  }

  func clearCache() {
    for task in active.values { task.cancel() }
    active.removeAll()
    networkActive.removeAll()
    memory.cache.removeAllObjects()
    memory.pins.removeAllObjects()
    session.configuration.urlCache?.removeAllCachedResponses()
    try? FileManager.default.removeItem(at: Self.diskDirectory)
    Task { _ = await BrowsePictures.shared.clear() }
  }

  nonisolated func cached(_ url: URL, hero: Bool) -> UIImage? {
    let id = (url.absoluteString + (hero ? "#2048" : "#780")) as NSString
    return memory.cache.object(forKey: id)
  }

  // Share one selected poster between a card and Now Playing. Keep its
  // original address so a full-sized request never reuses a thumbnail.
  nonisolated func pinned(_ id:String) -> URL? {
    guard let value = memory.pins.object(forKey:id as NSString) else { return nil }
    return value as URL
  }

  nonisolated func preview(_ id:String,large:Bool) -> UIImage? {
    guard let address = pinned(id) else { return nil }
    return cached(address,hero:large) ?? cached(address,hero:!large)
  }

  func poster(for work:Work, large:Bool, identity:String? = nil) async -> UIImage? {
    guard !work.path.hasPrefix("local/") else { return nil }
    let key = identity ?? work.id
    if let url = pinned(key) {
      // If the original is temporarily unavailable, keep the same cached print.
      return await image(url,hero:large) ?? preview(key,large:large)
    }
    // Matching cached artwork from a previous launch paints instantly and
    // keeps the same print the tile showed before (ChatGPT 409).
    if !large {
      let restored = await BrowsePictures.shared.address(key)
      for case let url? in [restored, work.poster.map(HTML.upgraded), PosterPolicy.fallback(work)] {
        if let saved = await BrowsePictures.shared.load(key + "|" + url.absoluteString,banner:false),
           let cg = saved.cgImage, !Task.isCancelled {
          memory.pins.setObject(url as NSURL,forKey:key as NSString)
          memory.cache.setObject(saved,forKey:(url.absoluteString+"#780") as NSString,
                                 cost:cg.bytesPerRow * cg.height)
          return saved
        }
      }
    }
    let first = work.poster.map(HTML.upgraded)
    var candidates = [first, work.poster, PosterPolicy.fallback(work).map(HTML.upgraded), PosterPolicy.fallback(work)].compactMap { $0 }
    var seen = Set<URL>()
    var best: (url:URL, art:UIImage, score:Int)?
    for pass in 0...2 {
      for url in candidates where seen.insert(url).inserted {
        guard !Task.isCancelled else { return nil }
        guard let art = await image(url,hero:large), let cg = art.cgImage else { continue }
        let score = PosterPolicy.score(width:cg.width,height:cg.height)
        if score > (best?.score ?? -1) { best = (url,art,score) }
        if score >= (large ? 900 : 450) { break }
      }
      if (best?.score ?? 0) >= (large ? 900 : 450) || pass == 2 { break }
      if pass == 0 {
        let match = try? await Deadline.run(best == nil ? 2.5 : 0.7) { await TitleDirectory.shared.entry(work) }
        let imdbID = match?.imdb ?? ScreenMetadata.explicitID(work)
        let extra = imdbID.flatMap { URL(string: "https://images.metahub.space/poster/large/\($0)/img") }
        let medium = imdbID.flatMap { URL(string: "https://images.metahub.space/poster/medium/\($0)/img") }
        candidates = [match?.poster.map(HTML.upgraded), match?.poster, extra, medium].compactMap { $0 }
      } else if best == nil {
        let query = work.englishName ?? work.originalName ?? work.showName
        let hits = (try? await Deadline.run(2.5) { await FilmIndex.search(query) }) ?? []
        let match = TitleDirectory.match(work, in: hits)
        let imdbPoster = match?.imdbKey.flatMap { URL(string: "https://images.metahub.space/poster/medium/\($0)/img") }
        candidates = [match?.poster.map(HTML.upgraded), match?.poster, imdbPoster].compactMap { $0 }
      }
    }
    guard !Task.isCancelled, let best else { return nil }
    if let installed = pinned(key), installed != best.url,
       let cachedInstalled = await image(installed,hero:large) ?? preview(key,large:large) {
      return cachedInstalled
    }
    memory.pins.setObject(best.url as NSURL, forKey:key as NSString)
    if !large {
      let art = best.art, address = best.url
      Task(priority:.utility) {
        await BrowsePictures.shared.save(art,id:key+"|"+address.absoluteString,banner:false)
        await BrowsePictures.shared.remember(address,for:key)
      }
    }
    return best.art
  }

  func metadata(_ url: URL) async -> Data? {
    if let art = cached(url,hero:true) {
      return art.jpegData(compressionQuality:0.9)
    }
    guard let image = await image(url, hero: true) ?? cached(url, hero:false), !Task.isCancelled else { return nil }
    return image.jpegData(compressionQuality: 0.95)
  }

  private nonisolated func cachedDiskBytes(for addresses: [URL]) -> Data? {
    guard let cache = session.configuration.urlCache else { return nil }
    for address in addresses where !address.isFileURL {
      var request = URLRequest(url: address)
      request.setValue("image/*", forHTTPHeaderField: "Accept")
      if let data = cache.cachedResponse(for: request)?.data, !data.isEmpty { return data }
    }
    return nil
  }

  private nonisolated static func decodeImage(_ data: Data, size: Int, local: Bool) -> UIImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
          let width = props[kCGImagePropertyPixelWidth] as? Int,
          let height = props[kCGImagePropertyPixelHeight] as? Int,
          PosterPolicy.accepts(width:width,height:height,local:local)
    else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: min(size,max(width,height)),
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return UIImage(cgImage: cg)
  }

  func image(_ url: URL, hero: Bool, portrait: Bool = false) async -> UIImage? {
    guard !Task.isCancelled else { return nil }
    let size = hero ? 2048 : 780
    let key = url.absoluteString + "#\(size)" + (portrait ? "-person" : "")
    if let hit = memory.cache.object(forKey: key as NSString) { return hit }
    if let hit = active[key] { return await hit.value }
    let addresses = PosterPolicy.variants(url,hero:hero,person:portrait)
    // Serve disk-cached posters immediately without waiting for a network slot.
    if !url.isFileURL, let diskData = cachedDiskBytes(for: addresses) {
      if let decoded = Self.decodeImage(diskData, size: size, local: false),
         let cg = decoded.cgImage {
        memory.cache.setObject(decoded, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
        return decoded
      }
    }
    // A scroll can create dozens of cells. Only network requests wait for a free slot.
    while !url.isFileURL && networkActive.count >= (hero ? 10 : 8) {
      do { try await Task.sleep(for:.milliseconds(55)) } catch { return nil }
      if let hit = memory.cache.object(forKey: key as NSString) { return hit }
      if let hit = active[key] { return await hit.value }
    }
    guard !Task.isCancelled else { return nil }
    if !url.isFileURL { networkActive.insert(key) }
    let task = Task.detached(priority: hero ? .userInitiated : .medium) {
      [session] () -> UIImage? in
      let start = Date()
      for address in addresses {
        let data:Data
        if Task.isCancelled || Date().timeIntervalSince(start) >= 10 { return nil }
        var request = URLRequest(url:address)
        request.setValue("image/*",forHTTPHeaderField:"Accept")
        if address.isFileURL {
          guard address.deletingLastPathComponent().standardizedFileURL.path == ImportCovers.folder.standardizedFileURL.path,
                let bytes = try? Data(contentsOf:address) else { continue }
          data = bytes
        } else {
          guard let (bytes,response) = try? await session.data(for:request),
            let http = response as? HTTPURLResponse else {
              // Do not evict existing disk cache on transient offline/timeout errors.
              continue
          }
          guard http.statusCode == 200, http.url?.scheme == "https", bytes.count <= 25_000_000 else {
            if [404, 410].contains(http.statusCode) {
              session.configuration.urlCache?.removeCachedResponse(for:request)
            }
            continue
          }
          data = bytes
        }
        if let decoded = Self.decodeImage(data, size: size, local: address.isFileURL) {
          return decoded
        } else if !address.isFileURL {
          session.configuration.urlCache?.removeCachedResponse(for:request)
        }
      }
      return nil
    }
    active[key] = task
    let value = await task.value
    active[key] = nil
    networkActive.remove(key)
    if let value, let cg = value.cgImage {
      memory.cache.setObject(value, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
    }
    return value
  }
}

enum AppType {
  static let title = Font.footnote.weight(.semibold)
  static let detail = Font.caption
  static let reading = Font.subheadline
  static let fact = Font.subheadline.weight(.medium)
  static let section = Font.headline
  static let heading = Font.title3.weight(.semibold)
  static let action = Font.callout.weight(.semibold)
}

private struct PosterRefresh: EnvironmentKey {
  static let defaultValue = 0
}

extension EnvironmentValues {
  var posterRefresh: Int {
    get { self[PosterRefresh.self] }
    set { self[PosterRefresh.self] = newValue }
  }
}

struct Artwork: View {
  @Environment(\.posterRefresh) private var revision
  let work: Work
  var hero = false
  var posterKey: String? = nil
  var fit = false
  private var identity:String { posterKey ?? work.id }
  @State private var image: UIImage?
  @State private var loadedWork: String?
  @State private var failed = false
  @State private var refresh = 0
  @Environment(\.scenePhase) private var phase
  private var local:Bool { work.path.hasPrefix("local/") }
  private var source:URL? { local ? ImportCovers.shared.url(for:work) : work.poster }
  private var immediate:UIImage? {
    if loadedWork == identity, let image { return image }
    if !local { return Images.shared.preview(identity,large:hero) }
    if let url = source { return Images.shared.cached(url,hero:hero) }
    return nil
  }
  private var request:String {
    [identity,work.imdbKey ?? "",source?.absoluteString ?? "",String(refresh),String(revision)].joined(separator:"|")
  }

  var body: some View {
    Rectangle().fill(fit ? Color.black : Color.primary.opacity(0.08))
      .overlay {
        if let image = immediate {
          Image(uiImage:image).resizable().interpolation(.high).aspectRatio(contentMode:fit ? .fit : .fill)
        } else {
          ZStack {
            LinearGradient(colors:[Color(red:0.14,green:0.18,blue:0.24),Color(red:0.055,green:0.055,blue:0.065)],
                           startPoint:.topLeading,endPoint:.bottomTrailing)
            if failed {
              Image(systemName:work.series ? "tv" : "film")
                .font(hero ? .largeTitle : .title2).foregroundStyle(.white.opacity(0.45))
            } else {
              ProgressView().tint(.white.opacity(0.65)).controlSize(.small)
            }
          }
        }
      }
      .clipped()
      .onChange(of:phase) { _, value in if value == .active && failed { refresh += 1 } }
      .task(id:work.id) {
        guard work.path.hasPrefix("local/"), let file = Transfers.shared.files.first(where:{
          $0.key.work.id == work.id
        })?.url else { return }
        _ = await ImportCovers.shared.prepare(work,file:file)
      }
      .task(id:request) {
        guard immediate == nil else { return }
        do { try await Task.sleep(for:.seconds(5)) } catch { return }
        if immediate == nil { failed = true }
      }
      .task(id:request) {
        if loadedWork != identity { image = nil; loadedWork = identity }
        if !local && image != nil { return }
        // Keep the failed icon once shown; resetting here on every
        // request change brought the spinner back forever.
        for pass in 0...1 {
          if Task.isCancelled { return }
          if pass > 0 {
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
          }
          let result:UIImage?
          if local {
            guard let url = source else { return }
            result = await Images.shared.image(url,hero:hero)
          } else {
            result = await Images.shared.poster(for:work,large:hero,identity:identity)
          }
          guard !Task.isCancelled, loadedWork == identity else { return }
          if let result {
            if !hero && !local { await BrowseFrames.shared.nextFrame() }
            guard !Task.isCancelled, loadedWork == identity else { return }
            image = result
            failed = false
            return
          }
          if immediate == nil { failed = true }
        }
      }
      .accessibilityLabel(work.showName)
  }
}

struct Tile: View, Equatable {
  nonisolated static func == (left:Self,right:Self) -> Bool {
    left.work == right.work && left.fixedPosterWidth == right.fixedPosterWidth
  }
  @Environment(Preferences.self) private var prefs
  let work: Work
  var fixedPosterWidth: CGFloat?
  @ViewBuilder private var poster: some View {
    if let width = fixedPosterWidth {
      Artwork(work:work).frame(width:width,height:width * 1.5)
    } else {
      Color.clear.aspectRatio(2.0/3.0,contentMode:.fit)
        .overlay { Artwork(work:work) }.fixedSize(horizontal:false,vertical:true)
    }
  }
  var body: some View {
    let _ = prefs.language
    let entry = work
    let subtitle = entry.localizedSubline
    NavigationLink(value: TitleRoute(work: entry)) {
      VStack(alignment: .leading, spacing: 0) {
        poster
          .clipShape(.rect(cornerRadius: 8)).accessibilityHidden(true)
        Text(entry.primaryName(original:prefs.originalTitles)).font(.system(.footnote,design:.default,weight:.semibold))
          .multilineTextAlignment(.leading).lineLimit(2,reservesSpace:true).fixedSize(horizontal:false,vertical:true)
          .frame(maxWidth:.infinity,alignment:.leading).padding(.top,7)
        Text(subtitle.isEmpty ? " " : subtitle).font(AppType.detail).lineLimit(2,reservesSpace:true)
          .multilineTextAlignment(.leading).foregroundStyle(.primary.opacity(0.72))
          .fixedSize(horizontal:false,vertical:true)
          .frame(maxWidth:.infinity,alignment:.leading).padding(.top,3)
      }.contentShape(Rectangle())
    }.buttonStyle(PressStyle())
      .contextMenu { WorkMenu(work: entry) }
      .fixedSize(horizontal:false, vertical:true)
  }
}

struct GridShelf: View {
  let items: [Work]
  var prefetch: (() -> Void)? = nil
  @Environment(\.horizontalSizeClass) private var horizontal
  @Environment(\.dynamicTypeSize) private var size
  private var columns: [GridItem] {
    if horizontal == .regular {
      return [GridItem(.adaptive(minimum: 120, maximum: 175), spacing: 10, alignment: .top)]
    }
    return Array(
      repeating: GridItem(.flexible(), spacing: 8, alignment: .top),
      count: size.isAccessibilitySize ? 2 : 3)
  }
  var body: some View {
    LazyVGrid(columns: columns, spacing: 12) {
      ForEach(items.enumerated(), id: \.element.id) { offset, work in
        Tile(work: work)
          .equatable()
          .onAppear {
            if offset == max(0, items.count - 12) || offset == items.count - 1 { prefetch?() }
          }

      }
    }
  }
}

struct WorkMenu: View {
  @Environment(Preferences.self) private var prefs
  let work: Work
  @Environment(Library.self) private var library
  private var marked: Bool { library.data.saved.contains { $0.cardID == work.cardID } }
  var body: some View {
    let _ = prefs.language
    Button {
      library.data.toggle(work)
    } label: {
      Label(
        marked ? t("Pašalinti žymę", "Remove bookmark") : t("Į žymes", "Bookmark"),
        systemImage: marked ? "trash" : "bookmark").labelStyle(.titleAndIcon)
    }
    TitleShare(current: work)
  }
}

struct Bookmarks: View {
  @Environment(Preferences.self) private var prefs
  @Environment(Library.self) private var library
  @State private var kind = Kind.all
  @State private var editing = false
  @State private var marked = Set<String>()
  @State private var facts = [String:TileFacts]()
  private var items: [Work] { library.data.saved.cards.filter { kind.matches($0, genre: nil) } }
  var body: some View {
    let _ = prefs.language
    Group {
      if library.data.saved.isEmpty {
        ContentUnavailableView(
          t("Žymių nėra", "No bookmarks"), systemImage: "bookmark",
          description: Text(t(
            "Pažymėkite filmą ar serialą, kad jis atsirastų čia.",
            "Bookmark a movie or series to see it here.")))
      } else {
        ScrollView(.vertical, showsIndicators: true) {
          Picker(t("Tipas", "Type"), selection: $kind) {
            Text(t("Visi", "All")).tag(Kind.all)
            Text(t("Filmai", "Movies")).tag(Kind.films)
            Text(t("Serialai", "Series")).tag(Kind.shows)
          }.pickerStyle(.segmented).tint(.primary).controlSize(.small).padding(.bottom, 10)
            .transaction { $0.animation = nil }
          if editing {
            HStack(spacing: 10) {
              Button(t("Pažymėti visus", "Mark all")) { marked = Set(items.map(\.cardID)) }
              Button(t("Išvalyti žymėjimą", "Clear marks")) { marked.removeAll() }
              Spacer()
              Button(role:.destructive) {
                guard !marked.isEmpty else { return }
                library.data.clearSaved(marked)
                marked.removeAll(); editing = false
              } label: {
                Label(t("Pašalinti","Remove"),systemImage:"trash.fill").labelStyle(.iconOnly)
                  .frame(minWidth:44,minHeight:44)
              }.foregroundStyle(.red).disabled(marked.isEmpty)
            }.font(.subheadline.weight(.semibold)).padding(.bottom, 12)
          }
          if items.isEmpty {
            ContentUnavailableView(
          t("Žymių nėra", "No bookmarks"), systemImage: "bookmark",
          description: Text(t(
            "Pažymėkite filmą ar serialą, kad jis atsirastų čia.",
            "Bookmark a movie or series to see it here.")))
          } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 3), spacing: 12) {
              ForEach(items) { work in
                Tile(work: work.withFacts(facts[work.id]))
                  .overlay(alignment: .topTrailing) {
                    if editing {
                      Image(systemName: marked.contains(work.cardID) ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(marked.contains(work.cardID) ? .primary : .secondary)
                        .background(.background, in: .circle).padding(6)
                    }
                  }
                  .overlay {
                    if editing {
                      Button {
                        if marked.contains(work.cardID) { marked.remove(work.cardID) } else { marked.insert(work.cardID) }
                      } label: { Color.clear.contentShape(Rectangle()) }
                    }
                  }
              }
            }
          }
        }.contentMargins(.horizontal, 16, for: .scrollContent)
          .contentMargins(.bottom, 84, for: .scrollContent)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(.systemBackground))
      .task(id: items.map(\.id)) {
        let batch = await Catalog.shared.facts(for:items)
        if !Task.isCancelled { facts = batch }
      }
      .navigationTitle(t("Žymės", "Bookmarks")).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if !library.data.saved.isEmpty {
          ToolbarItem(placement: .topBarTrailing) {
            Button(editing ? t("Baigti", "Done") : t("Žymėti", "Mark")) {
              editing.toggle(); if !editing { marked.removeAll() }
            }
          }
        }
      }
  }
}

struct TitleShare: View {
  let current: Work
  @Environment(Preferences.self) private var settings
  var body: some View {
    if settings.shareTitle {
      ShareLink(item: current.shareURL, message: Text(current.title)) { glyph }
    } else {
      ShareLink(item: current.shareURL) { glyph }
    }
  }
  private var glyph: some View {
    Label(t("Bendrinti", "Share"), systemImage: "square.and.arrow.up")
  }
}

// Only publish the final image. Never use a portrait thumbnail as a wide backdrop.
struct FeaturePicture: View {
  let work:Work
  @State private var picture: UIImage?
  @State private var wide = false
  @State private var settled = false
  var body: some View {
    LinearGradient(colors:[Color(red:0.11,green:0.15,blue:0.22), Color(red:0.05,green:0.06,blue:0.09)],
                   startPoint:.topLeading,endPoint:.bottomTrailing)
      .overlay {
        if let picture {
          if wide {
            Image(uiImage:picture).resizable().interpolation(.high).scaledToFill()
          } else {
            // Keep a fallback poster at its native aspect. Soft colour fills the rest.
            Image(uiImage:picture).resizable().scaledToFill().blur(radius:26).opacity(0.32)
            HStack(spacing:0) {
              Spacer(minLength:0)
              Image(uiImage:picture).resizable().interpolation(.high).scaledToFit()
                .mask(LinearGradient(stops:[.init(color:.clear,location:0),.init(color:.black,location:0.18)],
                     startPoint:.leading,endPoint:.trailing))
            }
          }
        } else if settled {
          Image(systemName:work.series ? "tv" : "film").font(.largeTitle).foregroundStyle(.white.opacity(0.42))
        } else { ProgressView().tint(.white) }
      }.clipped().accessibilityHidden(true)
      .task(id:work.id) {
        guard !settled else { return }
        let item = work
        async let fallback = Self.poster(item)
        let backdrop = try? await Deadline.run(1.45) { await Self.background(item) }
        let chosen:UIImage?
        if let full = backdrop { chosen = full }
        else { chosen = await fallback }
        guard !Task.isCancelled, !settled else { return }
        if let chosen {
          wide = Self.isWide(chosen)
          picture = chosen
        }
        settled = true
      }
  }
  nonisolated static func isWide(_ image:UIImage) -> Bool {
    guard let cg = image.cgImage else { return false }
    return FeaturePolicy.wide(width:cg.width,height:cg.height)
  }
  nonisolated private static func background(_ item:Work) async -> UIImage? {
    var used = Set<URL>()
    if let url = FeaturePolicy.background(item) {
      used.insert(url)
      if let image = await Images.shared.image(url,hero:true), isWide(image) { return image }
    }
    guard !Task.isCancelled, let metadata = await TitleDirectory.shared.entry(item) else { return nil }
    var tagged = item
    tagged.imdbKey = metadata.imdb
    for url in [metadata.backdrop, FeaturePolicy.background(tagged)].compactMap({$0}) where used.insert(url).inserted {
      if let image = await Images.shared.image(url,hero:true), isWide(image) { return image }
    }
    return nil
  }
  nonisolated private static func poster(_ item:Work) async -> UIImage? {
    await Images.shared.poster(for:item,large:true)
  }
}
