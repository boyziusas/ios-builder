import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Private metadata only. The video always remains in the original file.
/// Identity is content-based (size + head/tail fingerprint), never
/// device/inode/ctime/mtime: those change when the app is reinstalled or
/// re-signed, the container moves, or metadata is touched, which used to
/// force a full re-index of a multi-GB MKV on every launch/install.
struct MovieIndex: Sendable {
  let url: URL
  let signature: [UInt64]
  private let legacyURL: URL
  private let legacySignature: [UInt64]
  static let maxBytes = 192 * 1024 * 1024

  init?(_ file: URL, directory: URL? = nil) {
    guard file.isFileURL, ["mkv","avi","webm"].contains(file.pathExtension.lowercased()),
          let root = directory ?? FileManager.default.urls(for:.applicationSupportDirectory,
            in:.userDomainMask).first?.appendingPathComponent("MovieIndexes",isDirectory:true)
    else { return nil }
    var info = stat()
    let found = file.resolvingSymlinksInPath().withUnsafeFileSystemRepresentation { path -> Bool in
      guard let path else { return false }
      return lstat(path, &info) == 0
    }
    guard found, info.st_size > 0 else { return nil }
    let size = UInt64(info.st_size)
    guard let fingerprint = Self.fingerprint(file, size: size) else { return nil }
    // Bump the format tag whenever sample ordering or the generated MP4 layout changes.
    signature = [0x525A494458000003, size, fingerprint.0, fingerprint.1,
                 fingerprint.2, fingerprint.3, 0, 0]
    url = root.appendingPathComponent(
      "\(size)-\(String(fingerprint.0, radix: 16))-\(String(fingerprint.1, radix: 16)).rzidx")
    // Pre-4.0.10 cache key, kept only so an existing index migrates once
    // instead of being rebuilt.
    #if canImport(Darwin)
    let modified = info.st_mtimespec
    let changed = info.st_ctimespec
    #else
    let modified = info.st_mtim
    let changed = info.st_ctim
    #endif
    let device = UInt64(truncatingIfNeeded:info.st_dev)
    let inode = UInt64(info.st_ino)
    legacySignature = [0x525A494458000002, device, inode, size,
                       UInt64(truncatingIfNeeded:modified.tv_sec), UInt64(modified.tv_nsec),
                       UInt64(truncatingIfNeeded:changed.tv_sec), UInt64(changed.tv_nsec)]
    legacyURL = root.appendingPathComponent("\(device)-\(inode).rzidx")
  }

  /// FNV-1a over the first and last MiB plus two interior probes. Reading
  /// ~2 MiB is instant even for a 7.5 GB file and survives moves, copies,
  /// reinstalls and metadata touches; a different file of the same size
  /// would need identical head, tail and probes to collide.
  private static func fingerprint(_ file: URL, size: UInt64) -> (UInt64, UInt64, UInt64, UInt64)? {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
    defer { try? handle.close() }
    func hash(offset: UInt64, length: Int) -> UInt64? {
      guard (try? handle.seek(toOffset: offset)) != nil,
            let data = try? handle.read(upToCount: length), !data.isEmpty else { return nil }
      var result: UInt64 = 14695981039346656037
      for byte in data { result = (result ^ UInt64(byte)) &* 1099511628211 }
      return result ^ (result >> 32)
    }
    let chunk = 1_048_576
    guard let head = hash(offset: 0, length: chunk),
          let tail = hash(offset: size > UInt64(chunk) ? size - UInt64(chunk) : 0, length: chunk),
          let third = hash(offset: size / 3, length: 65_536),
          let twoThirds = hash(offset: size * 2 / 3, length: 65_536)
    else { return nil }
    return (head, tail, third, twoThirds)
  }

  private func restore(from cacheURL: URL, signature: [UInt64], file: URL) -> VirtualMovie? {
    guard let length = try? cacheURL.resourceValues(forKeys:[.fileSizeKey]).fileSize,
          length > 0, length <= Self.maxBytes,
          let encoded = try? Data(contentsOf:cacheURL,options:.mappedIfSafe),
          let source = try? MovieBytes(file:file),
          let movie = try? VirtualMovie.restore(encoded,from:source,signature:signature)
    else { return nil }
    return movie
  }

  func load(_ file:URL) -> VirtualMovie? {
    if let movie = restore(from: url, signature: signature, file: file) { return movie }
    // One-time migration from the inode-keyed cache.
    if legacyURL != url, let movie = restore(from: legacyURL, signature: legacySignature, file: file) {
      try? save(movie, for: file)
      return movie
    }
    return nil
  }

  func save(_ movie:VirtualMovie, for file:URL) throws {
    var directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    #if canImport(Darwin)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? directory.setResourceValues(values)
    #endif
    let bytes = try movie.archive(signature:signature)
    try Task.checkCancellation()
    // Identity is content-based; only refuse if the file was replaced
    // by different content while indexing.
    guard MovieIndex(file,directory:directory)?.signature == signature else { return }
    try bytes.write(to:url,options:.atomic)
  }

  func remove() {
    try? FileManager.default.removeItem(at:url)
    if legacyURL != url { try? FileManager.default.removeItem(at:legacyURL) }
  }
}
