import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Private metadata only. The video always remains in the original file.
/// Identify it without hashing or walking the media, even after a container move.
struct MovieIndex: Sendable {
  let url: URL
  let signature: [UInt64]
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
    #if canImport(Darwin)
    let modified = info.st_mtimespec
    let changed = info.st_ctimespec
    #else
    let modified = info.st_mtim
    let changed = info.st_ctim
    #endif
    let device = UInt64(truncatingIfNeeded:info.st_dev)
    let inode = UInt64(info.st_ino)
    // Bump the format tag whenever sample ordering or the generated MP4 layout changes.
    signature = [0x525A494458000002, device, inode, UInt64(info.st_size),
                 UInt64(truncatingIfNeeded:modified.tv_sec), UInt64(modified.tv_nsec),
                 UInt64(truncatingIfNeeded:changed.tv_sec), UInt64(changed.tv_nsec)]
    url = root.appendingPathComponent("\(device)-\(inode).rzidx")
  }

  func load(_ file:URL) -> VirtualMovie? {
    guard let length = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
          length > 0, length <= Self.maxBytes,
          let encoded = try? Data(contentsOf:url,options:.mappedIfSafe),
          let source = try? MovieBytes(file:file),
          let movie = try? VirtualMovie.restore(encoded,from:source,signature:signature),
          MovieIndex(file,directory:url.deletingLastPathComponent())?.signature == signature
    else { return nil }
    return movie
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
    guard MovieIndex(file,directory:directory)?.signature == signature else { return }
    try bytes.write(to:url,options:.atomic)
  }

  func remove() { try? FileManager.default.removeItem(at:url) }
}
