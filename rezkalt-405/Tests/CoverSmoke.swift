import SwiftUI
import AVKit
import MediaPlayer

// Compiled only in an isolated simulator copy. No network media or user library is used.
struct CoverSmoke: View {
    @Environment(Theater.self) private var theater
    @Environment(Library.self) private var library
    @State private var work: Work?
    @State private var started = false
    @State private var phase = "startup"

    @MainActor private func playIndex(_ file:Download, hit:Bool) async throws {
        guard let path = file.url else { throw Problem.file }
        phase = hit ? "cached MKV" : "first MKV"
        theater.open(Ticket(key:file.key,episode:nil,source:Stream(url:path)),library:library)
        for _ in 0..<200 {
            try await Task.sleep(for:.milliseconds(100))
            if let failure = theater.failure { throw failure.reason }
            if hit, let value = theater.progress(file.key), value < 1 { throw Problem.indexTimeout }
            if let active = theater.active, let playerItem = active.player.currentItem,
               playerItem.currentTime().seconds > 0.06, playerItem.presentationSize.width > 0 {
                guard active.virtualMovie?.reusedIndex == hit else { throw Problem.indexTimeout }
                theater.close(active)
                return
            }
        }
        throw Problem.timeout
    }

    @MainActor private func networkTest(_ fixture:URL) async throws {
        let local = try CaptionServer(source:Stream(url:fixture),cues:[],duration:12)
        defer { local.close() }
        let url = try await local.open(localOnly:true)
        guard url.host == "127.0.0.1" else { throw Problem.page }
        phase = "MP4 fixture"
        guard try await AVURLAsset(url:fixture).load(.isPlayable) else { throw Problem.codec }
        phase = "MP4 range"
        var probe = URLRequest(url:url)
        probe.setValue("bytes=0-63",forHTTPHeaderField:"Range")
        let (data,response) = try await URLSession.shared.data(for:probe)
        guard (response as? HTTPURLResponse)?.statusCode == 206,
              data == (try Data(contentsOf:fixture)).prefix(64) else { throw Problem.page }
        let entry = Work(path:"/filmas/test-download",title:"Test download")
        let episode = Episode(number:0,pages:[])
        let scan = WatchScan { _,_,provider in
            if provider == .huraWatch { throw Problem.verification }
            if provider != .movy { throw Problem.missing }
            let candidate = Stream(url:url,server:provider.label)
            guard await Resolver.ready(candidate) else { throw Problem.stream }
            return candidate
        }
        defer { scan.cancel() }
        phase = "manual verification"
        scan.start(episode,work:entry,preferred:.huraWatch)
        do {
            _ = try await scan.result(episode,work:entry,server:.huraWatch)
            throw Problem.stream
        } catch Problem.verification {}
        phase = "automatic fallback"
        let winner: Stream
        do {
            winner = try await scan.result(episode,work:entry,server:.auto)
        } catch {
            phase += " (candidate " + (scan.issues[.movy]?.rawValue ?? "pending") + ")"
            throw error
        }
        guard winner.url == url, winner.serverLabel == "Movy", scan.issues[.huraWatch] == .verification,
              scan.available == [.movy] else { throw Problem.stream }
        let key = PlayKey(work:entry,episode:0)
        phase = "MP4 transfer"
        let system = Transfers.shared
        system.start(key,episode:episode,source:winner,server:.auto)
        system.start(key,episode:episode,source:winner,server:.auto)
        for _ in 0..<200 {
            try await Task.sleep(for:.milliseconds(100))
            let files = system.files.filter { $0.id == key.id }
            guard files.count == 1, let row = files.first else { throw Problem.file }
            if let issue = row.issue { throw issue }
            if let file = row.url {
                guard row.canPlay, row.progress == 1, row.origin == "Movy",
                      try Data(contentsOf:fixture) == Data(contentsOf:file) else { throw Problem.file }
                try system.delete(row,library:library)
                return
            }
        }
        throw Problem.timeout
    }
    var body: some View {
        VStack {
            if let work { Artwork(work:work).frame(width:112,height:168) }
        }.task {
            guard !started else { return }
            started = true
            let resultURL = URL.documentsDirectory.appendingPathComponent("smoke-result.txt")
            func report(_ value:String) {
                try? value.write(to:resultURL,atomically:true,encoding:.utf8)
            }
            do {
                if ProcessInfo.processInfo.arguments.contains("--reopen") {
                    phase = "cold reopen"
                    guard let file = Transfers.shared.files.first(where: { $0.url?.pathExtension == "mkv" }),
                          let path = file.url, let entry = MovieIndex(path) else { throw Problem.file }
                    try await playIndex(file,hit:true)
                    try Transfers.shared.delete(file,library:library)
                    guard !FileManager.default.fileExists(atPath:entry.url.path) else { throw Problem.file }
                    report("PASS MKV reused persisted index after process restart and removed it on deletion")
                    return
                }
                guard let url = Bundle.main.url(forResource:"sample",withExtension:"mp4") else {
                    report("FAIL no fixture"); return
                }
                try await networkTest(url)
                phase = "MP4 import"
                let input = URL.temporaryDirectory.appendingPathComponent("Banga.mp4")
                try FileManager.default.copyItem(at:url,to:input)
                let file = try await Transfers.shared.add(input)
                work = file.key.work
                guard let local = file.url else { report("FAIL import"); return }
                theater.open(Ticket(key:file.key,episode:nil,source:Stream(url:local)),library:library)
                var status = "player not ready"
                for _ in 0..<120 {
                    try await Task.sleep(for:.milliseconds(125))
                    if let problem = theater.failure { report("FAIL " + problem.reason.rawValue); return }
                    guard let job = theater.active, let item = job.player.currentItem else { continue }
                    let moved = item.currentTime().seconds > 0.3
                    let tile = ImportCovers.shared.url(for:file.key.work).flatMap {
                        Images.shared.cached($0,hero:false)
                    } != nil
                    let tag = item.externalMetadata.contains { $0.commonKey == .commonKeyArtwork || $0.identifier == .commonIdentifierArtwork }
                    let art = item.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork
                    let card = art?.image(at:CGSize(width:96,height:96)) != nil
                    let system = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork
                    status = "import 640x360 advancing=\(moved) tile=\(tile) metadata=\(tag) item=\(card) system=\(system)"
                    if moved && tile && tag && card && system {
                        theater.close(job)
                        guard let mkv = Bundle.main.url(forResource:"index",withExtension:"mkv") else {
                            report("FAIL no mkv fixture"); return
                        }
                        let source = URL.temporaryDirectory.appendingPathComponent("Vakaras.mkv")
                        try FileManager.default.copyItem(at:mkv,to:source)
                        let imported = try await Transfers.shared.add(source)
                        try await playIndex(imported,hit:false)
                        try await playIndex(imported,hit:true)
                        report("PASS HTTP MP4 download byte match, blocked provider to Auto, " + status + " MKV advancing=true reused=true")
                        return
                    }
                }
                report("FAIL " + status)
            } catch { report("FAIL " + phase + " " + Problem.classify(error).rawValue + " code=" + String((error as NSError).code)) }
        }
    }
}
