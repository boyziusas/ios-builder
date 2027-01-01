#!/usr/bin/env python3
from pathlib import Path
import sys
import shutil

target = Path(sys.argv[1]).resolve()
source = Path(__file__).resolve().parents[1]
assert target != source and not target.exists()
target.mkdir()
for name in ['App','Core','Tools','RezkaLT.xcodeproj']:
    shutil.copytree(source/name,target/name)

def edit(filename,a,b):
    f=target/filename
    text=f.read_text()
    assert text.count(a)==1, a
    f.write_text(text.replace(a,b))

shutil.copyfile(source/'Tests/Scenes.swift',target/'App/Scenes.swift')
# Exercise the primary listing host only in this simulator run.
edit('Core/Providers.swift','static let hosts = [home,mirror]', 'static let hosts = [home]')
edit('App/RezkaLT.swift','@State private var selected = SectionID.home','@State private var selected = SceneInput.tab')
edit('App/RezkaLT.swift','Stack { Home() }','SampleHome()')
# Headless mkv/avi: TabView can instantiate every tab; replace all
# other tabs + background hosts/tasks with black so no catalog, files,
# search, settings, covers or cinema work competes on main (run 15
# mainTicks=1). Other scenes keep the real tabs.
for _a,_b in [
 ('Stack { Bookmarks() }','if SceneInput.headless { Color.black } else { Stack { Bookmarks() } }'),
 ('Stack { FilesScreen(intake: intake, active: selected == .files) }','if SceneInput.headless { Color.black } else { Stack { FilesScreen(intake: intake, active: selected == .files) } }'),
 ('Stack { SearchScreen(active:selected == .search) }','if SceneInput.headless { Color.black } else { Stack { SearchScreen(active:selected == .search) } }'),
]:
    edit('App/RezkaLT.swift',_a,_b)
edit('App/RezkaLT.swift','.background { BrowseDisplay(active:phase == .active && theater.active == nil).allowsHitTesting(false) }','.background { if !SceneInput.headless { BrowseDisplay(active:phase == .active && theater.active == nil).allowsHitTesting(false) } }')
edit('App/RezkaLT.swift','.background { CinemaHost(theater: theater, playback: theater.active).frame(width: 0,height: 0) }','.background { if !SceneInput.headless { CinemaHost(theater: theater, playback: theater.active).frame(width: 0,height: 0) } }')
edit('App/RezkaLT.swift','.task { await ImportCovers.shared.restore(transfers.files) }','.task { if !SceneInput.headless { await ImportCovers.shared.restore(transfers.files) } }')
edit('App/RezkaLT.swift','MainTabs()\n','MainTabs()\n                .onAppear { SceneInput.setup(library, theater, settings) }\n')
edit('Core/Catalog.swift','static let shared = Catalog()', 'static let shared = Catalog(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), fetch: { try await SceneInput.fetch($0) })')
edit('App/Details.swift','guard let url = info?.trailer else', 'guard let url = SceneInput.clip else')
edit("App/Resolver.swift", "        let stream = try await Resolver.resolve(episode, work: work, server: server, solo: server != .auto)", """        guard let clip = SceneInput.clip else { throw Problem.stream }
        let stream = Stream(url: clip, server: server == .auto ? "Ziuri" : server.label)""")
edit("App/Resolver.swift","      stream = try await Resolver.resolve(episode,work:work,server:server,solo:true)", """      guard let clip = SceneInput.clip else { throw Problem.stream }
      stream = Stream(url:clip, server:server.label)""")
for name in ["App/RezkaLT.swift", "App/Details.swift"]:
    path = target / name
    path.write_text("".join(line for line in path.read_text().splitlines(keepends=True)
                            if 'SeriesNotifier.check(' not in line and 'TrailerCache.shared.prefetch(' not in line))
edit('App/Details.swift','.task(id: attempt) { await load() }','.task(id: attempt) { if SceneInput.route == "early" && info == nil { request(.play) }; await load() }')

edit('App/RezkaLT.swift','Stack(path: $settingsPath) { SettingsScreen() }', 'if SceneInput.headless { Color.black } else { Stack(path: $settingsPath) { SampleProfile(intake: intake) } }')
edit("App/ReadyVideo.swift","  private var player: AVPlayer?", "  var previewForTesting: AVPlayer? { player }\n  private var player: AVPlayer?")
edit("App/Details.swift",'import SwiftUI', 'import AVFoundation\nimport SwiftUI')
edit("App/Details.swift",'    let loaded = await Deadline.value(4) { await Facts.read(stream) }', '''    if SceneInput.route == "warm" && theater.active == nil {
      let prepared = ReadyVideo.shared.previewForTesting
      for _ in 0..<90 {
        if prepared?.currentItem?.status == .readyToPlay { break }
        try? await Task.sleep(for: .milliseconds(50))
      }
      guard !Task.isCancelled, let prepared, let item = prepared.currentItem, item.status == .readyToPlay, prepared.isMuted, prepared.rate == 0 else { return }
      let start = Date()
      let expectedKey = key.id
      request(.play)
      Task { @MainActor in
        let dest = URL.documentsDirectory.appendingPathComponent("warm.txt")
        for _ in 0..<100 {
          if theater.active != nil { break }
          try? await Task.sleep(for: .milliseconds(20))
        }
        let latency = Int(Date().timeIntervalSince(start) * 1000)
        guard let active = theater.active, active.player === prepared, active.player.currentItem === item,
          !active.player.isMuted, active.ticket.key.id == expectedKey, active.ticket.key.episode == 3 else {
            try? "FAIL warm player identity or episode".write(to:dest,atomically:true,encoding:.utf8)
            return
        }
        for _ in 0..<90 {
          try? await Task.sleep(for: .milliseconds(50))
          if active.playing, active.player.currentTime().seconds > 3.05 {
             let msg = "PASS warm player and exact episode, tap to active " + String(latency) + " ms, playback advanced"
             try? msg.write(to: URL.documentsDirectory.appendingPathComponent("warm.txt"),atomically:true,encoding:.utf8)
             return
          }
        }
      }
    }
    let loaded = await Deadline.value(4) { await Facts.read(stream) }''')
edit('Core/MovieExtras.swift','static let shared = MovieExtras()', 'static let shared = MovieExtras(fetch: { try await SceneInput.fetch($0) })')
edit('App/Files.swift','    .onChange(of: transfers.files, initial: true)','''    .task {
      let route = SceneInput.route
      guard ["import", "imported", "badfile"].contains(route), let clip = SceneInput.clip else { return }
      intake.showImports = true
      try? await Task.sleep(for: .milliseconds(260))
      func report(_ message: String) {
        try? message.write(to: URL.documentsDirectory.appendingPathComponent(route + ".txt"), atomically: true, encoding: .utf8)
      }
      if route == "imported" {
        if let file = visible.first, let url = file.url, file.imported, FileManager.default.isReadableFile(atPath: url.path) {
          report("PASS imported video is readable after relaunch")
        }
        return
      }
      let input = URL.temporaryDirectory.appendingPathComponent(route == "import" ? "Paskutinė banga.mp4" : "Klaida.mp4")
      try? FileManager.default.removeItem(at: input)
      if route == "import" { try? FileManager.default.copyItem(at: clip, to: input) }
      else { try? Data("not a movie".utf8).write(to: input) }
      intake.receive(.success([input]), transfers: transfers)
      Task { @MainActor in
        for _ in 0..<120 {
          try? await Task.sleep(for: .milliseconds(50))
          if route == "badfile", let notice = intake.notice, notice.contains("Klaida.mp4"), theater.active == nil, intake.progress == nil {
            report("PASS invalid video reports its filename without playback")
            return
          }
          if let active = theater.active, active.playing, active.player.currentTime().seconds > 0.1,
             active.ticket.key.work.title == "Paskutinė banga", let url = visible.first?.url,
             url != input, FileManager.default.isReadableFile(atPath: url.path), FileManager.default.isReadableFile(atPath: input.path) {
            report("PASS file importer result, local copy, single item AVPlayer autoplay and progress")
            return
          }
        }
        report("FAIL " + route + " " + (intake.notice ?? "no notice"))
      }
    }
    .onChange(of: transfers.files, initial: true)''')
edit('App/Files.swift', 'import SwiftUI', 'import SwiftUI\nimport AVKit')

edit('App/Resolver.swift','    if url.isFileURL || server == "Direct media" { return AVURLAsset(url: url) }','''    if url.host == "fixtures.invalid" {
      let name = url.lastPathComponent == "e-480p.mp4" ? "feature" : "sample"
      return AVURLAsset(url: Bundle.main.url(forResource: name, withExtension: "mp4")!)
    }
    if url.isFileURL || server == "Direct media" { return AVURLAsset(url: url) }''')
edit("App/RezkaLT.swift", "        .onOpenURL(perform: openDocument)", """        .onOpenURL(perform: openDocument)
        .task {
            if SceneInput.route == "external" {
                await SceneInput.checkOpen(theater, intake: intake, open: openDocument)
            }
        }""")
edit("App/Details.swift", "  @State private var watchOpen = false", '  @State private var watchOpen = ["picker","quality"].contains(SceneInput.route)')



edit("App/CinemaHost.swift","                self.rotation?.enter(video)",r"""                self.rotation?.enter(video)
                if SceneInput.route == "player" {
                    Task { @MainActor [weak self,weak movie,weak video] in
                        try? await Task.sleep(for:.milliseconds(850))
                        guard let self,let movie,let video else { return }
                        let linked = self.current === movie && self.nativeVideo === video && video.player === movie.player
                        let controls = linked && video.showsPlaybackControls && video.view.window != nil
                            && video.allowsPictureInPicturePlayback && video.delegate === self
                        let state = controls ? "PASS" : "FAIL"
                        try? (state + " native controls, player ownership and PiP delegate").write(
                            to:URL.documentsDirectory.appendingPathComponent("controls.txt"),atomically:true,encoding:.utf8)
                        self.nativeMenu(.audio)
                        try? await Task.sleep(for:.milliseconds(850))
                        let sheet = video.presentedViewController
                        let size = sheet?.view.bounds.size ?? .zero
                        let compact = sheet?.modalPresentationStyle == .popover && size.width > 0 &&
                            size.width < video.view.bounds.width && size.height > 0 && size.height < video.view.bounds.height
                        try? (compact ? "PASS audio popover" : "FAIL audio popover").write(
                            to:URL.documentsDirectory.appendingPathComponent("popover.txt"),atomically:true,encoding:.utf8)
                    }
                }""")
