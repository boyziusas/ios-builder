import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Local imported MKV/AVI playback through AVAssetResourceLoader instead
/// of localhost HTTP: AVPlayer never advanced on the CaptionServer
/// virtual MP4 in the simulator (range/tracks OK, autoplay stall), and
/// the same stall matched the device imported-MKV glitch. HTTP relay
/// stays for AirPlay, where the TV needs a LAN URL.
final class VirtualMovieLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
  static let scheme = "rezka-virtual"
  private let movie: VirtualMovie
  private let lock = NSLock()
  private var log: [String] = []

  private init(movie: VirtualMovie) { self.movie = movie }

  // Registry retains loaders (the resource loader delegate is weak).
  private static let registryLock = NSLock()
  private static var registry: [String: VirtualMovieLoader] = [:]
  private static var registryOrder: [String] = []
  private static var associatedKey: UInt8 = 0
  // Dedicated serial queue for delegate callbacks: the global
  // concurrent pool can starve behind unrelated blocked work, and
  // AVFoundation then never gets its data. Serving itself is
  // dispatched off this queue (below) so one large request cannot
  // block the next callback.
  private static let delegateQueue = DispatchQueue(label:"rezka.virtual.loader", qos:.userInitiated)

  static func register(_ movie: VirtualMovie) -> URL {
    let id = UUID().uuidString
    let loader = VirtualMovieLoader(movie: movie)
    registryLock.lock()
    registry[id] = loader
    registryOrder.append(id)
    // Keep only the newest few, evicting oldest first — never the
    // just-registered loader, and never all at once (removeAll could
    // drop the loader of the movie that is currently playing).
    while registry.count > 4, let oldest = registryOrder.first {
      registryOrder.removeFirst()
      registry[oldest] = nil
    }
    registryLock.unlock()
    return URL(string: "\(scheme)://movie/\(id).mp4")!
  }

  static func loader(for url: URL) -> VirtualMovieLoader? {
    guard url.scheme == scheme else { return nil }
    let id = url.deletingPathExtension().lastPathComponent
    registryLock.lock(); defer { registryLock.unlock() }
    return registry[id]
  }

  static func asset(for url: URL) -> AVURLAsset? {
    guard let loader = loader(for: url) else { return nil }
    let asset = AVURLAsset(url: url)
    asset.resourceLoader.setDelegate(loader, queue: delegateQueue)
    // The delegate is weak: tie the loader's lifetime to the asset
    // so registry eviction can never stall a playing item.
    objc_setAssociatedObject(asset, &associatedKey, loader, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    return asset
  }

  var diagnosticLog: String {
    lock.lock(); defer { lock.unlock() }
    return log.suffix(20).joined(separator: ";")
  }

  private func note(_ text: String) {
    lock.lock()
    log.append(text)
    if log.count > 60 { log.removeFirst(log.count - 60) }
    lock.unlock()
  }

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader,
    shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
  ) -> Bool {
    if let info = loadingRequest.contentInformationRequest {
      info.contentType = UTType.mpeg4Movie.identifier
      info.contentLength = Int64(movie.count)
      info.isByteRangeAccessSupported = true
    }
    guard let dataRequest = loadingRequest.dataRequest else {
      loadingRequest.finishLoading()
      return true
    }
    var offset = Int(dataRequest.requestedOffset)
    if dataRequest.currentOffset > 0 { offset = Int(dataRequest.currentOffset) }
    let remaining = movie.count - offset
    // Log at entry, not only after serving: if serving ever blocks,
    // the diagnostic log still shows the request that hung.
    note("req off=\(offset) len=\(dataRequest.requestedLength) all=\(dataRequest.requestsAllDataToEndOfResource) cur=\(dataRequest.currentOffset)")
    guard remaining > 0 else {
      note("eof@\(offset)")
      loadingRequest.finishLoading()
      return true
    }
    // requestedLength is measured from requestedOffset; when
    // currentOffset has already advanced, serve only what is left
    // of the original request, never more.
    let already = max(0, offset - Int(dataRequest.requestedOffset))
    let wanted = dataRequest.requestsAllDataToEndOfResource
      ? remaining : min(remaining, max(0, dataRequest.requestedLength - already))
    guard wanted > 0 else {
      loadingRequest.finishLoading()
      return true
    }
    // Serve off the delegate queue: a requestsAllData request for a
    // multi-GB movie must not block later callbacks (seek, cancel).
    // movie.read is pread-based and thread-safe; respond/finish may
    // be called from any queue.
    let movie = self.movie
    DispatchQueue.global(qos:.userInitiated).async { [weak self] in
      var served = 0
      while served < wanted {
        let chunk = movie.read(offset: offset + served, count: min(1 << 20, wanted - served))
        if chunk.isEmpty { break }
        dataRequest.respond(with: chunk)
        served += chunk.count
      }
      self?.note("data \(offset)+\(served)/\(wanted)")
      if served == wanted {
        loadingRequest.finishLoading()
      } else {
        loadingRequest.finishLoading(with: CocoaError(.fileReadCorruptFile))
      }
    }
    return true
  }
}

/// Materialized virtual MP4 on disk for local playback. Run 12 proved
/// the resource loader served every byte yet AVPlayerItem stayed
/// status=unknown (time 0, empty ranges) in the simulator, same as
/// localhost HTTP before it. A plain file:// URL removes both the
/// loader and the HTTP server from the local path: if file playback
/// also stalls, the generated moov itself is the culprit and the
/// scene diagnostics will show it without serving variables.
/// HTTP relay stays for AirPlay, where the TV needs a LAN URL.
enum VirtualMovieFile {
  // Bump when the generated MP4 layout changes so a stale cached
  // file from an older remux is never reused.
  private static let layoutTag = "v5"

  /// Content fingerprint of the virtual movie itself (size + FNV-1a
  /// over head/tail/interior probes of the assembled MP4, header
  /// included), so the cache survives reinstalls and container moves
  /// and can never serve a different movie's bytes.
  static func fingerprint(_ movie: VirtualMovie) -> String {
    func hash(offset: Int, length: Int) -> UInt64 {
      var result: UInt64 = 14695981039346656037
      for byte in movie.read(offset: offset, count: length) {
        result = (result ^ UInt64(byte)) &* 1099511628211
      }
      return result ^ (result >> 32)
    }
    let chunk = 1_048_576
    let head = hash(offset: 0, length: chunk)
    let tail = hash(offset: max(0, movie.count - chunk), length: chunk)
    let third = hash(offset: movie.count / 3, length: 65_536)
    let twoThirds = hash(offset: movie.count * 2 / 3, length: 65_536)
    return "\(layoutTag)-\(movie.count)-\(String(head, radix: 16))-\(String(tail, radix: 16))-\(String(third, radix: 16))-\(String(twoThirds, radix: 16))"
  }

  static func cachedURL(_ movie: VirtualMovie) -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("VirtualMovies", isDirectory: true)
      .appendingPathComponent(fingerprint(movie) + ".mp4")
  }

  /// Streaming write in 4 MiB chunks from VirtualMovie.read; the
  /// whole movie is never held in memory. Cached by fingerprint:
  /// a size-matching cache file is reused as-is. The write goes to
  /// a .partial sibling and is moved into place only when complete,
  /// so a killed write can never be mistaken for a playable file.
  static func materialize(_ movie: VirtualMovie) async throws -> URL {
    let worker = Task.detached(priority: .userInitiated) { () throws -> URL in
      let dest = cachedURL(movie)
      let fm = FileManager.default
      if let size = try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize,
         size == movie.count {
        return dest
      }
      try fm.createDirectory(at: dest.deletingLastPathComponent(),
                             withIntermediateDirectories: true)
      let partial = dest.appendingPathExtension("partial-\(UUID().uuidString)")
      guard fm.createFile(atPath: partial.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown)
      }
      do {
        let handle = try FileHandle(forWritingTo: partial)
        var offset = 0
        while offset < movie.count {
          try Task.checkCancellation()
          let chunk = movie.read(offset: offset, count: min(4 << 20, movie.count - offset))
          guard !chunk.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
          try handle.write(contentsOf: chunk)
          offset += chunk.count
        }
        try handle.synchronize()
        try handle.close()
        // Another task may have materialized the same fingerprint
        // first; keep whichever complete file is already in place.
        if let size = try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size == movie.count {
          try? fm.removeItem(at: partial)
        } else {
          try? fm.removeItem(at: dest)
          try fm.moveItem(at: partial, to: dest)
        }
      } catch {
        try? fm.removeItem(at: partial)
        throw error
      }
      prune(keeping: dest)
      return dest
    }
    return try await withTaskCancellationHandler(
      operation: { try await worker.value },
      onCancel: { worker.cancel() })
  }

  /// Temp copies of multi-GB movies must not accumulate: drop other
  /// cached virtual movies untouched for a week. The file just
  /// materialized (and anything recently played) stays.
  private static func prune(keeping dest: URL) {
    let fm = FileManager.default
    let folder = dest.deletingLastPathComponent()
    guard let files = try? fm.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
    let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
    for file in files where file != dest {
      let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
        .contentModificationDate ?? .distantPast
      if modified < cutoff { try? fm.removeItem(at: file) }
    }
  }
}
