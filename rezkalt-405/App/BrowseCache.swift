import SwiftUI
import CryptoKit

// Only rendered catalogue artwork. No imported artwork, response headers,
// cookies, signed stream addresses, downloads or media indexes live here.
actor BrowsePictures {
  static let shared = BrowsePictures()
  private let directory:URL
  private let limit = 48 * 1024 * 1024
  private var size:Int?
  private var revision = 0

  init(directory:URL = URL.cachesDirectory.appendingPathComponent("BrowsePictures408",isDirectory:true)) {
    self.directory = directory
  }
  private func file(_ id:String, banner:Bool) -> URL {
    let name = SHA256.hash(data:Data(id.utf8)).map { String(format:"%02x",$0) }.joined()
    return directory.appendingPathComponent(name + (banner ? ".wide.jpg" : ".tile.jpg"))
  }
  private func reference(_ id:String) -> URL {
    file(id,banner:false).deletingPathExtension().appendingPathExtension("url")
  }
  func address(_ id:String) -> URL? {
    guard let data = try? Data(contentsOf:reference(id)), data.count < 4096,
          let url = URL(string:String(decoding:data,as:UTF8.self)), url.scheme == "https",
          url.host != nil, url.user == nil, url.password == nil, url.query == nil else { return nil }
    return url
  }
  func remember(_ url:URL,for id:String) {
    guard url.scheme == "https", url.user == nil, url.password == nil, url.query == nil,
          url.fragment == nil, url.absoluteString.utf8.count < 4096,
          FileManager.default.fileExists(atPath:file(id+"|"+url.absoluteString,banner:false).path) else { return }
    let path = reference(id)
    let before = (try? path.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
    let value = Data(url.absoluteString.utf8)
    do {
      try value.write(to:path,options:.atomic)
      if let current = size { size = max(0,current + value.count - before) }
    } catch {}
  }
  private func contents() -> [(URL,Int,Date)] {
    let keys:Set<URLResourceKey> = [.fileSizeKey,.contentModificationDateKey,.isRegularFileKey]
    let files = (try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:Array(keys))) ?? []
    return files.compactMap { url -> (URL,Int,Date)? in
      guard url.lastPathComponent.hasSuffix(".tile.url") || url.lastPathComponent.hasSuffix(".wide.jpg") || url.lastPathComponent.hasSuffix(".tile.jpg"),
            let values = try? url.resourceValues(forKeys:keys), values.isRegularFile == true else { return nil }
      return (url,values.fileSize ?? 0,values.contentModificationDate ?? .distantPast)
    }
  }
  func bytes() -> Int {
    if let size { return size }
    let count = contents().reduce(0) { $0 + $1.1 }
    size = count
    return count
  }
  func load(_ id:String,banner:Bool) -> UIImage? {
    guard !Task.isCancelled else { return nil }
    let url = file(id,banner:banner)
    guard let data = try? Data(contentsOf:url), let image = UIImage(data:data) else { return nil }
    return image.preparingForDisplay() ?? image
  }
  func save(_ image:UIImage,id:String,banner:Bool) async {
    guard !Task.isCancelled, !id.hasPrefix("local/"), image.cgImage != nil else { return }
    let url = file(id,banner:banner)
    let stamp = revision
    let encoded = await Task.detached(priority:.utility) { image.jpegData(compressionQuality:0.96) }.value
    guard !Task.isCancelled, stamp == revision, let encoded, encoded.count < 4_000_000 else { return }
    let previous = (try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
    let before = bytes()
    do {
      try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
      try encoded.write(to:url,options:.atomic)
    } catch { return }
    var total = before - previous + encoded.count
    if total > limit {
      for (old,length,_) in contents().sorted(by:{ $0.2 < $1.2 }) where total > limit * 4 / 5 {
        do { try FileManager.default.removeItem(at:old); total -= length } catch { continue }
      }
    }
    size = max(0,total)
  }
  func clear() -> Bool {
    revision &+= 1
    var ok = true
    for (url,_,_) in contents() {
      do { try FileManager.default.removeItem(at:url) } catch { ok = false }
    }
    size = nil
    return ok
  }
}

// Remove only finalized conversion copies. In-flight exports use UUID names.
enum ConversionCache {
  static let directory = URL.cachesDirectory.appendingPathComponent("Compatible",isDirectory:true)
  static func files(_ folder:URL) -> [URL] {
    let keys:Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]
    return ((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys))) ?? []).filter {
      let id = $0.deletingPathExtension().lastPathComponent
      guard $0.pathExtension == "mp4", id.count == 64, id.allSatisfy({ $0.isHexDigit }),
            let info = try? $0.resourceValues(forKeys:keys) else { return false }
      return info.isRegularFile == true && info.isSymbolicLink != true
    }
  }
  static func bytes() -> Int {
    files(directory).reduce(0) { $0 + ((try? $1.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0) }
  }
  static func clear(_ folder:URL,keeping active:URL?) -> Bool {
    var ok = true
    for url in files(folder) where url.standardizedFileURL != active?.standardizedFileURL {
      do { try FileManager.default.removeItem(at:url) } catch { ok = false }
    }
    return ok
  }
}

