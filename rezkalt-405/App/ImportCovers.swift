import AVFoundation
import CryptoKit
import ImageIO
import SwiftUI

@MainActor @Observable
final class ImportCovers {
  static let shared = ImportCovers()
  nonisolated static let folder = URL.applicationSupportDirectory.appendingPathComponent("VideoCovers",isDirectory:true)
  private var saved = [String:URL]()
  @ObservationIgnored private var jobs = [String:Task<URL?,Never>]()

  func url(for work:Work) -> URL? {
    return saved[work.id]
  }

  nonisolated static func location(_ work:Work, poster:Bool) -> URL {
    let code = SHA256.hash(data:Data(work.id.utf8)).map { String(format:"%02x",$0) }.joined()
    return folder.appendingPathComponent(code + (poster ? ".poster-hq.jpg" : ".frame-hq.jpg"))
  }

  @ObservationIgnored private var upgrades = [String:Task<Void,Never>]()
  @ObservationIgnored private var attempted = Set<String>()

  private func install(_ url:URL,for work:Work) {
    guard !Task.isCancelled, saved[work.id] != url else { return }
    saved[work.id] = url
    PlaybackSession.shared.coverDidChange(work,url:url)
  }

  func remove(_ work:Work) {
    jobs.removeValue(forKey:work.id)?.cancel()
    upgrades.removeValue(forKey:work.id)?.cancel()
    attempted.remove(work.id)
    saved[work.id] = nil
    for role in [true,false] { try? FileManager.default.removeItem(at:Self.location(work,poster:role)) }
    let code = SHA256.hash(data:Data(work.id.utf8)).map { String(format:"%02x",$0) }.joined()
    for old in [".poster.jpg",".frame.jpg"] { try? FileManager.default.removeItem(at:Self.folder.appendingPathComponent(code + old)) }
  }

  func saveFrame(_ data:Data,for work:Work) async {
    guard saved[work.id] == nil else { return }
    let file = Self.location(work,poster:false)
    if await Self.write(data,to:file), !Task.isCancelled, saved[work.id] == nil { install(file,for:work) }
  }

  func restore(_ items:[Download]) async {
    for entry in items where !entry.running && entry.issue == nil && !Task.isCancelled {
      guard let url = entry.url, Transfers.shared.files.contains(where:{$0.id == entry.id}) else { continue }
      _ = await prepare(entry.key.work, file:url)
    }
  }

  nonisolated static func valid(_ bytes:Data) -> Bool {
    guard bytes.count <= 25_000_000, let source = CGImageSourceCreateWithData(bytes as CFData,nil),
      let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
      let width = props[kCGImagePropertyPixelWidth] as? Int,
      let height = props[kCGImagePropertyPixelHeight] as? Int else { return false }
    return PosterPolicy.accepts(width:width,height:height,local:true)
  }

  nonisolated static func highQuality(_ bytes:Data) -> Bool {
    guard let source = CGImageSourceCreateWithData(bytes as CFData,nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
          let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return false }
    return PosterPolicy.score(width:w,height:h) >= 760
  }

  nonisolated static func embedded(_ asset:AVAsset) async -> Data? {
    func artwork(in tags:[AVMetadataItem]) async -> Data? {
      for tag in tags where tag.commonKey == .commonKeyArtwork || tag.identifier?.rawValue.hasSuffix("/covr") == true {
        if let data = try? await tag.load(.dataValue), valid(data) { return data }
      }
      return nil
    }
    let common = (try? await asset.load(.commonMetadata)) ?? []
    if let data = await artwork(in:common) { return data }
    guard !Task.isCancelled else { return nil }
    let tags = (try? await asset.load(.metadata)) ?? []
    return await artwork(in:tags)
  }

  func prepare(_ work:Work,file:URL) async -> URL? {
    guard file.isFileURL else { return nil }
    if let job = jobs[work.id] { return await job.value }
    if let available = saved[work.id] { return available }
    let full = Self.location(work,poster:true)
    let frame = Self.location(work,poster:false)
    let job = Task<URL?,Never> { [weak self] in
      let existing = await Task.detached { () -> URL? in
        for location in [full,frame] {
          if let bytes = try? Data(contentsOf:location), Self.valid(bytes) { return location }
        }
        return nil
      }.value
      guard let self, !Task.isCancelled else { return nil }
      if let existing {
        self.install(existing,for:work)
        if existing == full {
          if let bytes = try? Data(contentsOf:existing), !Self.highQuality(bytes) { self.upgrade(work,file:file) }
          return full
        }
      }
      if !work.path.hasPrefix("local/"), existing == nil, !Task.isCancelled,
         let image = try? await Deadline.run(4, { await Images.shared.poster(for:work,large:true) }),
         let bytes = await Task.detached(priority:.utility,operation:{ image.jpegData(compressionQuality:0.98) }).value,
         !Task.isCancelled, await Self.write(bytes,to:full), !Task.isCancelled {
        self.install(full,for:work)
        return full
      }
      let asset = AVURLAsset(url:file)
      if let bytes = try? await Deadline.run(3, { await Self.embedded(asset) }),
         !Task.isCancelled, await Self.write(bytes,to:full), !Task.isCancelled {
        self.install(full,for:work)
        if !Self.highQuality(bytes) { self.upgrade(work,file:file) }
        return full
      }
      if self.saved[work.id] == nil, !Task.isCancelled,
         let bytes = try? await Deadline.run(5, { await Playback.picture(asset,poster:nil,checkTags:false) }),
         !Task.isCancelled { await self.saveFrame(bytes,for:work) }
      if !Task.isCancelled { self.upgrade(work,file:file) }
      return self.saved[work.id]
    }
    jobs[work.id] = job
    let result = await job.value
    jobs[work.id] = nil
    return result
  }

  private func upgrade(_ work:Work,file:URL) {
    guard attempted.insert(work.id).inserted else { return }
    let full = Self.location(work,poster:true)
    upgrades[work.id] = Task(priority:.utility) { [weak self] in
      defer { self?.upgrades[work.id] = nil }
      guard let bytes = try? await Deadline.run(12, { await Self.find(work,asset:AVURLAsset(url:file)) }),
        !Task.isCancelled else { return }
      if self?.saved[work.id] == full {
        // Keep a visible poster stable until the next session.
        guard Self.highQuality(bytes) else { return }
        _ = await Self.write(bytes,to:full)
        return
      }
      guard await Self.write(bytes,to:full), !Task.isCancelled else { return }
      self?.install(full,for:work)
    }
  }

  nonisolated static func write(_ bytes:Data,to url:URL) async -> Bool {
    guard !Task.isCancelled, valid(bytes), let source = CGImageSourceCreateWithData(bytes as CFData,nil) else { return false }
    let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
      kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:2048]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary),
      let jpeg = UIImage(cgImage:cg).jpegData(compressionQuality:0.98), !Task.isCancelled else { return false }
    do {
      try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
      try jpeg.write(to:url,options:.atomic)
      return true
    } catch { return false }
  }

  nonisolated static func identity(_ file:URL, fallback:String) async -> MediaName {
    let metadata = (try? await AVURLAsset(url:file).load(.commonMetadata)) ?? []
    let title = metadata.first { $0.commonKey == .commonKeyTitle }
    let date = metadata.first { $0.commonKey == .commonKeyCreationDate }
    let raw = (try? await title?.load(.stringValue))?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
    let base = MediaName(fallback)
    let named = MediaName(raw)
    let name = MediaName.usableTitle(named.title) && !raw.contains("://") &&
      !["untitled","movie","video","unknown"].contains(named.title.lowercased()) ? named : base
    let tag = (try? await date?.load(.stringValue))?.take(#"^((?:19|20)\d{2})$"#)
    let year = name.year ?? base.year ?? tag
    return MediaName(name.title + (year.map { " (" + $0 + ")" } ?? "") + ((name.episode ?? base.episode).map { " " + $0 } ?? ""))
  }

  nonisolated static func find(_ work:Work,asset:AVAsset) async -> Data? {
    let duration = (try? await asset.load(.duration))?.seconds ?? 0
    let name = MediaName(work.title)
    let year = work.year ?? name.year
    let series = name.episode != nil
    // Unsupported containers can report zero duration before the virtual item opens.
    let knownFeature = duration.isFinite && duration > (series ? 150 : 600)
    let namedContainer = (asset as? AVURLAsset).map { ["mkv","avi","webm"].contains($0.url.pathExtension.lowercased()) } == true
    guard knownFeature || namedContainer,
          MediaName.usableTitle(name.title) else { return nil }
    let type = series ? "series" : "movie"
    func lookup(_ title:String) async -> Data? {
      guard MediaName.usableTitle(title) else { return nil }
      var parts = URLComponents(string:"https://v3-cinemeta.strem.io")!
      parts.path = "/catalog/" + type + "/top/search=" + title + ".json"
      guard let url = parts.url, !Task.isCancelled,
        let (body,response) = try? await URLSession.shared.data(for: URLRequest(url:url,timeoutInterval:4)),
        (response as? HTTPURLResponse)?.statusCode == 200,
        let poster = MediaName.poster(body,name:title,year:year,series:series) else { return nil }
      return await Images.shared.metadata(HTML.upgraded(poster))
    }
    if let first = await lookup(name.title) { return first }
    if name.title.contains(":") {
      let simple = name.title.replacingOccurrences(of:#"\s*:\s*"#,with:" ",options:.regularExpression)
      if let other = await lookup(simple) { return other }
    }
    let candidate = Work(path:(series ? "/serialai/" : "/filmas/")+"import-"+MediaName.key(name.title),
                         title:name.title,year:year,imdbKey:work.imdbKey)
    if let poster = await TitleDirectory.shared.entry(candidate)?.poster,
       let data = await Images.shared.metadata(poster) { return data }
    let names = await TitleLookup.shared.names(name.title,year:year)
    for alias in names.names.dropFirst().prefix(2) {
      if let data = await lookup(alias) { return data }
    }
    return nil
  }
}
