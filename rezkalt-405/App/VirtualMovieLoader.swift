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

  static func register(_ movie: VirtualMovie) -> URL {
    let id = UUID().uuidString
    let loader = VirtualMovieLoader(movie: movie)
    registryLock.lock()
    // Keep only the newest few: one active imported movie at a time.
    if registry.count > 3 { registry.removeAll() }
    registry[id] = loader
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
    asset.resourceLoader.setDelegate(loader, queue: DispatchQueue.global(qos: .userInitiated))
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
    guard remaining > 0 else {
      note("eof@\(offset)")
      loadingRequest.finishLoading()
      return true
    }
    let wanted = dataRequest.requestsAllDataToEndOfResource
      ? remaining : min(remaining, dataRequest.requestedLength)
    // Serve in chunks so a multi-GB movie never materializes at once.
    var served = 0
    while served < wanted {
      let chunk = movie.read(offset: offset + served, count: min(1 << 20, wanted - served))
      if chunk.isEmpty { break }
      dataRequest.respond(with: chunk)
      served += chunk.count
    }
    note("data \(offset)+\(served)/\(wanted)")
    if served == wanted {
      loadingRequest.finishLoading()
    } else {
      loadingRequest.finishLoading(with: CocoaError(.fileReadCorruptFile))
    }
    return true
  }
}
