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
