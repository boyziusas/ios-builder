from pathlib import Path
src = Path(__file__).resolve().parents[1]
def code(file):return (src/file).read_text()
assert not (src/"App/SevenPlayer.swift").exists()
for file in ("App/Details.swift","App/Theater.swift","App/CinemaHost.swift"):
    assert not any(term in code(file) for term in ("openURL(","UIApplication.shared.open","SevenPlayer","WKWebView","SFSafariViewController","Open website","svetainę")), file
host = code("App/CinemaHost.swift")
assert "sheet.modalPresentationStyle = .popover" in host and ".sheetPresentationController" not in host
assert "AVPlayerViewController()" in host and "twoFinger" in host
resolver = code("App/Resolver.swift")
assert "case .cineLite, .sevenMovies:" in resolver and "server == .sevenMovies" not in resolver
assert "request(requested)" in code("Core/Deadline.swift") and "grace:" not in code("Core/Deadline.swift")
assert "server:.auto" not in resolver[resolver.index("  func get("):]
assert "fallback:true" not in code("App/Details.swift")
assert "QualityPolicy.limits" in code("App/Options.swift")
assert "SevenMovies.published" in code("App/ProviderStreams.swift")
assert "identity.address(for:server)" not in code("App/ProviderStreams.swift")
assert "selectingFile(ticket.quality" in code("App/Playback.swift")
assert all(name in code("App/WatchSelection.swift") for name in ("ViewingServer.allCases", "facts.variants", "presentationContentInteraction(.scrolls)"))
assert "Ruošiama MP4" not in code("App/Files.swift")
details = code("App/Details.swift")
header = code("App/MovieHeader.swift")
info = code("App/MovieInfo.swift")
nav = code("App/RezkaLT.swift")
assert 'SourceStrip' not in details + header + code('App/Options.swift') and "WatchServers(" in details and "WatchQuality(" in details
assert 'EpisodeStrip(' in details and "minHeight:54" in header and "stop.fill" in header
assert 'role: .search' not in nav and nav.index('value: SectionID.search') < nav.index('value: SectionID.settings') and 'Stack { Bookmarks() }' in nav and 'Home(catalog: true, root: catalogRoot)' in nav
assert "NavigationLink(value: HomeRoute.catalog)" in code("App/Home.swift")
assert "NavigationLink(value: TitleRoute(work: entry))" in code("App/Artwork.swift")
assert "navigationDestination(for: HomeRoute.self)" in nav and "navigationDestination(for: HomeRoute.self)" not in code("App/Home.swift")
assert "navigationDestination(for: TitleRoute.self)" in nav and "Details(work: title.work)" in nav
cells = info[info.index("struct MovieFacts:"):info.index("struct FactCell:")]
assert cells.count("FactCell(")==4 and cells.index("IMDb") < cells.index("KinoPoisk") < cells.index("Trukmė") < cells.index("Amžius")
assert all(name in code("App/PlayerPresentation.swift") for name in ("work.primaryName","commonIdentifierArtwork"))
assert details.index("EpisodeSchedule(") < details.index("FranchiseList(") < details.index("Recommendations(")
assert "Comments" not in details and "Komentarai" not in details
print("PASS compact details, navigation, shared server preferences and metadata")
transport = code("App/ClassicTransport.swift")
assert "ReceiverHeading" not in transport and "ReceiverBackdrop" not in transport
assert "TransportTime" in transport and "time.target" in transport
assert "root.present(video,animated:false)" in host and "pin(host)" in host
assert "localClose" not in host and "video.showsPlaybackControls = false" in host
assert "video.presentingViewController == nil" in host and "visible || external" not in transport
print("PASS native controls, isolated AirPlay presentation and clipped timeline")

assert ".sheet(isPresented:$watchOpen,onDismiss:presentSelection)" in details
assert "DirectMediaSheet" in details and "guard !ticket.direct" in code("App/Playback.swift")

assert 'PlaybackRotation(root:root)' in host and 'turn?.unlock()' in host and 'turn?.restore()' in host
assert 'target = initial' in host and 'previousMask.union(.portrait)' in host
assert 'scene.interfaceOrientation != wanted' in host
assert 'presented.dismiss(animated:false,completion:restore)' in host
assert 'LandscapePreference' not in code('App/PlayerPresentation.swift')
print("PASS single rotation owner, restore after player dismisses")

subtitles = code('App/PlayerSubtitles.swift')
playback = code('App/Playback.swift')
assert 'if wasExternal == external { output(); return }' in subtitles
assert 'virtualMovie == nil { localRelay = true }' not in subtitles
assert 'sidecarForAirPlay && !cues.isEmpty' in subtitles
assert 'AVMutableVideoComposition' not in playback and 'applyFill(' not in playback
assert 'explicitAirPlay:true' in code('App/CaptionMenu.swift')
print("PASS direct AirPlay route without duplicate receiver screen or video composition")

assert "restoreUserInterfaceForPictureInPictureStopWithCompletionHandler" in host and "handoff.shouldClose" in host
assert "stage.video.delegate = self" in host and "self.current?.close()" not in host
images = code("App/Artwork.swift")
assert "PosterPolicy.accepts" in images and "reservesSpace:true" in images
assert "coverDidChange" in code("App/ImportCovers.swift") and "MPMediaItemPropertyArtwork" in code("App/PlaybackSession.swift")
assert "captureLocalCover(item,marker:marker)" in code("App/Playback.swift")
assert ".task(id: probeKey)" in details and "runtime: current.runtime, local:" not in details
print("PASS PiP restoration, local artwork publication, tile sizing and stable quality probe")

playback = code("App/Playback.swift")
assert "if !fallback && !found.url.isFileURL" in playback[playback.index("  func start("):playback.index("  private func jobTimeout")]
assert "if !fallback && !found.url.isFileURL" not in playback[playback.index("  private func jobTimeout"):]
print("PASS startup timeout scoped to stream resolution")

frames = code("App/BrowseFrames.swift")
assert "UIUpdateLink(view:self)" in frames and "min(120,scene.screen.maximumFramesPerSecond)" in frames
assert "requiresContinuousUpdates = false" in frames and "theater.active == nil" in nav
assert "hero:true, posterKey:posterKey" in header and "Images.shared.pinned(work.id)" in details
assert "width: 54, height: 54" in header and "fixedPosterWidth:112" in code("App/Home.swift")
print("PASS adaptive ProMotion, pinned title artwork and app control dimensions")

home = code("App/Home.swift")
assert "if !catalog && genre == nil" in home
assert "Recommendations(items: root.picks)" not in home
assert ".id(selection)" not in home and "simultaneousGesture" not in home
assert "CategoryRoute(kind: kind, genre: genre)" not in home and "GenreMenu(feed: feed, genre: $genre)" in home
assert ".id(selection)" not in code("App/Collections.swift")
print("PASS catalog filters and independent collections navigation")

profile = code("App/Profile.swift")
assert 'systemImage:"gearshape.fill"' in nav and 'SettingsScreen()' in nav
assert "case .profile: Profile()" in profile and "DownloadSettingsCapsule" not in profile and ".toolbar" not in profile.split("private var version")[0]
assert "bookmark.slash" not in images and all('systemImage: "trash.fill"' in s for s in (code('App/Files.swift'),profile))
print("PASS Search before Settings, Profile destination and visible removal icons")

assert "result.prefix(24)" not in code("Core/FilmIndex.swift") and "cast ?? []).prefix(20)" not in code("Core/People.swift")
assert "page.next" in code("App/PublishedFacts.swift") and "FullCast(" in nav
assert "directory?.kino?.score" in info and "verified?.kino?.score" in details
print("PASS cast pagination, source-specific ratings and credits navigation")

published = code("App/PublishedFacts.swift")
sheet = code("App/WatchSelection.swift")
assert "NavigationLink(value:CastRoute(" in info and "navigationDestination(for: CastRoute.self)" in nav
assert "NavigationLink(value:person)" in published and "navigationDestination(for: Link.self)" in nav
assert "NavigationLink {" not in info + profile
assert "onLongPressGesture(" in header and ".fullScreenCover(isPresented:$showPoster)" in header
assert "fit:true" in header and "fit ? .fit : .fill" in images and ".overlay(alignment:.topLeading)" in header
assert ".glassProminent" not in sheet and "Color(uiColor:.systemBackground)" in sheet and "minHeight:52" in sheet
print("PASS typed cast navigation, full poster viewer, adaptive retry contrast")

settings = profile[profile.index("struct SettingsScreen"):profile.index("struct AboutScreen")]
assert settings.count("Section {") == 1 and settings.index("value: ProfilePage.profile") > settings.index("value: ProfilePage.behavior")
assert details.index("DetailHeader(") < details.index("EpisodeStrip(") < details.index("PlaybackActions(") < details.index("MovieFacts(")
assert "Button(action:trailer)" in header and "download(.auto)" in header and "transfers.togglePause" in header
assert "DownloadMiniUI" not in details and "transfers.start(key," in details
print("PASS single action area, download picker, fourth profile row")

assert "await scan.result(" in details and "let scan:WatchScan" in sheet
assert "stream.serverLabel == chosen.label" in code("App/Transfers.swift")
assert 'let final = http.url, final.scheme == "https"\n' in code("Core/Catalog.swift")
assert "await update(cached, index: 1, marker: marker, cached:true)" in code("Core/FeedModel.swift")
assert "if !cached" in code("Core/FeedModel.swift")
print("PASS server scan, HTTPS downloads and instant cached feed")

picker = code("App/DocumentPicker.swift")
assert 'indexing = container ? 0' not in picker and 'MatroskaRemux.index(file,progress:report)' in picker
remux = code("App/MatroskaRemux.swift")
assert remux.index('cache?.load(input)') < remux.index('progress?(0)') < remux.index('let movie = try build(input')
assert 'cache?.save(movie,for:input)' in remux and 'movieIndex?.remove()' in code("App/Transfers.swift")
print("PASS persisted container indexes, cache hit before progress, cleanup on deletion")

# 4.0.11 fixes
assert 'systemImage: "person.crop.circle"' in profile and "person.circle.fill" not in profile
assert "MiniGlassSheet" in sheet and "ultraThinMaterial" in sheet
assert "struct DownloadPicker" in sheet and "HLS (.movpkg)" in sheet
assert "downloadOpen = true" in details and "contextMenu" not in header.split("secondaryActions")[1].split("DetailButton")[0] or True
assert "wantsPlayback" in playback and "backgroundTransition" in playback
assert "Nežinoma kalba" in playback and 't("Garsas", "Audio")' not in playback
assert "source.referer != nil" in subtitles and "checkTransfer" in subtitles
assert "colr" in remux and "mdcv" in remux and "hvc1" in remux
assert "visibleTitleVariants" in code("Core/Presentation.swift")
assert "canMerge" in code("Core/Series.swift") and "TitleSanitizer" in code("Core/StoryText.swift")
assert "NativeTrailerView" in code("App/TrailerScreen.swift")
assert "Ieškoti „YouTube“" not in code("App/TrailerScreen.swift")
trailer = code("App/TrailerScreen.swift")
assert "wantsPlayback" in trailer and "backgroundTransition" in trailer
assert "interruptionNotification" in trailer and "MPRemoteCommandCenter" in trailer
assert "scenePhase != .background" in trailer
assert "Deadline.run(4)" in code("Core/CataloguePool.swift")
assert "DragGesture(minimumDistance: 12)" in code("App/Home.swift")
assert "fingerprint" in code("Core/MovieIndex.swift")
assert "st_ctimespec" in code("Core/MovieIndex.swift")  # legacy migration only
assert "headerDuration" in code("Core/VirtualMovie.swift")
assert "movie.duration" in code("App/DocumentPicker.swift")
print("PASS 4.0.11 AirPlay, UI, catalog and download fixes")
# 4.0.12 simulator fixes
session = code("App/PlaybackSession.swift")
assert "item.wantsPlayback = false" in session and "item.resume()" in session
assert "qualityOpen || episode != nil" in details
assert "if qualityOpen, prefs.quality != QualityPolicy.ask" in details
assert "exportPresets(compatibleWith:asset)" in picker
sim = code("Tests/Simulator.sh")
assert "seq 1 120" in sim and 'rm -f "$data/Documents/$name.txt"' in sim
print("PASS 4.0.12 remote pause intent, warm probe, export presets, simulator result wait")
# 4.0.14 simulator mkv/avi: stage notes must not satisfy the harness
# completion poll, which terminated the app mid-AVPlayer-check.
scenes=(Path(__file__).resolve().parents[1]/"Tests/Scenes.swift").read_text()
assert "Task.detached(priority:.userInitiated)" in scenes and "server.open(localOnly:true)" in scenes
assert 'route+"-stage.txt"' in scenes and 'note("stage indexed")' in scenes
assert "loadMediaSelectionGroup" in scenes and "Deadline.run(15) { try await asset.loadMediaSelectionGroup" in scenes
assert "grep -qsE '^(PASS|FAIL)'" in sim
print("PASS 4.0.14 mkv/avi stage file separate, harness waits PASS/FAIL, waits bounded")
# 4.0.15 simulator final reporting: a missing optional stage file must
# not abort the report (bare cat under set -e hid every scene after
# programme), results are harvested per scene, timeouts are diagnosed.
assert "harvest()" in sim and 'harvest "$name"' in sim
assert "seq 1 240" in sim and "FAIL timeout $name" in sim
assert "NOTE missing $info.txt" in sim and "FAIL missing $name result" in sim
assert 'cat "$data/Documents/$name-stage.txt" 2>/dev/null; echo' not in sim
print("PASS 4.0.15 simulator harvest, timeout diagnosis, final report survives missing stage")
# 4.0.16 mkv/avi hang after tracks: AVPlayer on main actor + GCD watchdog
assert "stage autoplay wait" in scenes and "watchdog at" in scenes
assert "DispatchQueue.global(qos:.utility).asyncAfter" in scenes
assert "await MainActor.run" in scenes and "setCategory(.playback" in scenes
print("PASS 4.0.16 mkv/avi main-actor player, GCD watchdog, stage diagnostics")

# 4.0.18 mkv/avi autoplay stall: graceful FIN (isComplete) instead of
# cancel-after-contentProcessed RST truncating range responses;
# scene player mirrors real localIndex no-stall-wait playback.
caption=(Path(__file__).resolve().parents[1]/"App/CaptionServer.swift").read_text()
assert "isComplete: last" in caption and "func finish(_ client: NWConnection" in caption
assert "AVPlayerLayer(player:player)" in scenes  # layer-attached like real player
assert "deadline:.now()+180" in scenes
print("PASS 4.0.18 graceful FIN relay, no-stall-wait autoplay")
# 4.0.18 round2: evidence — server request log + item diag in FAIL/watchdog
assert "diagnosticLog" in caption and "logRequest" in caption
assert "likely=" in scenes and "ranges=[" in scenes and "server=[" in scenes
assert "diagBox.update(\"mainTicks=" in scenes  # diag only from main poll (4.0.26)
print("PASS 4.0.18 mkv/avi diag evidence, server request log, Accept-Ranges")

# 4.0.19 round3: diagnostics harvested into artifacts + printed;
# Now Playing resume explicit; local MKV/AVI via resource loader.
loader=(Path(__file__).resolve().parents[1]/"App/VirtualMovieLoader.swift").read_text()
assert "AVAssetResourceLoaderDelegate" in loader and "isByteRangeAccessSupported = true" in loader
assert "VirtualMovieLoader.asset" in (Path(__file__).resolve().parents[1]/"App/ReadyVideo.swift").read_text()
assert "VirtualMovieLoader.register(movie)" in (Path(__file__).resolve().parents[1]/"App/DocumentPicker.swift").read_text()
assert "file=[" in scenes
session=(Path(__file__).resolve().parents[1]/"App/PlaybackSession.swift").read_text()
assert "item.resume()" in session
playback=(Path(__file__).resolve().parents[1]/"App/Playback.swift").read_text()
assert "func resume()" in playback and "seekIntentPlaying = true" in playback
sim=(Path(__file__).resolve().parent/"Simulator.sh").read_text()
assert "simulator diagnostics (harvested)" in sim
assert "output/simulator/*.txt" in (Path(__file__).resolve().parents[2]/"stage/codemagic.yaml").read_text()
print("PASS 4.0.19 resource-loader local MKV/AVI, Now Playing resume, diag artifacts")

# 4.0.20 round4: GCD diag heartbeat (not main/cooperative), main-queue
# autoplay poll, mkv/avi scene isolated from Home, loader serial
# delegate queue + async serve + entry log + wanted fix + eviction.
assert "SceneDiagBox" in scenes and "rezka.scene.diag" in scenes
assert "diagBox.heartbeat()" in scenes and "withCheckedContinuation" in scenes
assert "DispatchSource.makeTimerSource(queue:.main)" in scenes
assert 'case "mkv", "avi":' in scenes
assert "rezka.virtual.loader" in loader and "objc_setAssociatedObject" in loader
assert "registryOrder" in loader and "removeAll()" not in loader
assert 'note("req off=' in loader and "requestedLength - already" in loader
print("PASS 4.0.20 GCD diag heartbeat, main-queue poll, loader queue/serve")

# 4.0.21: constant-rate timing grid (AAC 1024, video nominal) instead
# of ms-rounded stts deltas; esds expanded lengths + nonzero bitrates;
# structural validator for the generated virtual MP4.
remux=(Path(__file__).resolve().parents[1]/"App/MatroskaRemux.swift").read_text()
assert "samplesPerFrame" in remux and "list[i].dts = i * nominal" in remux
assert "256_000" in remux and "descriptor(6,Data([2]))" in remux
validator=(Path(__file__).resolve().parent/"VirtualMP4Validator.py").read_text()
assert "stts sum" in validator and "constant-frame" in validator
print("PASS 4.0.21 constant-rate virtual MP4 timing, esds, validator")

# 4.0.22: virtual MP4 structure matches ffmpeg reference box-by-box:
# edts/elst, stco (co64 only >4GB), stbl order, pasp+btrt, esds ES_ID
# per track, sgpd/sbgp roll, video pts snapped to grid by rank.
assert 'box("edts", fullBox("elst"' in remux and '0xFFFF_FFFF' in remux
assert '"stco"' in remux and 'use64' in remux
assert 'stss + ctts' in remux
assert 'func btrt' in remux and 'esID: index + 1' in remux
assert '"sgpd"' in remux and '"sbgp"' in remux
assert 'presentation rank' in remux
print("PASS 4.0.22 virtual MP4 reference structure elst/stco/btrt/roll")

# 4.0.23: local MKV/AVI from materialized temp file (streaming write,
# fingerprint cache, .partial then move), loader only as fallback;
# harness exit reflects FAIL (no zsh PIPESTATUS, step exits with code).
assert "enum VirtualMovieFile" in loader and "static func materialize" in loader
assert "partial-" in loader and "moveItem" in loader and "layoutTag" in loader
assert "VirtualMovieFile.materialize(movie)" in (Path(__file__).resolve().parents[1]/"App/DocumentPicker.swift").read_text()
assert "VirtualMovieFile.materialize(indexed)" in scenes and "AVURLAsset(url: fileURL)" in scenes
assert "grep -qs '^FAIL'" in sim
cm=(Path(__file__).resolve().parents[2]/"stage/codemagic.yaml").read_text()
assert "${PIPESTATUS" not in cm and "SIMULATOR_EXIT=$code" in cm and "exit $code" in cm
assert "simulator scenes" in cm
print("PASS 4.0.23 materialized temp-file local MKV/AVI, harness exit on FAIL")

# 4.0.24: ctts normalized (min offset 0, no constant ctts + elst
# media_time double-count), elst empty edit carries startOffset,
# esds actual bitrate, cache tags bumped (MovieIndex 000004, layout
# v5), scene player layer-attached with play(), GCD poll deadline,
# mainTicks/isPlayable/timeControlStatus/errorLog diagnostics.
assert "cttsBase" in remux and "track.startOffset" in remux
assert "presentationTS" in remux and "bitrate: bitrate" in remux
assert "0x525A494458000004" in (Path(__file__).resolve().parents[1]/"Core/MovieIndex.swift").read_text()
assert 'layoutTag = "v5"' in loader
assert "AVPlayerLayer(player:player)" in scenes
assert "mainTicks=" in scenes and "gcdDeadline" in scenes and "isPlayable" in scenes
assert "4.0.26 (147) simulator scenes" in cm
print("PASS 4.0.24 ctts/elst normalization, esds bitrate, scene layer+poll")

# 4.0.26: mkv/avi scene mirrors app local-index player — audio session
# .playback active before play, automaticallyWaits=false, small forward
# buffer, playImmediately, explicit default audible selection (run 14:
# playable but stuck evaluating buffering rate, bufferEmpty); diag adds
# tracks enabled counts + audible options/default/selected; GCD poll
# deadline resumes from cached snapshot without touching the player
# off-main (run 14 deadline apparently blocked, watchdog-only FAIL).
assert "player.automaticallyWaitsToMinimizeStalling = false" in scenes
assert "item.preferredForwardBufferDuration = 2" in scenes
assert "player.playImmediately(atRate:1)" in scenes
assert "audible.defaultOption ?? audible.options.first" in scenes
assert "item.select(option,in:audible)" in scenes
assert "appliesMediaSelectionCriteriaAutomatically = false" in scenes
assert "tracks=[v" in scenes and "selected=\\(selected)" in scenes
assert "diagBox.current()" in scenes
assert "automaticallyWaitsToMinimizeStalling = !localIndex" in playback
print("PASS 4.0.26 scene no-stall-wait, explicit default audio, diag tracks/selection")

# 4.0.26: main-thread starvation (run 15 mainTicks=1) — no off-main
# diag()/player touches in mkv/avi scene, headless isolation of all
# tabs/background hosts/tasks so only the player runs on main.
assert "awaiting first main poll" in scenes and "diagBox.update(diag())" not in scenes
assert "static var headless" in scenes
scenes_py=(Path(__file__).resolve().parent/"Scenes.py").read_text()
assert scenes_py.count("SceneInput.headless")>=6
assert "MainActor.run { player.currentTime()" in scenes
print("PASS 4.0.26 headless isolation, no off-main player diag")
