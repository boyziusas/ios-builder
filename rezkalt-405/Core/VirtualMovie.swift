import Foundation

/// A fast-start movie assembled from the original, read-only media on demand.
/// Every connection has its own cursor. A seek never serializes earlier packets.
struct VirtualMovie: Sendable {
  private struct Packet: Sendable {
    let end: Int
    let offset: Int
    let payload: Data?
  }
  private let header: Data
  private let data: MovieBytes
  private var packets: [Packet] = []
  private(set) var count: Int
  private(set) var reusedIndex = false
  /// Known from the index/header even before AVPlayerItem is ready, so
  /// the AirPlay timeline and Now Playing are never empty for MKV.
  var duration: Double = 0

  init(header: Data, data: Data, capacity: Int = 0) {
    self.init(header:header,data:MovieBytes(data),capacity:capacity)
  }
  init(header:Data,data:MovieBytes,capacity:Int) {
    self.header = header
    self.data = data
    count = header.count
    packets.reserveCapacity(capacity)
  }

  mutating func add(offset: Int, size: Int, payload: Data? = nil) throws {
    let base = payload == nil ? offset : 0
    let length = payload?.count ?? data.count
    guard base >= 0, size >= 0, size <= length, base <= length - size, count <= Int.max - size
    else { throw CocoaError(.fileReadCorruptFile) }
    guard size > 0 else { return }
    count += size
    packets.append(Packet(end: count, offset: base, payload: payload))
  }

  func read(offset: Int, count requested: Int) -> Data {
    guard offset >= 0, requested > 0, offset < count else { return Data() }
    let end = offset + min(count - offset, requested)
    var out = Data(capacity: end - offset)
    var pos = offset
    if pos < header.count {
      let stop = min(header.count, end)
      out.append(header[(header.startIndex + pos)..<(header.startIndex + stop)])
      pos = stop
    }
    guard pos < end else { return out }
    var i = 0, limit = packets.count
    while i < limit {
      let mid = i + (limit - i) / 2
      if packets[mid].end <= pos { i = mid + 1 } else { limit = mid }
    }
    while pos < end && i < packets.count {
      let packet = packets[i]
      let prior = i == 0 ? header.count : packets[i - 1].end
      let length = min(end, packet.end) - pos
      let start = packet.offset + (pos - prior)
      if let payload = packet.payload ?? data.memory {
        let origin = payload.startIndex + start
        out.append(payload[origin..<(origin + length)])
      } else {
        let part = data.read(start..<(start+length))
        guard part.count == length else { return Data() }
        out.append(part)
      }
      pos += length
      i += 1
    }
    return out
  }
}

// The index contains the fast-start header, 64-bit source offsets, sizes and
// inline subtitle / NAL data. Never serialize a file handle or a movie buffer.
extension VirtualMovie {
  /// mvhd timescale/duration from the generated fast-start header.
  static func headerDuration(_ header: Data) -> Double {
    let bytes = [UInt8](header.prefix(4096))
    guard bytes.count > 24 else { return 0 }
    for i in 0...(bytes.count - 24) where bytes[i] == 0x6d && bytes[i+1] == 0x76
        && bytes[i+2] == 0x68 && bytes[i+3] == 0x64 {
      func u32(_ at: Int) -> UInt32 {
        (UInt32(bytes[at]) << 24) | (UInt32(bytes[at+1]) << 16)
          | (UInt32(bytes[at+2]) << 8) | UInt32(bytes[at+3])
      }
      let timescale = u32(i + 16), length = u32(i + 20)
      guard timescale > 0, length > 0 else { return 0 }
      return Double(length) / Double(timescale)
    }
    return 0
  }
  private static let recordLimit = 6_000_000

  // Non-cryptographic checksum to catch damage to the local index.
  private static func checksum(_ bytes:UnsafeRawBufferPointer) -> UInt64 {
    var result:UInt64 = 14695981039346656037
    for byte in bytes { result = (result ^ UInt64(byte)) &* 1099511628211 }
    return result
  }

  func archive(signature:[UInt64]) throws -> Data {
    let estimated = header.count + 16 * packets.count + 8 * (signature.count + 4)
    guard packets.count <= Self.recordLimit, estimated <= MovieIndex.maxBytes else {
      throw CocoaError(.fileWriteOutOfSpace)
    }
    var result = Data(capacity:estimated)
    func put(_ number:UInt64) {
      var word = number.littleEndian
      withUnsafeBytes(of:&word) { result.append(contentsOf:$0) }
    }
    for field in signature { put(field) }
    put(UInt64(count))
    put(UInt64(header.count))
    put(UInt64(packets.count))
    result.append(header)
    var start = header.count
    for (i,p) in packets.enumerated() {
      if i & 0x3fff == 0 { try Task.checkCancellation() }
      let length = p.end - start
      put(p.payload == nil ? UInt64(p.offset) : UInt64.max)
      put(UInt64(length))
      if let payload = p.payload {
        guard length <= MovieIndex.maxBytes - result.count else { throw CocoaError(.fileWriteOutOfSpace) }
        result.append(payload.prefix(length))
      }
      start = p.end
    }
    guard result.count <= MovieIndex.maxBytes - 8 else { throw CocoaError(.fileWriteOutOfSpace) }
    let stamp = result.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in Self.checksum(bytes) }
    put(stamp)
    return result
  }

  static func restore(_ buffer:Data,from source:MovieBytes,signature:[UInt64]) throws -> Self {
    try buffer.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) throws -> Self in
      let invalid = CocoaError(.fileReadCorruptFile)
      let end = bytes.count - 8
      guard end >= (signature.count + 3) * 8, bytes.count <= MovieIndex.maxBytes else { throw invalid }
      var cursor = 0
      func word() throws -> UInt64 {
        guard cursor <= end - 8 else { throw invalid }
        defer { cursor += 8 }
        return UInt64(littleEndian:bytes.loadUnaligned(fromByteOffset:cursor,as:UInt64.self))
      }
      func integer() throws -> Int {
        guard let value = Int(exactly:try word()) else { throw invalid }
        return value
      }
      func slice(_ length:Int) throws -> Data {
        guard length > 0, length <= end - cursor else { throw invalid }
        defer { cursor += length }
        return buffer.subdata(in:cursor..<(cursor+length))
      }
      for expected in signature {
        guard try word() == expected else { throw invalid }
      }
      let total = try integer(), headerLength = try integer(), records = try integer()
      guard records > 0, records <= recordLimit, total > headerLength,
            headerLength <= end - cursor, records <= (end - cursor - headerLength)/16,
            checksum(UnsafeRawBufferPointer(rebasing:bytes[..<end])) ==
              UInt64(littleEndian:bytes.loadUnaligned(fromByteOffset:end,as:UInt64.self))
      else { throw invalid }
      var movie = Self(header:try slice(headerLength),data:source,capacity:records)
      for i in 0..<records {
        if i & 0x3fff == 0 { try Task.checkCancellation() }
        let offset = try word(), length = try integer()
        guard length > 0 else { throw invalid }
        if offset == UInt64.max {
          try movie.add(offset:0,size:length,payload:try slice(length))
        } else {
          guard let start = Int(exactly:offset) else { throw invalid }
          try movie.add(offset:start,size:length)
        }
      }
      guard cursor == end, movie.count == total else { throw invalid }
      movie.reusedIndex = true
      movie.duration = Self.headerDuration(movie.header)
      return movie
    }
  }
}
