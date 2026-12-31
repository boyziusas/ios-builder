import AVFoundation
import CoreMedia
import Foundation

extension Playback {
    func applySubtitleStyle() {
        guard let item = player.currentItem else { return }
        let style = Preferences.shared.captionStyle
        var attributes: [String: Any] = [:]
        switch style {
        case 1:
            attributes[kCMTextMarkupAttribute_RelativeFontSize as String] = 135
        case 2, 3:
            attributes[kCMTextMarkupAttribute_BackgroundColorARGB as String] = [0.0, 0.0, 0.0, 0.0]
            if style == 2 {
                attributes[kCMTextMarkupAttribute_CharacterEdgeStyle as String] = kCMTextMarkupCharacterEdgeStyle_Uniform
            }
        default:
            item.textStyleRules = nil
            return
        }
        if let rule = AVTextStyleRule(textMarkupAttributes: attributes) { item.textStyleRules = [rule] }
    }

    var relayNeeded: Bool {
        guard let source else { return false }
        // With AirPlay the TV fetches the URL itself: without the phone's
        // Referer/cookies/User-Agent, and possibly from another IP than a
        // signed token was issued to. Anything that needed those headers,
        // is a local file, has split audio, or carries sidecar captions
        // must go through the phone relay, which re-adds them. Only a
        // plain headerless remote stream is handed to the receiver direct.
        guard external else {
            return source.url.isFileURL && localRelay && virtualMovie == nil
        }
        if virtualMovie != nil {
            return containerStream?.url.host == "127.0.0.1" && !relayFailed
        }
        if source.url.isFileURL { return !relayFailed }
        if source.audioURL != nil { return true }
        if sidecarForAirPlay && !cues.isEmpty { return true }
        if source.referer != nil { return true }
        if let cookies = HTTPCookieStorage.shared.cookies(for: source.url), !cookies.isEmpty {
            return true
        }
        return false
    }

    private var canRelayEmbedded: Bool {
        guard let source, source.url.isFileURL, let n = embeddedChoice else { return false }
        if let legible, legible.options.indices.contains(n), generated(legible.options[n]) { return false }
        return source.url.pathExtension.lowercased() != "movpkg"
    }

    func applySelectionCriteria() {
        if captionsOff && (userSelected || Preferences.shared.subtitles == .off) {
            player.setMediaSelectionCriteria(
                AVPlayerMediaSelectionCriteria(
                    preferredLanguages: [], preferredMediaCharacteristics: nil),
                forMediaCharacteristic: .legible)
        } else if relay != nil && (!cues.isEmpty || !relayCues.isEmpty) {
            player.setMediaSelectionCriteria(
                AVPlayerMediaSelectionCriteria(
                    preferredLanguages: [relayLanguage, "lt", "en"],
                    preferredMediaCharacteristics: nil),
                forMediaCharacteristic: .legible)
        } else {
            player.setMediaSelectionCriteria(nil, forMediaCharacteristic: .legible)
        }
    }

    func generated(_ option:AVMediaSelectionOption) -> Bool {
        #if !REZKALT_SDK26
        if #available(iOS 27, *) {
            return option.hasMediaCharacteristic(.machineGenerated) && !option.hasMediaCharacteristic(.languageTranslation)
        }
        #endif
        return false
    }

    func selectableIndices(_ group:AVMediaSelectionGroup) -> [Int] {
        var options = group.options
        #if !REZKALT_SDK26
        if #available(iOS 27, *), let item = player.currentItem {
            options = item.selectableMediaSelectionOptions(in:group)
        }
        #endif
        return group.options.indices.filter { options.contains(group.options[$0]) &&
            group.options[$0].isPlayable && !group.options[$0].hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
    }

    func configureCaptions(_ group: AVMediaSelectionGroup?) {
        guard let item = player.currentItem else { return }
        legible = group
        native = group?.options.map(\.displayName) ?? []
        if relay != nil && (!cues.isEmpty || !relayCues.isEmpty) {
            applySelectionCriteria()
            if let group, let option = group.options.first(where: { $0.displayName.contains("RezkaLT") })
                ?? group.options.first(where: { $0.extendedLanguageTag == relayLanguage }) {
                item.select(option, in: group)
            }
            return
        }
        if !cues.isEmpty {
            if let group { item.select(nil,in:group) }
            return
        }
        // A reload with an unmodified audio/video relay must not recursively
        // replace its own item when the active subtitle is restored.
        if relay != nil && userSelected {
            if let group {
                if let chosen, let option = group.options.first(where: { $0.displayName == chosen && $0.isPlayable }) {
                    item.select(option,in:group)
                } else if chosen == nil { item.select(nil,in:group) }
            }
            return
        }
        let indices = group.map { selectableIndices($0) } ?? []
        if userSelected {
            if let chosen, let n = indices.first(where: { native[$0] == chosen }) {
                chooseNative(n)
            } else if chosen == nil, let group { item.select(nil,in:group) }
            return
        }
        let preference = Preferences.shared.subtitles
        if let group {
            if preference == .transcribed {
                if let n = indices.first(where:{ generated(group.options[$0]) }) { chooseNative(n) }
                return
            }
            let originals = indices.filter { !generated(group.options[$0]) }
            let labels = originals.map { native[$0] + " " + (group.options[$0].extendedLanguageTag ?? "") }
            if let n = preference.select(labels) { chooseNative(originals[n]); return }
        }
        if let i = preference.select(available.map(\.name)) {
            loadCaption(available[i])
        } else if preference == .off, let group {
            item.select(nil,in:group)
        }
    }

    func syncSelection() {
        guard let item = player.currentItem else { return }
        if let audible, let audio = item.currentMediaSelection.selectedMediaOption(in:audible) {
            let index = audible.options.firstIndex(of:audio)
            if chosenVoice != index {
                // Never let a receiver revert overwrite the user's choice.
                if let explicitVoice, explicitVoice != index, external {
                    if audible.options.indices.contains(explicitVoice) {
                        item.select(audible.options[explicitVoice], in: audible)
                    }
                } else {
                    chosenVoice = index
                    if !loading && !relayPreparing { explicitVoice = index }
                }
                refreshPresentation()
            }
        }
        guard let legible else { return }
        if let active = item.currentMediaSelection.selectedMediaOption(in:legible),
           let index = legible.options.firstIndex(of:active) {
            if relay != nil && (!cues.isEmpty || !relayCues.isEmpty) { return }
            if embeddedChoice != index || chosen != active.displayName {
                subtitleTask?.cancel()
                cues = []
                caption = ""
                embeddedChoice = index
                chosen = active.displayName
                userSelected = true
                refreshPresentation()
            }
        } else if embeddedChoice != nil, cues.isEmpty, !relayPreparing, !loading,
                  relay == nil, !external, item.status == .readyToPlay {
            embeddedChoice = nil
            chosen = nil
            userSelected = true
            refreshPresentation()
        }
    }

    func captionsOn() {
        guard captionsOff else {
            if external, relayNeeded { prepareRelay(force: true) }
            return
        }
        let preference = Preferences.shared.subtitles == .off ? SubtitleMode.auto : Preferences.shared.subtitles
        let labels = native
        if let index = preference.select(labels) ?? (native.isEmpty ? nil : 0) {
            chooseNative(index)
        } else if let index = preference.select(available.map(\.name)) ?? (available.isEmpty ? nil : 0) {
            loadCaption(available[index])
        }
    }

    func off(persist: Bool = true) {
        sidecarForAirPlay = false
        let hadCues = !cues.isEmpty
        let hadRelayCues = !relayCues.isEmpty
        selection = UUID()
        subtitleTask?.cancel()
        relayTask?.cancel()
        relayPreparing = false
        cues = []
        relayCues = []
        caption = ""
        chosen = nil
        embeddedChoice = nil
        if persist {
            userSelected = true
            Preferences.shared.subtitles = .off
        }
        applySelectionCriteria()
        if let legible { player.currentItem?.select(nil, in: legible) }
        if external {
            if relay != nil && (hadCues || hadRelayCues) {
                if relayNeeded {
                    prepareRelay(force: true)
                } else {
                    restoreOriginal()
                }
            }
        } else if relay != nil {
            restoreOriginal()
        }
        refreshPresentation()
    }

    func chooseNative(_ index: Int) {
        guard let legible, legible.options.indices.contains(index) else { return }
        sidecarForAirPlay = false
        selection = UUID()
        subtitleTask?.cancel()
        relayTask?.cancel()
        relayPreparing = false
        cues = []
        relayCues = []
        caption = ""
        userSelected = true
        embeddedChoice = index
        chosen = legible.options[index].displayName
        applySelectionCriteria()
        player.currentItem?.select(legible.options[index], in: legible)
        if external {
            if relayNeeded { prepareRelay(force: true) }
            else if relay != nil { restoreOriginal() }
        }
        refreshPresentation()
    }

    func loadCaption(_ track: Caption, explicitAirPlay: Bool = false) {
        subtitleTask?.cancel()
        let marker = UUID()
        selection = marker
        let ref = track.referer ?? source?.referer
        subtitleTask = Task { [weak self] in
            do {
                let lines = try await Self.openCaption(track.url, ref: ref)
                try Task.checkCancellation()
                guard let self, self.selection == marker else { return }
                self.userSelected = true
                self.sidecarForAirPlay = true
                self.chosen = track.name
                self.captionTag = LanguageLabel.code(name:track.name,tag:nil) ?? "und"
                self.embeddedChoice = nil
                self.note = nil
                self.selectionReady = marker
                self.cues = lines
                self.relayCues = []
                self.caption = ""
                self.applySelectionCriteria()
                self.refreshPresentation()
                if let group = self.legible { self.player.currentItem?.select(nil, in: group) }
                if self.player.isExternalPlaybackActive && self.relayNeeded {
                    self.prepareRelay(force: true)
                } else if self.relay != nil {
                    self.restoreOriginal()
                }
            } catch {
                if !Task.isCancelled { self?.note = .captions }
            }
        }
    }

    nonisolated static func openCaption(_ url: URL, ref: URL?) async throws -> [Cue] {
        let data: Data
        if url.isFileURL {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: 4_000_001) ?? Data()
        } else {
            guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
                throw Problem.captions
            }
            let (bytes, response) = try await Net.session.data(for: Net.request(url, ref: ref))
            let final = try Net.validate(response)
            guard bytes.count <= 4_000_000, Programme.allowed(final) else { throw Problem.captions }
            if bytes.starts(with:"#EXTM3U".utf8) {
                return try await CaptionPlaylist.fetch(String(decoding:bytes,as:UTF8.self),base:final,ref:ref)
            }
            data = bytes
        }
        return try TimedText.decode(data)
    }

    func checkTransfer() {
        transferCheck?.cancel()
        guard external, let source, source.url.isFileURL, source.url.pathExtension != "movpkg",
              virtualMovie == nil, relay == nil, !relayPreparing, !relayFailed else { return }
        // A file:// item cannot be fetched by the TV. Serve it through the
        // LAN range relay immediately instead of waiting 6 s in a loading
        // loop and then flipping state mid-playback.
        localRelay = true
        prepareRelay(force: true)
    }

    func routeChanged() {
        save()
        let wasExternal = external
        external = player.isExternalPlaybackActive
        if wasExternal == external { output(); return }
        watchExternalClock()
        if external, relay == nil, relayNeeded {
            // Stop the receiver trying to fetch a localhost/file URL.
            player.pause()
        }
        output()
        applyBuffering()
        if let item = player.currentItem {
            applyResolution(to: item)
            applyQualityCap(to: item)
        }
        if external {
            // AirPlay switched on mid-playback: a local MKV/WebM/AVI must
            // remux to MP4 first. 112 only remuxed when external was already
            // active at start(); otherwise the relay served the raw .mkv to
            // the TV, which rejects it (crossed AirPlay icon, same as 109).
            if let file = source?.url, file.isFileURL,
               ["mkv","webm","avi"].contains(file.pathExtension.lowercased()),
               CompatibleVideo.existing(file) == nil, !repairTried {
                lastKnown = max(lastKnown, player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0)
                recoverLocal(airPlay: true)
                refreshPresentation()
                return
            }
            applyAirPlayAudio()
            if !wasExternal { relayFailed = false; relayRetries = 0 }
            if relayNeeded, relay == nil, !relayPreparing, !relayFailed {
                prepareRelay(force: !captionsOff)
            } else if relay != nil, !relayNeeded {
                restoreOriginal()
            }
        } else if wasExternal {
            if relay != nil {
                restoreOriginal()
            } else {
                // A relay still preparing must not install after AirPlay off.
                relayTask?.cancel()
                relayPreparing = false
                localRelay = false
            }
        }
        refreshPresentation()
    }

    func restoreOriginal() {
        guard let source, let relay else { return }
        let now = player.currentTime().seconds
        let position = now.isFinite && now > 1 ? now : lastKnown
        let playing = player.timeControlStatus != .paused || loading
        self.relay = nil
        relayPreparing = false
        relay.close()
        install(
            containerStream ?? source, position: position.isFinite && position > 0 ? position : library?.position(ticket.key) ?? 0,
            autoplay: playing)
    }

    func prepareRelay(force: Bool = false) {
        // Never relay a raw Matroska/WebM/AVI file to a TV.
        if external, let file = source?.url, file.isFileURL,
           ["mkv","webm","avi"].contains(file.pathExtension.lowercased()),
           CompatibleVideo.existing(file) == nil, !repairTried {
            recoverLocal(airPlay: true)
            return
        }
        guard let source, relayNeeded else {
            if relay != nil { restoreOriginal() }
            return
        }
        if relay != nil && !force { return }
        let signature = [selection.uuidString, source.url.absoluteString,
                         String(chosenVoice ?? -1), String(embeddedChoice ?? -1),
                         String(cues.count), captionTag].joined(separator: "|")
        if relayPreparing, relaySignature == signature { return }
        relaySignature = signature
        if source.url.isFileURL { localRelay = true }
        let itemDuration = player.currentItem?.duration.seconds ?? 0
        let duration = itemDuration.isFinite && itemDuration > 0 ? itemDuration
            : max(self.duration, virtualMovie?.duration ?? 0)
        let imported = cues
        let importedLanguage = captionTag
        let virtual = virtualMovie
        let embeddedSource = containerStream ?? source
        let choice = canRelayEmbedded && localRelay ? embeddedChoice : nil
        let preference = Preferences.shared.subtitles
        let picked = userSelected
        let marker = selection
        let captured = player.currentTime().seconds
        let position = captured.isFinite && captured > 1 ? captured : lastKnown
        let playing = player.timeControlStatus != .paused || loading
        relayPreparing = true
        relayTask?.cancel()
        relayTask = Task { [weak self] in
            do {
                var lines = imported
                var language = importedLanguage
                var length = duration
                if lines.isEmpty && choice != nil {
                    let embedded = await Self.embeddedRelay(
                        source: embeddedSource, choice: choice, preference: preference, picked: picked)
                    lines = embedded.cues
                    language = embedded.language
                    if !(length.isFinite && length > 0) { length = embedded.duration }
                }
                try Task.checkCancellation()
                var lastError: Error = Problem.captions
                for attempt in 0..<3 {
                    let server = try CaptionServer(
                        source: source, cues: lines,
                        duration: length.isFinite && length > 0 ? length : 0, language: language,
                        audio: source.audioURL, virtual: virtual)
                    do {
                        let url = try await Deadline.run(3) { try await server.open() }
                        // Listener-ready is the proof; a HEAD warm-up
                        // failure must not kill an otherwise good relay
                        // and restart the whole AirPlay start.
                        _ = try? await Self.warmRelay(url)
                        try Task.checkCancellation()
                        guard let self, self.selection == marker else {
                            server.close()
                            return
                        }
                        self.relay?.close()
                        self.relay = server
                        self.relayCues = imported.isEmpty ? lines : []
                        self.relayLanguage = language
                        self.relayPreparing = false
                        let now = self.player.currentTime().seconds
                        let resume = now.isFinite && now > 1 ? now : position
                        self.install(
                            Stream(url: url, server: source.server),
                            position: resume.isFinite && resume > 0 ? resume : 0,
                            autoplay: playing)
                        if self.speed != 1 && playing { self.player.rate = self.speed }
                        return
                    } catch {
                        server.close()
                        lastError = error
                        if Task.isCancelled { throw error }
                        if attempt < 2 {
                            try await Task.sleep(for: .milliseconds(350))
                        }
                    }
                }
                throw lastError
            } catch {
                guard let self else { return }
                if Task.isCancelled {
                    if self.selection == marker { self.relayPreparing = false }
                    return
                }
                self.relayPreparing = false
                if self.external && self.relayRetries < 2 {
                    self.relayRetries += 1
                    try? await Task.sleep(for: .milliseconds(600))
                    if !Task.isCancelled && self.external {
                        self.prepareRelay(force: true)
                    }
                    return
                }
                self.relayFailed = true
                if self.localRelay && source.url.isFileURL && self.player.currentItem?.status == .failed {
                    self.recoverLocal()
                    return
                }
                if !imported.isEmpty && !self.external { self.note = .captions }
            }
        }
    }

    nonisolated static func warmRelay(_ url: URL) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 3
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { throw Problem.captions }
    }

    nonisolated static func embeddedRelay(
        source: Stream, choice: Int?, preference: SubtitleMode, picked: Bool
    ) async -> (cues: [Cue], language: String, duration: Double) {
        if picked && choice == nil { return ([], "lt", 0) }
        let access = source.url.isFileURL && source.url.startAccessingSecurityScopedResource()
        defer { if access { source.url.stopAccessingSecurityScopedResource() } }
        let asset = source.asset()
        let length = (try? await asset.load(.duration))?.seconds ?? 0
        guard let group = try? await asset.loadMediaSelectionGroup(for: .legible),
            !group.options.isEmpty
        else { return ([], "lt", length) }
        let labels = group.options.map { $0.displayName + " " + ($0.extendedLanguageTag ?? "") }
        guard let index = choice ?? preference.select(labels),
            group.options.indices.contains(index)
        else { return ([], "lt", length) }
        let option = group.options[index]
        let tag = option.extendedLanguageTag ?? option.locale?.identifier ?? "lt"
        let language = String(tag.prefix(2)).lowercased()
        let tracks = (try? await asset.loadTracks(withMediaCharacteristic: .legible)) ?? []
        guard !tracks.isEmpty else { return ([], language, length) }
        var track = tracks.indices.contains(index) ? tracks[index] : tracks[0]
        for candidate in tracks {
            let code = (try? await candidate.load(.languageCode)) ?? nil
            let extended = (try? await candidate.load(.extendedLanguageTag)) ?? nil
            if extended == tag || code == language {
                track = candidate
                break
            }
        }
        guard let reader = try? AVAssetReader(asset: asset) else { return ([], language, length) }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return ([], language, length) }
        reader.add(output)
        guard reader.startReading() else { return ([], language, length) }
        var result = [Cue]()
        while let sample = output.copyNextSampleBuffer(), result.count < 20000 {
            let start = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let span = CMSampleBufferGetDuration(sample).seconds
            guard start.isFinite, start >= 0,
                let block = CMSampleBufferGetDataBuffer(sample)
            else { continue }
            let size = CMBlockBufferGetDataLength(block)
            guard size > 0, size <= 65536 else { continue }
            var bytes = [UInt8](repeating: 0, count: size)
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: &bytes)
                == kCMBlockBufferNoErr
            else { continue }
            let text = Self.sampleText(bytes)
            if !text.isEmpty {
                result.append(
                    Cue(
                        start: start,
                        end: start + (span.isFinite && span > 0 ? span : 3),
                        text: text))
            }
        }
        reader.cancelReading()
        return (result.sorted { $0.start < $1.start }, language, length)
    }

    nonisolated static func sampleText(_ bytes: [UInt8]) -> String {
        var pieces = [String]()
        var offset = 0
        while offset + 2 <= bytes.count {
            let size = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            guard size > 0, offset + 2 + size <= bytes.count else { break }
            let chunk = Array(bytes[(offset + 2)..<(offset + 2 + size)])
            if let text = String(bytes: chunk, encoding: .utf8) { pieces.append(text) }
            offset += 2 + size
            if offset < bytes.count && bytes.count - offset < 8 { break }
        }
        if pieces.isEmpty, let text = String(bytes: bytes, encoding: .utf8) {
            pieces = [text]
        }
        let joined = pieces.joined(separator: "\n")
        let plain = joined.replacingOccurrences(
            of: "<[^>]+>", with: "", options: .regularExpression)
        return plain.replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func resources(_ source: Stream, _ cues: [Cue], _ duration: Double) async throws -> [String:
        String]
    {
        let (master, url) = try await Net.text(source.url, ref: source.referer)
        return try VTTPlaylist.build(source: url, master: master, cues: cues, duration: duration, style: await MainActor.run { Preferences.shared.captionStyle })
    }
}
