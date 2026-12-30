import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Independent byte-range reads; seeking on one connection never moves another's cursor.
final class MovieBytes: @unchecked Sendable {
  let count:Int
  let memory:Data?
  let file:FileHandle?
  init(_ data:Data) { memory = data; count = data.count; file = nil }
  init(file url:URL) throws {
    let source = try FileHandle(forReadingFrom:url)
    let n = try source.seekToEnd()
    guard n > 0, n <= UInt64(Int.max) else { throw CocoaError(.fileReadCorruptFile) }
    count = Int(n)
    file = source
    memory = nil
  }
  func read(_ range:Range<Int>) -> Data {
    guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= count else { return Data() }
    if let memory { return memory.subdata(in:range) }
    guard let file else { return Data() }
    var bytes = Data(count:range.count)
    let success = bytes.withUnsafeMutableBytes { (buffer:UnsafeMutableRawBufferPointer) -> Bool in
      guard let base = buffer.baseAddress else { return false }
      var done = 0
      while done < range.count {
        let n = pread(file.fileDescriptor,base.advanced(by:done),range.count-done,off_t(range.lowerBound+done))
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { return false }
        done += n
      }
      return true
    }
    return success ? bytes : Data()
  }
}

// Used on just one indexing worker. Map a sliding region, never the full
// high-bitrate movie. Skipping a block does not read the video payload.
final class IndexCursor {
  static let window = 32 * 1024 * 1024
  let bytes:MovieBytes
  var count:Int { bytes.count }
  private var base:UnsafeMutableRawPointer?
  private var start = 0
  private var length = 0
  private var backup = Data()
  private(set) var failed = false
  init(_ bytes:MovieBytes) { self.bytes = bytes }
  deinit { release() }
  private func release() {
    if let base { munmap(base,length) }
    base = nil
    length = 0
    backup = Data()
  }
  private func map(_ position:Int) {
    release()
    guard let file = bytes.file else { failed = true; return }
    start = position / Self.window * Self.window
    length = min(count-start,Self.window)
    let ptr = mmap(nil,length,PROT_READ,MAP_PRIVATE,file.fileDescriptor,off_t(start))
    if ptr != MAP_FAILED, let address = ptr {
      base = address
      _ = madvise(address,length,MADV_RANDOM)
    } else {
      start = position
      length = min(count-start,16*1024)
      backup = bytes.read(start..<(start+length))
      failed = backup.count != length
    }
  }
  subscript(_ position:Int) -> UInt8 {
    if let memory = bytes.memory { return memory[position] }
    if position < start || position >= start+length { map(position) }
    if let base { return base.load(fromByteOffset:position-start,as:UInt8.self) }
    return failed ? 0 : backup[position-start]
  }
  subscript(_ range:Range<Int>) -> Data { subdata(in:range) }
  func subdata(in range:Range<Int>) -> Data {
    guard range.count <= 16*1024*1024 else { failed = true; return Data() }
    let part = bytes.read(range)
    if part.count != range.count { failed = true }
    return part
  }
}
