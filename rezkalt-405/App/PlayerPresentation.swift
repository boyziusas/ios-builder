import AVKit
import CoreImage
import SwiftUI

extension Playback {
    func applyResolution(to item: AVPlayerItem) {
        item.preferredPeakBitRate = 0
        item.preferredPeakBitRateForExpensiveNetworks = 0
        item.preferredMaximumResolution = .zero
        item.preferredMaximumResolutionForExpensiveNetworks = .zero
    }

    func spokenLanguage(_ tag: String?) -> String? {
        LanguageLabel.label(name: nil, tag: tag,
                            lithuanian: Preferences.shared.language != "en")
    }

    var playbackTitle: String {
        let work = ticket.key.work
        var name = embeddedTitle ?? work.primaryName(original: Preferences.shared.originalTitles)
        if ticket.key.episode > 0 {
            if let season = work.seasonNumber { name += " · S" + String(season) }
            name += " E" + String(ticket.key.episode)
        }
        return name
    }

    var presentationSubtitle: String {
        var line = audioLabel
        if chosen != nil || embeddedChoice != nil {
            line += (line.isEmpty ? "" : " ") + t("(+subtitrai)", "(+subtitles)")
        }
        return line
    }

    var mediaSubtitle: String {
        if ticket.trailer { return t("Treileris", "Trailer") }
        var parts = [presentationSubtitle]
        if ticket.key.episode > 0 {
            if let season = ticket.key.work.seasonNumber { parts.append(t("Sezonas ", "Season ") + String(season)) }
            parts.append(t("Serija ", "Episode ") + String(ticket.key.episode))
        }
        let line = parts.filter { !$0.isEmpty }.joined(separator: " · ")
        if !line.isEmpty { return line }
        return source?.url.isFileURL == true ? t("Failai", "Files") : source?.serverLabel ?? "Rezka LT"
    }

    func refreshPresentation() {
        PlaybackSession.shared.publish(self)
        guard let item = player.currentItem, !ticket.trailer else { return }
        let title = playbackTitle
        let subtitle = mediaSubtitle
        func label(_ key: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let tag = AVMutableMetadataItem()
            tag.identifier = key
            tag.value = value as NSString
            tag.extendedLanguageTag = "und"
            return tag
        }
        var artwork:[AVMetadataItem] = []
        if coverKey == ticket.key.id, let data = coverBytes {
            let picture = AVMutableMetadataItem()
            picture.identifier = .commonIdentifierArtwork
            picture.dataType = "public.jpeg"
            picture.value = data as NSData
            picture.extendedLanguageTag = "und"
            artwork.append(picture)
        }
        item.externalMetadata = [
            label(.commonIdentifierTitle, title), label(.iTunesMetadataTrackSubTitle, subtitle),
            label(.commonIdentifierArtist, subtitle),
        ] + artwork
    }

    func attachMetadata(to item: AVPlayerItem, marker: UUID) {
        func label(_ key: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let tag = AVMutableMetadataItem()
            tag.identifier = key
            tag.value = value as NSString
            tag.extendedLanguageTag = "und"
            return tag
        }
        let work = ticket.key.work
        let title = playbackTitle
        let subtitle = mediaSubtitle
        item.externalMetadata = [
            label(.commonIdentifierTitle, title), label(.iTunesMetadataTrackSubTitle, subtitle),
            label(.commonIdentifierArtist, subtitle),
        ]
        artTask?.cancel()
        let asset = item.asset
        let local = work.path.hasPrefix("local/")
        if coverKey != ticket.key.id {
            coverKey = nil
            coverArt = nil
            coverBytes = nil
            coverImage = nil
        }
        artTask = Task { [weak self,weak item] in
            @MainActor func show(_ data:Data?, confirmedPoster:Bool = false) {
                guard let data, let self, !Task.isCancelled, self.serial == marker,
                  let item, self.player.currentItem === item else { return }
                PlaybackSession.shared.setArtwork(data, for:self, confirmedPoster:confirmedPoster)
            }
            self?.refreshPresentation()
            if local {
                let full = ImportCovers.location(work,poster:true)
                if let url = ImportCovers.shared.url(for:work) {
                    show(await Images.shared.metadata(url),confirmedPoster:url == full)
                }
                let media = (asset as? AVURLAsset)?.url
                let original = Transfers.shared.files.first(where: { $0.key.work.id == work.id })?.url
                if let file = [original,media].compactMap({ $0 }).first(where: { $0.isFileURL }),
                   let url = await ImportCovers.shared.prepare(work,file:file), !Task.isCancelled,
                   let bytes = await Images.shared.metadata(url), ImportCovers.shared.url(for:work) == url {
                    show(bytes,confirmedPoster:url == full)
                }
                // The playable asset can be a remux/relay, distinct from the original container.
                if self?.coverArt == nil, !Task.isCancelled,
                   let frame = try? await Deadline.run(5, { await Self.picture(asset,poster:nil) }),
                   !Task.isCancelled, self?.coverArt == nil {
                    show(frame)
                    await ImportCovers.shared.saveFrame(frame,for:work)
                }
            } else {
                if self?.coverArt == nil, let poster = await Images.shared.poster(for:work,large:true), !Task.isCancelled {
                    let bytes = await Task.detached { poster.jpegData(compressionQuality:0.98) }.value
                    show(bytes,confirmedPoster:true)
                }
                if self?.coverArt == nil && !Task.isCancelled { show(await Self.picture(asset,poster:nil)) }
            }
        }
        tagTask?.cancel()
        tagTask = Task { [weak self] in
            let audioTracks = (try? await asset.loadTracks(withMediaType:.audio)) ?? []
            if audioTracks.count == 1 {
                let tag = try? await audioTracks[0].load(.extendedLanguageTag)
                let iso = try? await audioTracks[0].load(.languageCode)
                if self?.serial == marker {
                    if let code = [tag,iso].compactMap({ $0 }).first(where: { !$0.isEmpty && $0.lowercased() != "und" }) {
                        self?.trackLanguage = code
                    }
                }
            }
            guard !Task.isCancelled, self?.serial == marker else { return }
            self?.refreshPresentation()
        }
    }

    nonisolated static func picture(_ asset: AVAsset, poster:URL?, checkTags:Bool = true) async -> Data? {
        if let poster, let data = await Images.shared.metadata(poster) { return data }
        guard !Task.isCancelled else { return nil }
        if checkTags, let bytes = await ImportCovers.embedded(asset),
           let data = UIImage(data:bytes)?.jpegData(compressionQuality:0.94) { return data }
        let generator = AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width:1600,height:1600)
        let duration = (try? await asset.load(.duration))?.seconds ?? 0
        let time = duration.isFinite ? max(0,min(duration * 0.1,30)) : 0
        for offset in [time,0] where !Task.isCancelled {
            if let sample = try? await generator.image(at:CMTime(seconds:offset,preferredTimescale:600)) {
                return UIImage(cgImage:sample.image).jpegData(compressionQuality:0.95)
            }
        }
        return nil
    }

    // A remuxed file may support decoding in AVPlayer but not AVAssetImageGenerator.
    // Sample one decoded frame, then immediately detach the output.
    func captureLocalCover(_ item:AVPlayerItem, marker:UUID) {
        frameTask?.cancel()
        let work = ticket.key.work
        guard work.path.hasPrefix("local/"), coverArt == nil else { return }
        frameTask = Task { [weak self,weak item] in
            do { try await Task.sleep(for:.seconds(1)) } catch { return }
            guard let item, self?.player.currentItem === item, self?.coverArt == nil,
                  self?.serial == marker, self?.closed == false,
                  (try? await item.asset.load(.hasProtectedContent)) == false, !Task.isCancelled else { return }
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes:[
              kCVPixelBufferPixelFormatTypeKey as String:Int(kCVPixelFormatType_32BGRA)])
            item.add(output)
            defer { item.remove(output) }
            for _ in 0..<32 {
                do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
                guard self?.player.currentItem === item, self?.serial == marker, self?.coverArt == nil,
                      self?.closed == false else { return }
                let time = item.currentTime()
                guard time.seconds > 0, output.hasNewPixelBuffer(forItemTime:time),
                   let buffer = output.copyPixelBuffer(forItemTime:time,itemTimeForDisplay:nil) else { continue }
                let data = await Task.detached(priority:.utility) { () -> Data? in
                    let image = CIImage(cvPixelBuffer:buffer)
                    let scale = min(1,1280/max(image.extent.width,image.extent.height,1))
                    let resized = image.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
                    return CIContext().jpegRepresentation(of:resized,colorSpace:CGColorSpaceCreateDeviceRGB(),options:[:])
                }.value
                guard !Task.isCancelled, let self, self.serial == marker, self.coverArt == nil,
                      self.player.currentItem === item, let data else { return }
                PlaybackSession.shared.setArtwork(data,for:self)
                await ImportCovers.shared.saveFrame(data,for:work)
                return
            }
        }
    }

    func advance(marker: UUID) {
        let previous = ticket.key
        guard !ticket.direct, Preferences.shared.nextEpisode, previous.work.series, previous.episode > 0 else { return }
        nextTask?.cancel()
        nextTask = Task { [weak self] in
            let local = Transfers.shared.files.first {
                $0.key.work.id == previous.work.id && previous.episode < Int.max
                    && $0.key.episode == previous.episode + 1 && $0.url != nil
            }
            let next: Ticket
            if let local, let url = local.url {
                next = Ticket(key: local.key, episode: nil, source: Stream(url: url))
            } else {
                guard let details = try? await Catalog.shared.details(previous.work),
                    let episode = details.next(after: previous.episode)
                else { return }
                next = Ticket(key: PlayKey(work: details.work, episode: episode.number), episode: episode, source: nil)
            }
            guard !Task.isCancelled, let self, self.serial == marker,
                self.player.timeControlStatus != .playing, Preferences.shared.nextEpisode
            else { return }
            self.subtitleTask?.cancel()
            self.relayTask?.cancel()
            self.relay?.close()
            self.relay = nil
            self.selection = UUID()
            self.status?.invalidate()
            self.player.replaceCurrentItem(with: nil)
            self.coverImage = nil
            self.coverBytes = nil
            self.coverKey = nil
            self.coverArt = nil
            self.position = 0
            self.lastKnown = 0
            self.duration = 0
            self.variants = []
            self.chosenQuality = nil
            self.chosenBitRate = 0
            self.playingServer = nil
            self.caption = ""
            self.chosen = nil
            self.cues = []
            self.native = []
            self.legible = nil
            self.audible = nil
            self.voices = []
            self.chosenVoice = nil
            self.explicitVoice = nil
            self.embeddedChoice = nil
            self.userSelected = false
            self.lastSecond = -1
            self.facts = Facts()
            self.available = []
            self.source = nil
            self.ticket = next
            self.start()
        }
    }
}

