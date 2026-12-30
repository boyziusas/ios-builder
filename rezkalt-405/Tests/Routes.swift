#if os(macOS)
import AppKit
import AVFoundation
import Foundation

// macOS command-line diagnostic. Run against real public pages with one
// explicit selection each. Never log any media, cookies or temporary URLs.
@main
struct RouteCheck {
  @MainActor static func main() async {
    _ = NSApplication.shared
    let sample = Work(path:"/filmas/tt0013442",title:"Nosferatu",year:"1922",englishName:"Nosferatu",
                      runtime:94,imdbKey:"tt0013442",tmdbKey:"653")
    if let folder = ProcessInfo.processInfo.environment["RUNNER_TEMP"] {
      let asset = URL(fileURLWithPath:folder).appendingPathComponent("tracks.mp4")
      if FileManager.default.fileExists(atPath:asset.path) {
        do { print(try await decode(Stream(url:asset),prefix:"CONTROL MKV")) }
        catch { print("CONTROL MKV \(Problem.classify(error).rawValue)") }
      }
    }
    let alternate = Work(path:"/filmas/tt0017136",title:"Metropolis",year:"1927",englishName:"Metropolis",
                         runtime:153,imdbKey:"tt0017136",tmdbKey:"19")
    let servers = ViewingServer.native
    print("LIVE START targets=\(servers.count) auto=false")
    var verified = Set<ViewingServer>()
    var declined = Set<ViewingServer>()
    for work in [sample,alternate] {
      let allowed = servers.filter { !declined.contains($0) }
      print("SAMPLE \(work.title) year=\(work.year ?? "") count=\(allowed.count)")
      for start in stride(from:0,to:allowed.count,by:3) {
        await withTaskGroup(of:(ViewingServer,String).self) { jobs in
          for server in allowed.dropFirst(start).prefix(3) {
            jobs.addTask {
              await Net.$testServer.withValue(server.label) { (server,await check(server,work:work)) }
            }
          }
          for await (server,status) in jobs {
            if status.contains(" FRAME ") { verified.insert(server) }
            if status.hasSuffix(" blocked") { declined.insert(server) }
            print(status+" "+work.title)
          }
        }
      }
    }
    print("LIVE FINISHED decoded=\(verified.count)/\(servers.count)")
  }

  @MainActor static func check(_ server: ViewingServer,work:Work) async -> String {
    let prefix = "LIVE \(server.label)"
    do {
      let source = try await Sources.shared.get(Episode(number:0,pages:[]),work:work,server:server)
      guard source.serverLabel == server.label else { return prefix + " WRONG_SERVER" }
      return try await decode(source,prefix:prefix)
    } catch { return prefix + " " + Problem.classify(error).rawValue }
  }

  @MainActor static func decode(_ source:Stream, prefix:String) async throws -> String {
      let item = AVPlayerItem(asset:source.asset())
      let tap = AVPlayerItemVideoOutput(pixelBufferAttributes:nil)
      item.add(tap)
      let player = AVPlayer()
      player.allowsExternalPlayback = false
      player.isMuted = true
      player.replaceCurrentItem(with:item)
      player.play()
      defer { player.pause(); player.replaceCurrentItem(with:nil) }
      for _ in 0..<90 {
        try await Task.sleep(for:.milliseconds(120))
        if item.status == .failed { return prefix + " ITEM_FAILED" }
        let time = player.currentTime()
        guard time.seconds > 0.1, item.status == .readyToPlay, tap.hasNewPixelBuffer(forItemTime:time),
              let frame = tap.copyPixelBuffer(forItemTime:time,itemTimeForDisplay:nil) else { continue }
        let facts = await Facts.read(source)
        return prefix + " FRAME \(CVPixelBufferGetWidth(frame))x\(CVPixelBufferGetHeight(frame)) subtitles=\(facts.captions.count)"
      }
      return prefix + " NO_FRAME"
  }
}
#endif
