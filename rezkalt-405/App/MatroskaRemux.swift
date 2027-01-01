import Foundation

// Keep containers on disk unchanged. Only the sample index and text packets
// are materialized. Video and audio stay in the original memory-mapped file.
enum MatroskaRemux {
  enum Issue: Error { case unsupported, corrupt }

  private struct Track {
    var number = 0
    var type = 0
    var codec = ""
    var codecPrivate = Data()
    var language = "und"
    var title = ""
    var enabled = true
    var defaultTrack = true
    var width = 0
    var height = 0
    var displayWidth = 0
    var displayHeight = 0
    var sampleRate = 0.0
    var channels = 2
    var defaultDuration = 0.0  // seconds
    var compressed = false
    var timescale = 1000
    var durationTS = 0
    var startOffset = 0.0  // first presentation time, seconds
    var presentationTS = 0  // max(ptsTS + duration) on normalized grid
    var cropTop = 0
    var cropBottom = 0
    var cropLeft = 0
    var cropRight = 0
    var colorPrimaries: Int?
    var colorTransfer: Int?
    var colorMatrix: Int?
    var colorRange: Int?
    var bitsPerChannel: Int?
    var maxCLL: Int?
    var maxFALL: Int?
    var masteringPrimaries: [(Double, Double)] = []
    var masteringWhite: (Double, Double)?
    var masteringMaxLuminance: Double?
    var masteringMinLuminance: Double?
  }

  private struct Sample {
    var offset: Int
    var size: Int
    var pts: Double
    var keyframe: Bool
    var blockDuration: Double? = nil
    var payload: Data? = nil
    var units: [Range<Int>]? = nil
    var ptsTS = 0
    var dts = 0
    var duration = 0
  }

  private final class Parser {
    let data: IndexCursor
    var tracks: [Int: Track] = [:]
    var samples: [Int: [Sample]] = [:]
    var timestampScale = 1_000_000.0  // ns per tick

    var progress: (@Sendable (Double) -> Void)?
    private var lastProgress = -1
    init(_ data: IndexCursor) { self.data = data }

    func header(_ pos: Int, _ end: Int) throws -> (id: UInt64, size: Int?, body: Int) {
      guard pos < end else { throw Issue.corrupt }
      func vintLength(_ byte: UInt8) -> Int {
        var length = 1
        while length <= 8 && byte & (0x80 >> (length - 1)) == 0 { length += 1 }
        return length
      }
      let idLength = vintLength(data[pos])
      guard idLength <= 8, pos + idLength < end else { throw Issue.corrupt }
      var id: UInt64 = 0
      for i in 0..<idLength { id = id << 8 | UInt64(data[pos + i]) }
      let sizePos = pos + idLength
      let sizeLength = vintLength(data[sizePos])
      guard sizeLength <= 8, sizePos + sizeLength <= end else { throw Issue.corrupt }
      var raw: UInt64 = 0
      for i in 0..<sizeLength { raw = raw << 8 | UInt64(data[sizePos + i]) }
      raw &= (UInt64(1) << (7 * sizeLength)) - 1
      let unknown = raw == (UInt64(1) << (7 * sizeLength)) - 1
      return (id, unknown ? nil : Int(raw), sizePos + sizeLength)
    }

    func uint(_ start: Int, _ end: Int) -> UInt64 {
      var value: UInt64 = 0
      for i in start..<end { value = value << 8 | UInt64(data[i]) }
      return value
    }

    func float(_ start: Int, _ end: Int) -> Double {
      let count = end - start
      if count == 4 {
        let bits = UInt32(uint(start, end))
        return Double(Float(bitPattern: bits))
      }
      if count == 8 { return Double(bitPattern: uint(start, end)) }
      return 0
    }

    func text(_ start: Int, _ end: Int) -> String {
      String(decoding: data[start..<end], as: UTF8.self)
    }

    enum Context {
      case top, info, tracks, cluster
      case track(Int)
      case blockGroup
    }

    func parse() throws {
      try walk(0, data.count, .top, clusterTimestamp: 0)
      guard !data.failed else { throw Issue.corrupt }
    }

    private func walk(_ start: Int, _ end: Int, _ context: Context, clusterTimestamp: UInt64) throws {
      var pos = start
      var clusterTS = clusterTimestamp
      while pos < end {
        try Task.checkCancellation()
        let (id, size, body) = try header(pos, end)
        let bodyEnd = size.map { min(end, body + $0) } ?? end
        switch id {
        case 0x1A45_DFA3, 0x1853_8067:  // EBML, Segment
          try walk(body, bodyEnd, .top, clusterTimestamp: 0)
        case 0x1549_A966:  // Info
          try walk(body, bodyEnd, .info, clusterTimestamp: 0)
        case 0x1654_AE6B:  // Tracks
          try walk(body, bodyEnd, .tracks, clusterTimestamp: 0)
        case 0xAE:  // TrackEntry
          let key = (tracks.keys.max() ?? 0) + 1000  // placeholder until TrackNumber
          tracks[key] = Track()
          try walk(body, bodyEnd, .track(key), clusterTimestamp: 0)
          if let track = tracks.removeValue(forKey: key), track.number > 0 {
            tracks[track.number] = track
            if samples[track.number] == nil { samples[track.number] = [] }
          }
        case 0xE0, 0xE1, 0x6D80, 0x6240, 0x55B0, 0x55D0:  // Video/Audio/Colour/MasteringMetadata
          try walk(body, bodyEnd, context, clusterTimestamp: clusterTS)
        case 0x1F43_B675:  // Cluster
          let percent = Int(Double(pos) / Double(max(data.count,1)) * 85)
          if percent > lastProgress { lastProgress = percent; progress?(Double(percent)/100) }
          try walk(body, bodyEnd, .cluster, clusterTimestamp: 0)
        case 0xA0:  // BlockGroup
          try parseBlockGroup(body, bodyEnd, clusterTS: clusterTS)
        case 0xE7 where isCluster(context):  // Cluster Timestamp
          clusterTS = uint(body, bodyEnd)
        case 0xA3, 0xA1:  // SimpleBlock / Block
          if isCluster(context) || isBlockGroup(context) {
            try block(body, bodyEnd, clusterTS: clusterTS, blockDuration: nil)
          }
        default:
          switch context {
          case .info:
            if id == 0x2AD7_B1 { timestampScale = Double(uint(body, bodyEnd)) }
          case .track(let key):
            readTrackField(id, body, bodyEnd, key: key)
          default:
            break
          }
        }
        if size == nil { break }
        pos = bodyEnd
      }
    }

    private func isCluster(_ context: Context) -> Bool {
      if case .cluster = context { return true }
      return false
    }
    private func isBlockGroup(_ context: Context) -> Bool {
      if case .blockGroup = context { return true }
      return false
    }

    private func readTrackField(_ id: UInt64, _ body: Int, _ end: Int, key: Int) {
      guard var track = tracks[key] else { return }
      switch id {
      case 0xD7: track.number = Int(uint(body, end))
      case 0x83: track.type = Int(uint(body, end))
      case 0x86:
        let codec = text(body,end)
        track.codec = codec.hasPrefix("A_AAC/") ? "A_AAC" : codec
      case 0x63A2: track.codecPrivate = data.subdata(in: body..<end)
      case 0x536E: track.title = String(text(body,end).prefix(100))
      case 0xB9: track.enabled = uint(body,end) != 0
      case 0x88: track.defaultTrack = uint(body,end) != 0
      case 0x22B5_9C: if track.language == "und" { track.language = text(body,end) }
      case 0x22B5_9D: track.language = text(body,end)
      case 0xB0: track.width = Int(uint(body, end))
      case 0xBA: track.height = Int(uint(body, end))
      case 0x54B0: track.displayWidth = Int(uint(body, end))
      case 0x54BA: track.displayHeight = Int(uint(body, end))
      case 0xB5: track.sampleRate = float(body, end)
      case 0x9F: track.channels = Int(uint(body, end))
      case 0x23E3_83: track.defaultDuration = Double(uint(body, end)) / 1_000_000_000
      case 0x5034: track.compressed = true  // ContentCompression
      case 0x54AA: track.cropBottom = Int(uint(body, end))
      case 0x54BB: track.cropTop = Int(uint(body, end))
      case 0x54CC: track.cropLeft = Int(uint(body, end))
      case 0x54DD: track.cropRight = Int(uint(body, end))
      case 0x55B1: track.colorMatrix = Int(uint(body, end))
      case 0x55B2: track.bitsPerChannel = Int(uint(body, end))
      case 0x55B9: track.colorRange = Int(uint(body, end))
      case 0x55BA: track.colorTransfer = Int(uint(body, end))
      case 0x55BB: track.colorPrimaries = Int(uint(body, end))
      case 0x55BC: track.maxCLL = Int(uint(body, end))
      case 0x55BD: track.maxFALL = Int(uint(body, end))
      case 0x55D1, 0x55D2, 0x55D3, 0x55D4, 0x55D5, 0x55D6:
        // Mastering primaries R,G,B x/y in element order.
        let value = float(body, end)
        let index = Int(id - 0x55D1)
        while track.masteringPrimaries.count <= index / 2 {
          track.masteringPrimaries.append((0, 0))
        }
        if index % 2 == 0 { track.masteringPrimaries[index / 2].0 = value }
        else { track.masteringPrimaries[index / 2].1 = value }
      case 0x55D7:
        track.masteringWhite = (float(body, end), track.masteringWhite?.1 ?? 0)
      case 0x55D8:
        track.masteringWhite = (track.masteringWhite?.0 ?? 0, float(body, end))
      case 0x55D9: track.masteringMaxLuminance = float(body, end)
      case 0x55DA: track.masteringMinLuminance = float(body, end)
      default: break
      }
      tracks[key] = track
    }

    private func parseBlockGroup(_ start: Int, _ end: Int, clusterTS: UInt64) throws {
      var pos = start
      var blockRange: (Int, Int)?
      var durationTicks: UInt64?
      var reference = false
      while pos < end {
        try Task.checkCancellation()
        let (id, size, body) = try header(pos, end)
        let bodyEnd = size.map { min(end, body + $0) } ?? end
        if id == 0xA1 { blockRange = (body, bodyEnd) }
        if id == 0x9B { durationTicks = uint(body, bodyEnd) }
        if id == 0xFB { reference = true }
        if size == nil { break }
        pos = bodyEnd
      }
      if let (body, bodyEnd) = blockRange {
        let seconds = durationTicks.map { Double($0) * timestampScale / 1_000_000_000 }
        try block(body, bodyEnd, clusterTS: clusterTS, blockDuration: seconds, independent: !reference)
      }
    }

    private func block(_ start: Int, _ end: Int, clusterTS: UInt64, blockDuration: Double?, independent:Bool? = nil) throws {
      var pos = start
      guard pos < end else { throw Issue.corrupt }
      var length = 1
      while length <= 8 && data[pos] & (0x80 >> (length - 1)) == 0 { length += 1 }
      guard length <= 8, pos + length + 3 <= end else { throw Issue.corrupt }
      var trackNumber = 0
      for i in 0..<length { trackNumber = trackNumber << 8 | Int(data[pos + i]) }
      trackNumber &= (1 << (7 * length)) - 1
      pos += length
      let timecode = Int16(bitPattern: UInt16(data[pos]) << 8 | UInt16(data[pos + 1]))
      pos += 2
      let flags = data[pos]
      pos += 1
      guard let track = tracks[trackNumber], track.enabled, !track.compressed else { return }
      if track.type == 2 && !MatroskaRemux.audioCodecs.contains(track.codec) { return }
      if track.type == 17 && !MatroskaRemux.textCodecs.contains(track.codec) { return }
      let keyframe = independent ?? (flags & 0x80 != 0)
      let lacing = (flags >> 1) & 0x3
      let pts = (Double(clusterTS) + Double(timecode)) * timestampScale / 1_000_000_000
      var frames: [(offset: Int, size: Int)] = []
      if lacing == 0 {
        frames = [(pos, end - pos)]
      } else {
        guard pos < end else { throw Issue.corrupt }
        let count = Int(data[pos]) + 1
        pos += 1
        var sizes: [Int] = []
        switch lacing {
        case 1:  // Xiph
          for _ in 0..<(count - 1) {
            var size = 0
            while pos < end {
              let value = Int(data[pos])
              pos += 1
              size += value
              if value < 255 { break }
            }
            sizes.append(size)
          }
        case 2:  // fixed
          let size = (end - pos) / count
          sizes = Array(repeating: size, count: count - 1)
        default:  // EBML
          func vint(signed: Bool) throws -> Int {
            guard pos < end else { throw Issue.corrupt }
            var len = 1
            while len <= 8 && data[pos] & (0x80 >> (len - 1)) == 0 { len += 1 }
            guard len <= 8, pos + len <= end else { throw Issue.corrupt }
            var raw = 0
            for i in 0..<len { raw = raw << 8 | Int(data[pos + i]) }
            raw &= (1 << (7 * len)) - 1
            pos += len
            if signed { raw -= (1 << (7 * len - 1)) - 1 }
            return raw
          }
          var current = try vint(signed: false)
          sizes.append(current)
          for _ in 0..<max(0, count - 2) {
            current += try vint(signed: true)
            sizes.append(current)
          }
        }
        var offset = pos
        for size in sizes {
          guard size >= 0, size <= end-offset else { throw Issue.corrupt }
          frames.append((offset, size))
          offset += size
        }
        frames.append((offset, end - offset))
      }
      var frameDuration = track.defaultDuration
      if frames.count > 1, frameDuration <= 0 {
        if let blockDuration, blockDuration > 0 { frameDuration = blockDuration / Double(frames.count) }
        else if track.type == 2 && track.sampleRate > 0 {
          let count = track.codec == "A_AAC" ? 1024 : track.codec == "A_MPEG/L3" ? 1152 : 1536
          frameDuration = Double(count) / track.sampleRate
        }
      }
      for (index, frame) in frames.enumerated() where frame.size > 0 && frame.offset + frame.size <= end {
        samples[trackNumber, default: []].append(
          Sample(
            offset: frame.offset, size: frame.size,
            pts: pts + Double(index) * frameDuration,
            keyframe: keyframe && index == 0,
            blockDuration: frames.count == 1 ? blockDuration : nil))
      }
    }
  }

  // MARK: - MP4 writing

  private static func box(_ type: String, _ payload: Data) -> Data {
    var out = Data()
    out.appendU32(UInt32(8 + payload.count))
    out.append(Data(type.utf8))
    out.append(payload)
    return out
  }

  private static func fullBox(_ type: String, _ flags: UInt32, _ payload: Data) -> Data {
    var body = Data()
    body.appendU32(flags)
    body.append(payload)
    return box(type, body)
  }

  private static func languageCode(_ language: String) -> UInt16 {
    let map = [
      "lt": "lit", "en": "eng", "ru": "rus", "de": "deu", "fr": "fra",
      "es": "spa", "pl": "pol", "lv": "lav", "et": "est", "uk": "ukr",
    ]
    var code = map[String(language.prefix(2)).lowercased()]
      ?? String(language.prefix(3)).lowercased()
    if code.count < 3 { code = String((code + "und").prefix(3)) }
    var value: UInt16 = 0
    for scalar in code.unicodeScalars.prefix(3) {
      value = value << 5 | UInt16(max(0, Int(scalar.value) - 0x60) & 0x1F)
    }
    return value
  }

  private static func esds(_ privateData: Data, video: Bool = false, esID: Int = 1, bitrate: Int = 0) -> Data {
    func descriptor(_ tag:UInt8,_ body:Data) -> Data {
      // Expanded 4-byte descriptor lengths, as ISO/ffmpeg write them;
      // compact lengths plus zero bitrates below left AVPlayer with
      // an item that never became ready on the virtual MP4.
      var n = body.count
      var length: [UInt8] = []
      for _ in 0..<4 {
        length.insert(UInt8(n & 127) | (length.isEmpty ? 0 : 128), at:0)
        n >>= 7
      }
      return Data([tag]+length) + body
    }
    var config = Data(video ? [0x20,0x11] : [0x40,0x15])
    config.append(Data(count:3))  // bufferSizeDB
    var rates = Data()
    // Actual track bitrate for both, as reference files write;
    // invented 256k/128k on a 36k mono track is another mismatch.
    let rate = bitrate > 0 ? bitrate : (video ? 2_000_000 : 128_000)
    rates.appendU32(UInt32(clamping: rate))  // maxBitrate
    rates.appendU32(UInt32(clamping: rate))  // avgBitrate
    config.append(rates)
    config.append(descriptor(5,privateData))
    let stream = Data([UInt8((esID >> 8) & 0xFF), UInt8(esID & 0xFF), 0]) + descriptor(4,config) + descriptor(6,Data([2]))
    return fullBox("esds",0,descriptor(3,stream))
  }

  private static func dac3(_ frame: Data) -> Data {
    guard frame.count >= 8, frame[0] == 0x0B, frame[1] == 0x77 else {
      return box("dac3", Data(count: 3))
    }
    let bits = (4..<8).map { String(frame[$0], radix: 2).padded(to: 8) }.joined()
    func field(_ start: Int, _ count: Int) -> Int {
      Int(bits.dropFirst(start).prefix(count), radix: 2) ?? 0
    }
    let fscod = field(0, 2)
    let frmsizecod = field(2, 6)
    let bsid = field(8, 5)
    let bsmod = field(13, 3)
    let acmod = field(16, 3)
    var index = 19
    if acmod & 1 != 0 && acmod != 1 { index += 2 }
    if acmod & 4 != 0 { index += 2 }
    if acmod == 2 { index += 2 }
    let lfeon = index < bits.count ? field(index, 1) : 0
    let value = fscod << 30 | bsid << 25 | bsmod << 22 | acmod << 19
      | lfeon << 18 | (frmsizecod >> 1) << 13
    var body = Data()
    body.appendU32(UInt32(value))
    return box("dac3", body.prefix(3))
  }

  private static func dec3(_ frame: Data, sampleRate: Int) -> Data {
    guard frame.count >= 8, frame[0] == 0x0B, frame[1] == 0x77 else {
      return box("dec3", Data(count: 4))
    }
    let bits = (2..<8).map { String(frame[$0], radix: 2).padded(to: 8) }.joined()
    func field(_ start: Int, _ count: Int) -> Int {
      Int(bits.dropFirst(start).prefix(count), radix: 2) ?? 0
    }
    let frameSize = field(5, 11)
    let fscod = field(16, 2)
    let numBlocksCode = field(18, 2)
    let acmod = field(20, 3)
    let lfeon = field(23, 1)
    let bsid = field(24, 5)
    let frameBytes = (frameSize + 1) * 2
    let sampleCount = [1, 2, 3, 6][min(numBlocksCode, 3)] * 256
    let dataRate = sampleCount > 0 ? frameBytes * 8 * sampleRate / sampleCount / 1000 : 0
    var out: [Int] = []
    func put(_ value: Int, _ count: Int) {
      for i in stride(from: count - 1, through: 0, by: -1) { out.append(value >> i & 1) }
    }
    put(dataRate, 13); put(0, 3)
    put(fscod, 2); put(bsid, 5); put(0, 1); put(0, 1); put(0, 3)
    put(acmod, 3); put(lfeon, 1); put(0, 3); put(0, 4); put(0, 1)
    while out.count % 8 != 0 { out.append(0) }
    var body = Data()
    for start in stride(from: 0, to: out.count, by: 8) {
      var byte = 0
      for bit in out[start..<(start + 8)] { byte = byte << 1 | bit }
      body.append(UInt8(byte))
    }
    return box("dec3", body)
  }

  private static func btrt(_ maxBitrate: Int, _ avgBitrate: Int) -> Data {
    var body = Data()
    body.appendU32(0)
    body.appendU32(UInt32(clamping: maxBitrate))
    body.appendU32(UInt32(clamping: avgBitrate))
    return box("btrt", body)
  }

  private static func sampleEntry(_ track: Track, firstFrame: Data, esID: Int = 1,
                                  bitrate: Int = 0) throws -> Data {
    switch track.type {
    case 1:
      let isAVC = track.codec == "V_MPEG4/ISO/AVC"
      var entry = Data(count: 6)
      entry.appendU16(1)
      entry.append(Data(count: 16))
      entry.appendU16(UInt16(track.width > 0 ? track.width : track.displayWidth))
      entry.appendU16(UInt16(track.height > 0 ? track.height : track.displayHeight))
      entry.appendU32(0x0048_0000)
      entry.appendU32(0x0048_0000)
      entry.appendU32(0)
      entry.appendU16(1)
      entry.append(Data(count: 32))
      entry.appendU16(0x18)
      entry.appendU16(0xFFFF)
      if track.codec == "V_MPEG4/ISO/ASP" {
        entry.append(esds(track.codecPrivate,video:true,esID:esID,bitrate:bitrate))
        entry.append(btrt(bitrate > 0 ? bitrate : 4_000_000, bitrate > 0 ? bitrate : 2_000_000))
        return box("mp4v",entry)
      }
      entry.append(box(isAVC ? "avcC" : "hvcC", track.codecPrivate))
      // Colour description: without colr/mdcv/clli a TV decoder treats
      // 10-bit BT.2020/HDR samples as 8-bit BT.709 and shows green,
      // shifted video even though the phone renders it correctly.
      if let primaries = track.colorPrimaries, let transfer = track.colorTransfer,
         let matrix = track.colorMatrix {
        var colr = Data("nclc".utf8)
        colr.appendU16(UInt16(clamping: primaries))
        colr.appendU16(UInt16(clamping: transfer))
        colr.appendU16(UInt16(clamping: matrix))
        entry.append(box("colr", colr))
      }
      if track.masteringPrimaries.count == 3, let white = track.masteringWhite,
         let maxLum = track.masteringMaxLuminance, let minLum = track.masteringMinLuminance {
        var mdcv = Data()
        for point in track.masteringPrimaries {
          mdcv.appendU16(UInt16(clamping: Int((point.0 * 50000).rounded())))
          mdcv.appendU16(UInt16(clamping: Int((point.1 * 50000).rounded())))
        }
        mdcv.appendU16(UInt16(clamping: Int((white.0 * 50000).rounded())))
        mdcv.appendU16(UInt16(clamping: Int((white.1 * 50000).rounded())))
        mdcv.appendU32(UInt32(clamping: Int((maxLum * 10000).rounded())))
        mdcv.appendU32(UInt32(clamping: Int((minLum * 10000).rounded())))
        entry.append(box("mdcv", mdcv))
      }
      if let cll = track.maxCLL, let fall = track.maxFALL {
        var clli = Data()
        clli.appendU16(UInt16(clamping: cll))
        clli.appendU16(UInt16(clamping: fall))
        entry.append(box("clli", clli))
      }
      if track.width > 0, track.height > 0 {
        // pasp always, as ffmpeg/AVFoundation reference files carry it;
        // square pixels are 1:1 when display size matches coded size.
        let displayW = track.displayWidth > 0 ? track.displayWidth : track.width
        let displayH = track.displayHeight > 0 ? track.displayHeight : track.height
        var num = displayW * track.height
        var den = displayH * track.width
        var a = num, b = den
        while b != 0 { (a, b) = (b, a % b) }
        if a > 1 { num /= a; den /= a }
        var pasp = Data()
        pasp.appendU32(UInt32(clamping: num))
        pasp.appendU32(UInt32(clamping: den))
        entry.append(box("pasp", pasp))
      }
      if track.cropTop + track.cropBottom + track.cropLeft + track.cropRight > 0,
         track.width > track.cropLeft + track.cropRight,
         track.height > track.cropTop + track.cropBottom {
        var clap = Data()
        clap.appendU32(UInt32(track.width - track.cropLeft - track.cropRight)); clap.appendU32(1)
        clap.appendU32(UInt32(track.height - track.cropTop - track.cropBottom)); clap.appendU32(1)
        clap.appendU32(UInt32(bitPattern: Int32(track.cropRight - track.cropLeft))); clap.appendU32(2)
        clap.appendU32(UInt32(bitPattern: Int32(track.cropBottom - track.cropTop))); clap.appendU32(2)
        entry.append(box("clap", clap))
      }
      entry.append(btrt(bitrate > 0 ? bitrate : 4_000_000, bitrate > 0 ? bitrate : 2_000_000))
      return box(isAVC ? "avc1" : "hvc1", entry)
    case 2:
      var entry = Data(count: 6)
      entry.appendU16(1)
      entry.append(Data(count: 8))
      entry.appendU16(UInt16(min(max(track.channels, 1), 8)))
      entry.appendU16(16)
      entry.appendU16(0)
      entry.appendU16(0)
      entry.appendU32(UInt32(track.sampleRate > 0 ? Int(track.sampleRate) : 48000) << 16)
      switch track.codec {
      case "A_AAC":
        entry.append(esds(track.codecPrivate.isEmpty ? Data([0x11, 0x90]) : track.codecPrivate, esID: esID, bitrate: bitrate))
        entry.append(btrt(bitrate > 0 ? bitrate : 256_000, bitrate > 0 ? bitrate : 128_000))
        return box("mp4a", entry)
      case "A_AC3":
        entry.append(dac3(firstFrame))
        entry.append(btrt(bitrate > 0 ? bitrate : 448_000, bitrate > 0 ? bitrate : 448_000))
        return box("ac-3", entry)
      case "A_EAC3":
        entry.append(dec3(firstFrame, sampleRate: Int(track.sampleRate > 0 ? track.sampleRate : 48000)))
        entry.append(btrt(bitrate > 0 ? bitrate : 768_000, bitrate > 0 ? bitrate : 768_000))
        return box("ec-3", entry)
      case "A_MPEG/L3":
        entry.append(btrt(bitrate > 0 ? bitrate : 320_000, bitrate > 0 ? bitrate : 192_000))
        return box(".mp3", entry)
      default:
        throw Issue.unsupported
      }
    default:  // tx3g text
      var entry = Data(count: 6)
      entry.appendU16(1)
      entry.appendU32(0)
      entry.append(Data([0, 0]))
      entry.append(Data(count: 4))
      entry.append(Data(count: 8))
      entry.appendU16(1)
      entry.append(Data([0, 18]))
      entry.append(Data([0xFF, 0xFF, 0xFF, 0xFF]))
      entry.append(Data([0]))
      return box("tx3g", entry)
    }
  }

  private static let audioCodecs: Set<String> = ["A_AAC","A_AC3","A_EAC3","A_MPEG/L3"]
  private static let textCodecs: Set<String> = ["S_TEXT/UTF8","S_TEXT/ASS","S_TEXT/SSA"]

  static func index(_ input:URL, directory:URL? = nil, progress: (@Sendable (Double) -> Void)? = nil) throws -> VirtualMovie {
    #if canImport(Darwin)
    let access = input.startAccessingSecurityScopedResource()
    defer { if access { input.stopAccessingSecurityScopedResource() } }
    #endif
    try Task.checkCancellation()
    let cache = MovieIndex(input,directory:directory)
    if let previous = cache?.load(input) {
      try Task.checkCancellation()
      return previous
    }
    try Task.checkCancellation()
    progress?(0)
    let movie = try build(input,progress:progress)
    try Task.checkCancellation()
    // A read-only or full disk must not prevent playback.
    try? cache?.save(movie,for:input)
    try Task.checkCancellation()
    progress?(1)
    return movie
  }

  private static func build(_ input:URL,progress:(@Sendable (Double) -> Void)?) throws -> VirtualMovie {
    let storage:MovieBytes
    let aviFile = input.pathExtension.lowercased() == "avi"
    if aviFile { storage = MovieBytes(try Data(contentsOf:input,options:.alwaysMapped)) }
    else { storage = try MovieBytes(file:input) }
    let data = IndexCursor(storage)
    let parser = Parser(data)
    parser.progress = progress
    if let bytes = storage.memory {
      var avi = AVI(bytes)
      try avi.parse(parser)
    } else {
      try parser.parse()
    }
    try Task.checkCancellation()
    progress?(0.86)

    let supportedVideo: Set<String> = ["V_MPEG4/ISO/AVC", "V_MPEGH/ISO/HEVC", "V_MPEG4/ISO/ASP"]
    let supportedAudio = audioCodecs
    let supportedSubs = textCodecs
    let all = parser.tracks.values.filter(\.enabled).sorted { $0.number < $1.number }
    guard let video = all.first(where: {
      $0.type == 1 && supportedVideo.contains($0.codec) && !(parser.samples[$0.number]?.isEmpty ?? true)
    }) else { throw Issue.unsupported }
    let audios = all.filter {
      $0.type == 2 && supportedAudio.contains($0.codec) && !(parser.samples[$0.number]?.isEmpty ?? true)
    }
    if all.contains(where: { $0.type == 2 }) && audios.isEmpty { throw Issue.unsupported }
    let subtitles = all.filter {
      $0.type == 17 && supportedSubs.contains($0.codec) && !$0.compressed
        && !(parser.samples[$0.number]?.isEmpty ?? true)
    }
    // ISO BMFF alternate groups are critical. Independent, enabled audio tracks
    // are mixed by the player and a language switch can leave both audible.
    let preferred = audios.first {
      let lang = $0.language.lowercased().split(separator:"-").first
      return lang == "lit" || lang == "lt"
    } ?? audios.first(where:{ $0.defaultTrack }) ?? audios.first
    var chosen = [video] + audios + subtitles
    var trackSamples: [[Sample]] = chosen.map { parser.samples.removeValue(forKey:$0.number) ?? [] }
    parser.samples.removeAll()

    let minPTS = trackSamples.compactMap { $0.lazy.map(\.pts).min() }.min() ?? 0
    for index in chosen.indices {
      try Task.checkCancellation()
      var track = chosen[index]
      var list = trackSamples[index]
      trackSamples[index] = []
      for i in list.indices {
        if i & 0x3fff == 0 { try Task.checkCancellation() }
        list[i].pts -= minPTS
      }
      if track.type == 17 {
        for i in list.indices {
          var raw = String(
            decoding: data[list[i].offset..<(list[i].offset + list[i].size)], as: UTF8.self)
          if track.codec.contains("ASS") || track.codec.contains("SSA") {
            let parts = raw.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            if parts.count > 8 { raw = String(parts[8]) }
            raw = raw.replacingOccurrences(of: "\\N", with: "\n")
            raw = raw.replacingOccurrences(
              of: "\\{[^}]*\\}", with: "", options: .regularExpression)
          }
          let bytes = Data(raw.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
          var payload = Data()
          payload.appendU16(UInt16(min(bytes.count, 0xFFFF)))
          payload.append(bytes.prefix(0xFFFF))
          list[i].payload = payload
          list[i].size = payload.count
        }
      }
      guard track.sampleRate.isFinite, (0...384000).contains(track.sampleRate), 
            [track.width,track.height,track.displayWidth,track.displayHeight].allSatisfy({ (0...65535).contains($0) }),
            list.allSatisfy({ $0.pts.isFinite && $0.pts >= 0 && $0.pts <= 4_294_966 }) else { throw Issue.corrupt }
      track.startOffset = list.map(\.pts).min() ?? 0
      track.timescale = track.type == 1 ? 90000
        : track.type == 2 ? Int(track.sampleRate > 0 ? track.sampleRate : 48000) : 1000
      for i in list.indices {
        list[i].ptsTS = Int((list[i].pts * Double(track.timescale)).rounded())
      }
      // Constant-rate timing grid. Container timestamps are rounded
      // to milliseconds, so deriving stts deltas from them gives AAC
      // frames alternating 1008/1056 samples at 48 kHz instead of
      // the fixed 1024 every AAC frame decodes to (video likewise
      // 6030/5940 instead of 6000 at 15 fps). ffmpeg tolerates that;
      // AVPlayer got the whole virtual MP4, tracks loaded, then the
      // item stayed unknown forever and never advanced. Snap decode
      // timing to the nominal frame duration; presentation offsets
      // stay in ctts.
      let samplesPerFrame = track.type == 2
        ? (track.codec == "A_AAC" ? 1024
           : track.codec == "A_MPEG/L3" ? 1152 : 1536) : 0
      let nominal = samplesPerFrame > 0 ? samplesPerFrame
        : track.defaultDuration > 0
          ? max(1, Int((track.defaultDuration * Double(track.timescale)).rounded()))
          : 0
      if nominal > 0, !list.isEmpty {
        if track.type == 2 {
          // Audio presentation is the same grid (plus start offset):
          // drop the millisecond jitter from ptsTS entirely.
          let start = list[0].ptsTS
          for i in list.indices { list[i].ptsTS = start + i * nominal }
        } else if track.type == 1 {
          // Video presentation on the same grid by presentation rank
          // (B-frame reorder preserved): millisecond jitter otherwise
          // becomes a 90-entry ctts with oscillating offsets, unlike
          // reference files where ctts is absent or constant.
          let start = list.map(\.ptsTS).min() ?? 0
          let rank = list.indices.sorted { list[$0].ptsTS < list[$1].ptsTS }
          for (position, i) in rank.enumerated() {
            list[i].ptsTS = start + position * nominal
          }
        }
        for i in list.indices {
          list[i].dts = i * nominal
          list[i].duration = nominal
        }
        // Normalize presentation to the decode grid: subtract the
        // smallest ctts offset so min(ctts) == 0. Shifting pts up
        // instead left a constant ctts (1890 at 90 kHz for a 21 ms
        // start) AND an elst media_time of the same 1890 — the
        // start offset counted twice, unlike reference files where
        // ctts is absent and elst media_time is 0 with only the
        // empty edit carrying the 21 ms. AVPlayerItem stayed
        // unknown forever on that combination (run 13, file://).
        // The empty edit below carries track.startOffset instead.
        let cttsBase = list.map { $0.ptsTS - $0.dts }.min() ?? 0
        if cttsBase != 0 {
          for i in list.indices { list[i].ptsTS -= cttsBase }
        }
      } else {
        let sortedPTS = list.map(\.ptsTS).sorted()
        var shift = 0
        for i in list.indices { shift = max(shift, sortedPTS[i] - list[i].ptsTS) }
        for i in list.indices {
          list[i].dts = max(0, sortedPTS[i] - shift - (sortedPTS.first ?? 0))
        }
        for i in list.indices {
          if let blockDuration = list[i].blockDuration, blockDuration > 0 {
            list[i].duration = max(1, Int((blockDuration * Double(track.timescale)).rounded()))
          } else if i + 1 < list.count {
            list[i].duration = max(1, list[i + 1].dts - list[i].dts)
          } else if list.count > 1 {
            list[i].duration = list[list.count - 2].duration
          } else {
            list[i].duration = track.timescale
          }
        }
      }
      track.durationTS = list.map { $0.dts + $0.duration }.max() ?? 0
      track.presentationTS = list.map { $0.ptsTS + $0.duration }.max() ?? track.durationTS
      chosen[index] = track
      trackSamples[index] = list
    }
    let duration = chosen.map { $0.startOffset + Double($0.presentationTS) / Double($0.timescale) }.max() ?? 0
    guard duration.isFinite, duration > 0, duration < 4_294_967, chosen.allSatisfy({ $0.durationTS >= 0 && $0.durationTS <= Int(UInt32.max) }) else { throw Issue.corrupt }

    progress?(0.91)
    // Per-track decode-order chunks (~1s), interleaved across tracks by time.
    var chunks: [(track: Int, samples: [Int])] = []
    for index in chosen.indices {
      try Task.checkCancellation()
      var current: [Int] = []
      var currentSize = 0
      var currentStart = 0.0
      for (sampleIndex, sample) in trackSamples[index].enumerated() {
        if !current.isEmpty && (sample.pts - currentStart >= 1.0 || currentSize + sample.size > 1_048_576) {
          chunks.append((index, current))
          current = []
          currentSize = 0
        }
        if current.isEmpty { currentStart = sample.pts }
        current.append(sampleIndex)
        currentSize += sample.size
      }
      if !current.isEmpty { chunks.append((index, current)) }
    }
    chunks.sort {
      trackSamples[$0.track][$0.samples[0]].pts < trackSamples[$1.track][$1.samples[0]].pts
    }
    let mdatSize = trackSamples.reduce(0) { total, list in total + list.reduce(0) { $0 + $1.size } }

    func buildMoov(mdatStart: Int) throws -> Data {
      var chunkOffsets: [Int: Int] = [:]
      var offset = mdatStart
      for (chunkIndex, chunk) in chunks.enumerated() {
        chunkOffsets[chunkIndex] = offset
        for sampleIndex in chunk.samples {
          offset += trackSamples[chunk.track][sampleIndex].size
        }
      }
      var mvhd = Data()
      mvhd.appendU32(0); mvhd.appendU32(0)
      mvhd.appendU32(1000)
      mvhd.appendU32(UInt32((duration * 1000).rounded()))
      mvhd.appendU32(0x0001_0000)
      mvhd.appendU16(0x0100)
      mvhd.appendU16(0)
      mvhd.append(Data(count: 8))
      for value in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] as [UInt32] {
        mvhd.appendU32(value)
      }
      mvhd.append(Data(count: 24))
      mvhd.appendU32(UInt32(chosen.count + 1))

      var traks = Data()
      for index in chosen.indices {
      try Task.checkCancellation()
        let track = chosen[index]
        let list = trackSamples[index]
        let width = track.type == 1
          ? (track.displayWidth > 0 ? track.displayWidth : track.width) : 0
        let height = track.type == 1
          ? (track.displayHeight > 0 ? track.displayHeight : track.height) : 0
        // Edit list as in reference files: empty edit for the first
        // presentation offset, then the media segment. Without edts
        // AVPlayer left the virtual-MP4 item unknown forever.
        let firstPTS = list.map(\.ptsTS).min() ?? 0
        // Empty edit carries the presentation start; media_time is
        // the first presentation timestamp on the normalized grid
        // (0 unless B-frame reorder pushes it out).
        let startMs = Int((track.startOffset * 1000).rounded())
        let presentationEnd = list.map { $0.ptsTS + $0.duration }.max() ?? track.durationTS
        let segmentMs = max(0, Int((Double(presentationEnd - firstPTS) * 1000
          / Double(track.timescale)).rounded()))
        var elstBody = Data()
        if startMs > 0 {
          elstBody.appendU32(2)
          elstBody.appendU32(UInt32(startMs))
          elstBody.appendU32(0xFFFF_FFFF)
          elstBody.appendU32(0x0001_0000)
          elstBody.appendU32(UInt32(segmentMs))
          elstBody.appendU32(UInt32(clamping: firstPTS))
          elstBody.appendU32(0x0001_0000)
        } else {
          elstBody.appendU32(1)
          elstBody.appendU32(UInt32(segmentMs))
          elstBody.appendU32(0)
          elstBody.appendU32(0x0001_0000)
        }
        let edts = box("edts", fullBox("elst", 0, elstBody))
        var tkhd = Data()
        tkhd.appendU32(0); tkhd.appendU32(0)
        tkhd.appendU32(UInt32(index + 1))
        tkhd.appendU32(0)
        tkhd.appendU32(UInt32(startMs + segmentMs))
        tkhd.append(Data(count: 8))
        tkhd.appendU16(0)
        tkhd.appendU16(track.type == 2 ? 1 : (track.type == 17 ? 2 : 0))
        tkhd.appendU16(track.type == 2 ? 0x0100 : 0)
        tkhd.appendU16(0)
        for value in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] as [UInt32] {
          tkhd.appendU32(value)
        }
        tkhd.appendU32(UInt32(width) << 16)
        tkhd.appendU32(UInt32(height) << 16)

        var mdhd = Data()
        mdhd.appendU32(0); mdhd.appendU32(0)
        mdhd.appendU32(UInt32(track.timescale))
        mdhd.appendU32(UInt32(track.durationTS))
        mdhd.appendU16(languageCode(track.language))
        mdhd.appendU16(0)

        var hdlr = Data()
        hdlr.appendU32(0)
        hdlr.append(Data((track.type == 1 ? "vide" : track.type == 2 ? "soun" : "text").utf8))
        hdlr.append(Data(count: 12))
        hdlr.append(Data(
          (track.type == 1 ? "VideoHandler" : track.type == 2 ? "SoundHandler" : "SubtitleHandler")
            .utf8))
        hdlr.append(Data([0]))

        let mediaHeader: Data
        if track.type == 1 {
          var body = Data()
          body.appendU16(0); body.appendU16(0); body.appendU16(0); body.appendU16(0)
          mediaHeader = fullBox("vmhd", 1, body)
        } else if track.type == 2 {
          var body = Data()
          body.appendU16(0); body.appendU16(0)
          mediaHeader = fullBox("smhd", 0, body)
        } else {
          mediaHeader = fullBox("nmhd", 0, Data())
        }
        var dref = Data()
        dref.appendU32(1)
        dref.append(fullBox("url ", 1, Data()))
        let dinf = box("dinf", fullBox("dref", 0, dref))

        let first = list.first.map {
          data.subdata(in: $0.offset..<min(data.count, $0.offset + min($0.size,16)))
        } ?? Data()
        var stsd = Data()
        stsd.appendU32(1)
        let trackBytes = list.reduce(0) { $0 + $1.size }
        let bitrate = track.durationTS > 0
          ? Int(Double(trackBytes) * 8 * Double(track.timescale) / Double(track.durationTS)) : 0
        stsd.append(try sampleEntry(track, firstFrame: first, esID: index + 1, bitrate: bitrate))

        func runs(_ values: [Int]) -> [(Int, Int)] {
          var result: [(Int, Int)] = []
          for value in values {
            if result.last?.1 == value {
              result[result.count - 1].0 += 1
            } else {
              result.append((1, value))
            }
          }
          return result
        }
        var stts = Data()
        let sttsRuns = runs(list.map(\.duration))
        stts.appendU32(UInt32(sttsRuns.count))
        for (count, delta) in sttsRuns {
          stts.appendU32(UInt32(count))
          stts.appendU32(UInt32(delta))
        }
        var ctts = Data()
        let offsets = list.map { $0.ptsTS - $0.dts }
        if offsets.contains(where: { $0 != 0 }) {
          let cttsRuns = runs(offsets)
          var body = Data()
          body.appendU32(UInt32(cttsRuns.count))
          for (count, offset) in cttsRuns {
            body.appendU32(UInt32(count))
            body.appendU32(UInt32(bitPattern: Int32(offset)))
          }
          ctts = fullBox("ctts", 0, body)
        }
        var stss = Data()
        let keys = list.indices.filter { list[$0].keyframe }.map { $0 + 1 }
        if track.type == 1 && !keys.isEmpty && keys.count < list.count {
          var body = Data()
          body.appendU32(UInt32(keys.count))
          for key in keys { body.appendU32(UInt32(key)) }
          stss = fullBox("stss", 0, body)
        }
        let myChunks = chunks.enumerated().filter { $0.element.track == index }
        var stsc = Data()
        var stscRuns: [(Int, Int)] = []
        for (chunkPosition, entry) in myChunks.enumerated() {
          if stscRuns.last?.1 != entry.element.samples.count {
            stscRuns.append((chunkPosition + 1, entry.element.samples.count))
          }
        }
        stsc.appendU32(UInt32(stscRuns.count))
        for (firstChunk, perChunk) in stscRuns {
          stsc.appendU32(UInt32(firstChunk))
          stsc.appendU32(UInt32(perChunk))
          stsc.appendU32(1)
        }
        // stco when offsets fit, as reference files use; co64 only
        // for >4 GB virtual movies.
        let use64 = (chunkOffsets.values.max() ?? 0) > Int(UInt32.max)
        var chunkOffsetBox = Data()
        chunkOffsetBox.appendU32(UInt32(myChunks.count))
        for entry in myChunks {
          if use64 {
            chunkOffsetBox.appendU64(UInt64(chunkOffsets[entry.offset] ?? 0))
          } else {
            chunkOffsetBox.appendU32(UInt32(clamping: chunkOffsets[entry.offset] ?? 0))
          }
        }
        let chunkOffsetsBox = fullBox(use64 ? "co64" : "stco", 0, chunkOffsetBox)
        var roll = Data()
        if track.type == 2 {
          var sgpd = Data()
          sgpd.append(Data("roll".utf8))
          sgpd.appendU32(2)
          sgpd.appendU32(1)
          sgpd.appendU16(0xFFFF)
          var sbgp = Data()
          sbgp.append(Data("roll".utf8))
          sbgp.appendU32(1)
          sbgp.appendU32(UInt32(list.count))
          sbgp.appendU32(1)
          roll = fullBox("sgpd", 0x0100_0000, sgpd) + fullBox("sbgp", 0, sbgp)
        }
        var stsz = Data()
        stsz.appendU32(0)
        stsz.appendU32(UInt32(list.count))
        for sample in list { stsz.appendU32(UInt32(sample.size)) }

        let stbl = box(
          "stbl",
          fullBox("stsd", 0, stsd) + fullBox("stts", 0, stts) + stss + ctts
            + fullBox("stsc", 0, stsc) + fullBox("stsz", 0, stsz) + chunkOffsetsBox + roll)
        let minf = box("minf", mediaHeader + dinf + stbl)
        let mdia = box(
          "mdia", fullBox("mdhd", 0, mdhd) + fullBox("hdlr", 0, hdlr) + minf)
        let enabled = track.type == 1 || (track.type == 2 && track.number == preferred?.number)
        let name = track.title.isEmpty ? Data() : box("udta",box("name",Data(track.title.utf8)))
        traks.append(box("trak", fullBox("tkhd", enabled ? 3 : 2, tkhd) + edts + mdia + name))
      }
      return box("moov", fullBox("mvhd", 0, mvhd) + traks)
    }

    var ftyp = Data("isom".utf8)
    ftyp.appendU32(0x200)
    ftyp.append(Data((video.codec == "V_MPEGH/ISO/HEVC"
      ? "isomiso2hvc1mp41" : "isomiso2avc1mp41").utf8))
    let ftypBox = box("ftyp", ftyp)
    progress?(0.95)
    let moovSize = try buildMoov(mdatStart: 0).count
    let large = mdatSize + 8 > Int(UInt32.max)
    var header = ftypBox
    header.append(try buildMoov(mdatStart: ftypBox.count + moovSize + (large ? 16 : 8)))
    header.appendU32(large ? 1 : UInt32(mdatSize + 8))
    header.append(Data("mdat".utf8))
    if large { header.appendU64(UInt64(mdatSize + 16)) }
    guard !data.failed else { throw Issue.corrupt }
    progress?(0.98)
    var movie = VirtualMovie(header: header, data: storage, capacity: trackSamples.reduce(0) { $0 + $1.count })
    movie.duration = duration
    for chunk in chunks {
      try Task.checkCancellation()
      for index in chunk.samples {
        let sample = trackSamples[chunk.track][index]
        if let units = sample.units {
          for range in units {
            guard range.count <= Int(UInt32.max) else { throw Issue.corrupt }
            var prefix = Data()
            prefix.appendU32(UInt32(range.count))
            try movie.add(offset:0,size:4,payload:prefix)
            try movie.add(offset:range.lowerBound,size:range.count)
          }
        } else {
          try movie.add(offset:sample.offset, size:sample.size, payload:sample.payload)
        }
      }
    }
    guard movie.count == header.count + mdatSize else { throw Issue.corrupt }
    return movie
  }
}

extension Data {
  mutating func appendU16(_ value: UInt16) {
    append(UInt8(value >> 8))
    append(UInt8(value & 0xFF))
  }
  mutating func appendU32(_ value: UInt32) {
    append(UInt8(value >> 24 & 0xFF))
    append(UInt8(value >> 16 & 0xFF))
    append(UInt8(value >> 8 & 0xFF))
    append(UInt8(value & 0xFF))
  }
  mutating func appendU64(_ value: UInt64) {
    appendU32(UInt32(value >> 32))
    appendU32(UInt32(value & 0xFFFF_FFFF))
  }
}

extension String {
  func padded(to length: Int) -> String {
    count >= length ? self : String(repeating: "0", count: length - count) + self
  }
}

// RIFF chunks are read in place. No intermediate video or audio file is written.
// Convert Annex B framing to length prefixes using a handful of virtual extents.
extension MatroskaRemux {
  private struct AVI {
    let bytes: Data
    private var rates = [Int: Double]()
    private var counters = [Int: Int]()
    private var streams = 0
    private var sps = Data()
    private var pps = Data()
    private var hasAudio = false
    init(_ data:Data) { bytes = data }
    func short(_ p:Int) -> Int { Int(bytes[p]) | (Int(bytes[p+1]) << 8) }
    func word(_ p:Int) -> Int { short(p) | (short(p+2) << 16) }
    func code(_ p:Int) -> String { String(decoding:bytes[p..<(p+4)],as:UTF8.self) }
    func children(_ range:Range<Int>, _ handler:(String,Range<Int>) throws -> Void) throws {
      var cursor = range.lowerBound
      while cursor + 8 <= range.upperBound {
        try Task.checkCancellation()
        let n = word(cursor+4)
        let start = cursor+8, end = start+n
        guard end <= range.upperBound else { throw Issue.corrupt }
        try handler(code(cursor),start..<end)
        cursor = end + (n & 1)
      }
    }
    mutating func format(_ body:Range<Int>,_ parser:Parser) throws {
      streams += 1
      guard streams <= 100 else { throw Issue.corrupt }
      var info:Range<Int>?, fmt:Range<Int>?
      try children(body) { name, range in
        if name == "strh" { info = range }
        if name == "strf" { fmt = range }
      }
      guard let info,info.count >= 48,let fmt,fmt.count >= 16 else { return }
      let h = info.lowerBound, f = fmt.lowerBound
      let scale = word(h+20), rate = word(h+24)
      var track = Track()
      track.number = streams
      if code(h) == "vids",fmt.count >= 40 {
        guard scale > 0, rate > 0 else { throw Issue.corrupt }
        let codec = code(f+16).uppercased()
        if ["H264","X264","AVC1","DAVC"].contains(codec) { track.codec = "V_MPEG4/ISO/AVC" }
        else if ["XVID","DIVX","DX50","FMP4","MP4V"].contains(codec) { track.codec = "V_MPEG4/ISO/ASP" }
        else { return }
        track.type = 1
        track.width = word(f+4)
        track.height = word(f+8)
        track.defaultDuration = Double(scale) / Double(rate)
        guard (0.001...5).contains(track.defaultDuration) else { throw Issue.corrupt }
        rates[streams] = track.defaultDuration
        if fmt.count > 40 && fmt.count < 65576 {
          track.codecPrivate = bytes.subdata(in:(f+40)..<fmt.upperBound)
          if track.codec.hasSuffix("/AVC"), track.codecPrivate.first != 1 {
            _ = try nalUnits((f+40)..<fmt.upperBound)
            track.codecPrivate = Data()
          }
        }
      } else if code(h) == "auds" {
        hasAudio = true
        track.type = 2
        track.channels = short(f+2)
        track.sampleRate = Double(word(f+4))
        guard (8000...192000).contains(track.sampleRate) else { return }
        switch short(f) {
        case 0x55: track.codec = "A_MPEG/L3"
        case 0xff:
          track.codec = "A_AAC"
          if fmt.count >= 20, fmt.count <= 114 {
            track.codecPrivate = bytes.subdata(in:(f+18)..<fmt.upperBound)
          }
        case 0x2000: track.codec = "A_AC3"
        default: return
        }
        let samples = track.codec == "A_AC3" ? 1536 : track.codec == "A_AAC" ? 1024 : track.sampleRate >= 32000 ? 1152 : 576
        track.defaultDuration = Double(samples) / track.sampleRate
        rates[streams] = track.defaultDuration
      } else { return }
      parser.tracks[streams] = track
    }

    mutating func nalUnits(_ body:Range<Int>) throws -> [Range<Int>] {
      var list = [Range<Int>]()
      let marker = Data([0,0,1])
      var cursor = body.lowerBound
      while cursor + 3 <= body.upperBound,
            let match = bytes.range(of: marker, options: [], in:cursor..<body.upperBound) {
        if cursor != body.lowerBound {
          let end = match.lowerBound - (match.lowerBound > cursor && bytes[match.lowerBound-1] == 0 ? 1:0)
          if end > cursor { list.append(cursor..<end) }
        }
        guard list.count < 8192 else { throw Issue.corrupt }
        cursor = match.upperBound
      }
      if cursor > body.lowerBound && cursor < body.upperBound { list.append(cursor..<body.upperBound) }
      for part in list where part.count < 65536 {
        if bytes[part.lowerBound] & 31 == 7 { sps = bytes.subdata(in:part) }
        if bytes[part.lowerBound] & 31 == 8 { pps = bytes.subdata(in:part) }
      }
      return list
    }
    mutating func frames(_ range:Range<Int>,_ parser:Parser, depth:Int = 0) throws {
      guard depth < 8 else { throw Issue.corrupt }
      let view = self
      try view.children(range) { name,body in
        if name == "LIST",body.count >= 4,code(body.lowerBound) == "rec " {
          try frames((body.lowerBound+4)..<body.upperBound,parser,depth:depth+1)
          return
        }
        guard let n = Int(name.prefix(2)), n >= 0, n < 100 else { return }
        let key = n+1
        guard var track = parser.tracks[key],let step = rates[key] else { return }
        guard track.type == 1 ? ["db","dc"].contains(String(name.suffix(2))) : name.hasSuffix("wb") else { return }
        let index = counters[key,default:0]
        counters[key] = index+1
        guard !body.isEmpty else { return }
        var packet = Sample(offset:body.lowerBound,size:body.count,pts:Double(index)*step,keyframe:true)
        if track.type == 1 {
          if track.codec.hasSuffix("/AVC") {
            if track.codecPrivate.first == 1 && sps.isEmpty {
              guard body.count > 4 else { throw Issue.corrupt }
              packet.keyframe = index == 0 || bytes[body.lowerBound+4] & 31 == 5
            } else {
              let parts = try nalUnits(body)
              guard !parts.isEmpty else { throw Issue.unsupported }
              packet.units = parts
              packet.size = parts.reduce(0) { $0 + 4 + $1.count }
              packet.keyframe = parts.contains { bytes[$0.lowerBound] & 31 == 5 }
              if track.codecPrivate.isEmpty, sps.count >= 4,!pps.isEmpty {
                var config = Data([1,sps[1],sps[2],sps[3],255,225])
                config.appendU16(UInt16(sps.count)); config.append(sps); config.append(1)
                config.appendU16(UInt16(pps.count)); config.append(pps)
                track.codecPrivate = config
              }
            }
          } else {
            guard let vop = bytes.range(of:Data([0,0,1,0xb6]),options:[],in:body), vop.upperBound < body.upperBound
            else { return }
            if track.codecPrivate.isEmpty, vop.lowerBound > body.lowerBound, vop.lowerBound-body.lowerBound < 65536 {
              track.codecPrivate = bytes.subdata(in:body.lowerBound..<vop.lowerBound)
            }
            packet.keyframe = bytes[vop.upperBound] >> 6 == 0
          }
        } else if track.codec == "A_AAC",body.count >= 8, bytes[body.lowerBound] == 255,bytes[body.lowerBound+1] & 0xf6 == 0xf0 {
          let k = body.lowerBound
          let format = (Int(bytes[k+2] >> 6)+1)<<11 | (Int(bytes[k+2] >> 2 & 15)<<7) | (track.channels<<3)
          guard format < 65536 else { throw Issue.corrupt }
          track.codecPrivate = Data([UInt8(format>>8),UInt8(format&255)])
          let skip = bytes[k+1] & 1 == 1 ? 7:9
          guard skip < body.count else { throw Issue.corrupt }
          packet.offset += skip
          packet.size -= skip
        }
        parser.tracks[key] = track
        parser.samples[key,default:[]].append(packet)
      }
    }
    mutating func parse(_ parser:Parser) throws {
      guard bytes.count >= 12,code(0) == "RIFF",code(8) == "AVI " else { throw Issue.unsupported }
      let view = self
      try view.children(0..<bytes.count) { name,body in
        guard name == "RIFF",body.count >= 4, ["AVI ","AVIX"].contains(code(body.lowerBound)) else { return }
        try view.children((body.lowerBound+4)..<body.upperBound) { box,content in
          guard box == "LIST",content.count >= 4 else { return }
          let list = (content.lowerBound+4)..<content.upperBound
          if code(content.lowerBound) == "hdrl" {
            try view.children(list) { atom,window in
              if atom == "LIST",window.count >= 4,code(window.lowerBound) == "strl" {
                try format((window.lowerBound+4)..<window.upperBound,parser)
              }
            }
          } else if code(content.lowerBound) == "movi" { try frames(list,parser) }
        }
      }
      if hasAudio && !parser.tracks.values.contains(where:{ $0.type == 2 }) { throw Issue.unsupported }
      guard parser.tracks.values.contains(where:{ $0.type == 1 && !$0.codecPrivate.isEmpty }) else { throw Issue.unsupported }
    }
  }
}
